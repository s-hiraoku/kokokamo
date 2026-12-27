import Foundation

/// ホットキー押下 → 候補要素検索 → マルチディスプレイラベル表示・ページング →
/// `CGEvent` 左クリック実行までを統合制御する試作2コアコーディネータ。
@MainActor
public final class CandidateSelectionCoordinator {
    public typealias FeedbackDismissScheduler = @MainActor (
        TimeInterval,
        @escaping @MainActor () -> Void
    ) -> Task<Void, Never>?

    public let inputEngine: InputControlEngine
    public let searchEngine: UIElementSearchEngine
    public var configuration: CandidateSessionConfiguration

    public private(set) var sessionState: CandidateSessionState = .idle
    /// 直近のホットキー押下瞬間に記録した視線推定スナップショット。
    public private(set) var lastGazeSnapshot: GazeSnapshot?
    /// 直近の UI 要素探索結果。
    public private(set) var lastSearchResult: UIElementSearchResult?

    /// 候補が選択・クリックされた直後に発火するフック（試作3のオンライン補正で利用）。
    public var onCandidateSelected: ((CandidateSelectionEvent) -> Void)?
    /// セッション状態の変化通知（メニューバー表示やテスト監視用）。
    public var onStateChange: ((CandidateSessionState) -> Void)?
    /// イベントタップ権限の取消等で入力監視が失われたときの通知。
    public var onEventTapPermissionRevoked: (() -> Void)?

    public var isRunning: Bool {
        inputEngine.isRunning
    }

    public var isPresentingCandidates: Bool {
        if case .presenting = sessionState { return true }
        return false
    }

    public var currentPage: CandidatePage? {
        paginator?.currentPage
    }

    public var overlayWindowIDs: Set<UInt32> {
        overlayPresenter.windowIDs
    }

    private let displayProvider: any DisplayProviding
    private let overlayPresenter: any CandidateOverlayPresenting
    private let clickExecutor: any MouseClickExecuting
    private let gazeSnapshotProvider: @MainActor () -> GazeSnapshotAvailability
    private let excludedWindowIDsProvider: @MainActor () -> Set<UInt32>
    private let clock: any MonotonicClock
    private let feedbackDismissScheduler: FeedbackDismissScheduler

    private var paginator: CandidatePaginator?
    private var activeSnapshot: GazeSnapshot?
    private var activeSearchResult: UIElementSearchResult?
    private var searchTask: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?
    private var sessionToken: UInt64 = 0
    private var feedbackToken: UInt64 = 0
    private var isClosingInputEngine = false

    public init(
        inputEngine: InputControlEngine,
        searchEngine: UIElementSearchEngine,
        displayProvider: any DisplayProviding,
        overlayPresenter: any CandidateOverlayPresenting,
        clickExecutor: any MouseClickExecuting,
        gazeSnapshotProvider: @escaping @MainActor () -> GazeSnapshotAvailability,
        excludedWindowIDsProvider: @escaping @MainActor () -> Set<UInt32> = { [] },
        configuration: CandidateSessionConfiguration = CandidateSessionConfiguration(),
        clock: any MonotonicClock = SystemMonotonicClock(),
        feedbackDismissScheduler: FeedbackDismissScheduler? = nil
    ) {
        self.inputEngine = inputEngine
        self.searchEngine = searchEngine
        self.displayProvider = displayProvider
        self.overlayPresenter = overlayPresenter
        self.clickExecutor = clickExecutor
        self.gazeSnapshotProvider = gazeSnapshotProvider
        self.excludedWindowIDsProvider = excludedWindowIDsProvider
        self.configuration = configuration
        self.clock = clock
        self.feedbackDismissScheduler = feedbackDismissScheduler ?? Self.defaultFeedbackDismissScheduler

        bindInputEngine()
    }

    /// 入力監視（`CGEventTap` と前面アプリ切替監視）を開始する。
    public func start() throws {
        try inputEngine.start()
    }

    /// 入力監視を停止し、進行中の検索・候補表示・通知をすべてクリーンに閉じる。
    public func stop() {
        cancelSession()
        inputEngine.stop()
    }

    /// 進行中の候補探索・オーバーレイ表示・軽量フィードバックをすべてクリーンにリセットする。
    public func cancelSession() {
        let shouldCloseEngine = inputEngine.isCandidateModeActive
        resetInternalState()
        if shouldCloseEngine {
            isClosingInputEngine = true
            inputEngine.closeCandidateMode()
            isClosingInputEngine = false
        }
        setSessionState(.idle)
    }

    /// 表示中の軽量フィードバックを即座に閉じる。
    public func clearFeedback() {
        guard case .feedback = sessionState else { return }
        cancelFeedbackTimer()
        overlayPresenter.render(state: .hidden)
        overlayPresenter.dismiss()
        setSessionState(.idle)
    }

    // MARK: - InputControlEngine Binding

    private func bindInputEngine() {
        inputEngine.onAction = { [weak self] action in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleInputAction(action)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleInputAction(action)
                }
            }
        }
    }

    private func handleInputAction(_ action: InputControlAction) {
        switch action {
        case .toggleOpenRequested:
            handleToggleOpenRequested()

        case .switchPage(let direction):
            handleSwitchPage(direction)

        case .selectCandidate(let binding):
            handleSelectCandidate(binding)

        case .closeCandidates:
            guard !isClosingInputEngine else { return }
            resetInternalState()
            setSessionState(.idle)

        case .tapRecoveredFromTimeout:
            break

        case .tapPermissionRevoked:
            resetInternalState()
            setSessionState(.idle)
            onEventTapPermissionRevoked?()
        }
    }

    // MARK: - Core Flow

    private func handleToggleOpenRequested() {
        // 探索中にホットキーを再押しされた場合はキャンセルして待機状態へ戻す。
        if case .searching = sessionState {
            resetInternalState()
            setSessionState(.idle)
            return
        }

        cancelFeedbackTimer()

        switch gazeSnapshotProvider() {
        case .noFace:
            showFeedback(.noFace, anchorPoint: nil)
            return
        case .uncalibrated:
            showFeedback(.uncalibrated, anchorPoint: nil)
            return
        case .cameraUnavailable:
            showFeedback(.cameraUnavailable, anchorPoint: nil)
            return
        case .available(let snapshot):
            beginCandidateSearch(with: snapshot)
        }
    }

    private func beginCandidateSearch(with snapshot: GazeSnapshot) {
        // ホットキー押下瞬間の視線座標をスナップショットとして保持する。
        lastGazeSnapshot = snapshot
        cancelSearchTask()
        sessionToken &+= 1
        let token = sessionToken

        let displays: [DisplayInfo]
        if let queried = try? displayProvider.currentDisplays() {
            displays = CalibrationPointGenerator.orderedDisplays(from: queried)
        } else {
            displays = []
        }

        guard !displays.isEmpty else {
            showFeedback(.noCandidates, anchorPoint: snapshot.point)
            return
        }

        let excludedWindowIDs = excludedWindowIDsProvider().union(overlayPresenter.windowIDs)
        let request = UIElementSearchRequest(
            gazePoint: snapshot.point,
            displays: displays,
            overrideInitialRadius: configuration.overrideSearchRadius,
            searchRadiusScale: configuration.searchRadiusScale,
            validationErrorMargin: snapshot.validationErrorMargin,
            excludedWindowIDs: excludedWindowIDs,
            excludedOwnerPIDs: configuration.excludedOwnerPIDs
        )

        inputEngine.beginPendingSearch()
        setSessionState(.searching(snapshot: snapshot))

        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.searchEngine.search(request)
            guard !Task.isCancelled, self.sessionToken == token else { return }
            self.searchTask = nil
            // 取消通知が届く前に検索が完了した場合も、結果は表示しない。
            guard self.inputEngine.isSearchPending else {
                self.resetInternalState()
                self.setSessionState(.idle)
                return
            }
            self.completeCandidateSearch(
                result: result,
                snapshot: snapshot,
                displays: displays
            )
        }
    }

    private func completeCandidateSearch(
        result: UIElementSearchResult,
        snapshot: GazeSnapshot,
        displays: [DisplayInfo]
    ) {
        lastSearchResult = result

        guard !result.candidates.isEmpty else {
            showFeedback(.noCandidates, anchorPoint: snapshot.point)
            return
        }

        let paginator = CandidatePaginator(
            candidates: result.candidates,
            labels: configuration.normalizedLabels,
            maxCandidatesPerPage: configuration.maxCandidatesPerPage
        )
        guard let firstPage = paginator.currentPage, !firstPage.items.isEmpty else {
            showFeedback(.noCandidates, anchorPoint: snapshot.point)
            return
        }

        self.paginator = paginator
        self.activeSnapshot = snapshot
        self.activeSearchResult = result

        overlayPresenter.present(displays: displays)
        overlayPresenter.render(
            state: .active(
                page: firstPage,
                gazeSnapshot: snapshot,
                searchRadius: result.usedSearchRadius
            )
        )
        inputEngine.activateCandidateMode(bindings: firstPage.bindings)
        setSessionState(.presenting(snapshot: snapshot, page: firstPage))
    }

    private func handleSwitchPage(_ direction: PageSwitchDirection) {
        guard var paginator,
              let snapshot = activeSnapshot,
              let searchResult = activeSearchResult,
              let updatedPage = paginator.switchPage(direction) else {
            return
        }

        self.paginator = paginator
        inputEngine.updateCandidateBindings(updatedPage.bindings)
        overlayPresenter.render(
            state: .active(
                page: updatedPage,
                gazeSnapshot: snapshot,
                searchRadius: searchResult.usedSearchRadius
            )
        )
        setSessionState(.presenting(snapshot: snapshot, page: updatedPage))
    }

    private func handleSelectCandidate(_ binding: CandidateLabelBinding) {
        guard let paginator,
              let snapshot = activeSnapshot,
              let searchResult = activeSearchResult,
              let candidate = paginator.candidate(for: binding) else {
            resetInternalState()
            setSessionState(.idle)
            return
        }

        let pageIndex = paginator.currentPageIndex
        let totalPages = paginator.totalPages
        let totalCandidateCount = paginator.candidates.count

        // ラベルキー選択時にまずオーバーレイを閉じて状態をリセットしてからクリックを送信する。
        resetInternalState()
        setSessionState(.idle)

        let clickPoint = candidate.center
        let clickAction = ClickAction.leftClick
        let clickRequest = ClickExecutionRequest(
            point: clickPoint,
            action: clickAction,
            cursorPolicy: configuration.postClickCursorPolicy
        )

        do {
            try clickExecutor.execute(clickRequest)
        } catch {
            showFeedback(.clickFailed, anchorPoint: clickPoint)
            return
        }

        let selectionEvent = CandidateSelectionEvent(
            gazeSnapshot: snapshot,
            selectedCandidate: candidate,
            clickAction: clickAction,
            clickPoint: clickPoint,
            initialSearchRadius: searchResult.initialSearchRadius,
            usedSearchRadius: searchResult.usedSearchRadius,
            didExpandSearchRange: searchResult.didExpandSearchRange,
            expansionStage: searchResult.expansionStage,
            pageIndex: pageIndex,
            totalPages: totalPages,
            candidateIndex: binding.candidateIndex,
            totalCandidateCount: totalCandidateCount,
            selectedAt: clock.now()
        )
        onCandidateSelected?(selectionEvent)
    }

    // MARK: - Feedback & Cleanup

    private func showFeedback(_ kind: CandidateFeedbackKind, anchorPoint: QuartzPoint?) {
        resetInternalState()
        feedbackToken &+= 1
        let token = feedbackToken

        if let queried = try? displayProvider.currentDisplays() {
            let displays = CalibrationPointGenerator.orderedDisplays(from: queried)
            if !displays.isEmpty {
                overlayPresenter.present(displays: displays)
                overlayPresenter.render(state: .feedback(kind: kind, anchorPoint: anchorPoint))
            }
        }

        setSessionState(.feedback(kind))

        let duration = configuration.feedbackDisplayDuration
        guard duration > 0 else { return }

        feedbackTask = feedbackDismissScheduler(duration) { [weak self] in
            guard let self, self.feedbackToken == token else { return }
            guard case .feedback = self.sessionState else { return }
            self.feedbackTask = nil
            self.overlayPresenter.render(state: .hidden)
            self.overlayPresenter.dismiss()
            self.setSessionState(.idle)
        }
    }

    private func resetInternalState() {
        cancelSearchTask()
        inputEngine.endPendingSearch()
        cancelFeedbackTimer()
        sessionToken &+= 1
        paginator = nil
        activeSnapshot = nil
        activeSearchResult = nil
        overlayPresenter.render(state: .hidden)
        overlayPresenter.dismiss()
    }

    private func cancelSearchTask() {
        searchTask?.cancel()
        searchTask = nil
    }

    private func cancelFeedbackTimer() {
        feedbackToken &+= 1
        feedbackTask?.cancel()
        feedbackTask = nil
    }

    private func setSessionState(_ newState: CandidateSessionState) {
        sessionState = newState
        onStateChange?(newState)
    }

    private static func defaultFeedbackDismissScheduler(
        duration: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        Task { @MainActor in
            let nanoseconds = UInt64(max(0, duration) * 1_000_000_000.0)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            action()
        }
    }
}
