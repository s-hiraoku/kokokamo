import Foundation
import XCTest
@testable import KokokamoCore

@MainActor
final class CandidateSelectionCoordinatorTests: XCTestCase {
    // MARK: - Test Doubles

    private final class MockEventTapManager: EventTapManaging {
        private(set) var isRunning = false
        private var handler: (@Sendable (InputEvent) -> EventDisposition)?

        func start(handler: @escaping @Sendable (InputEvent) -> EventDisposition) throws {
            self.handler = handler
            self.isRunning = true
        }

        func stop() {
            isRunning = false
            handler = nil
        }

        @discardableResult
        func emit(_ event: InputEvent) -> EventDisposition {
            handler?(event) ?? .passThrough
        }

        func emitRightOptionTap(at startTime: TimeInterval) {
            _ = emit(.flagsChanged(
                keyCode: .rightOption,
                modifiers: [.option],
                deviceFlags: ModifierKey.rightOption.deviceFlagMask,
                timestamp: startTime
            ))
            _ = emit(.flagsChanged(
                keyCode: .rightOption,
                modifiers: [],
                deviceFlags: 0,
                timestamp: startTime + 0.1
            ))
        }
    }

    private final class MockFrontmostAppObserver: FrontmostApplicationObserving {
        private var callback: (@Sendable () -> Void)?

        func startObserving(onFrontmostApplicationChange: @escaping @Sendable () -> Void) {
            callback = onFrontmostApplicationChange
        }

        func stopObserving() {
            callback = nil
        }

        func simulateSwitch() {
            callback?()
        }
    }

    private final class MockDisplayProvider: DisplayProviding {
        var displays: [DisplayInfo]

        init(displays: [DisplayInfo]) {
            self.displays = displays
        }

        func currentDisplays() throws -> [DisplayInfo] {
            displays
        }
    }

    private struct StaticWindowListProvider: WindowListProviding {
        let windows: [WindowInfo]
        func visibleWindows() -> [WindowInfo] { windows }
    }

    private final class StaticAXNode: AccessibilityNode, @unchecked Sendable {
        let snapshot: AccessibilityNodeSnapshot
        let actions: Set<String>
        let childNodes: [StaticAXNode]

        init(
            role: String,
            title: String? = nil,
            frame: QuartzRect? = nil,
            actions: Set<String> = ["AXPress"],
            children: [StaticAXNode] = []
        ) {
            self.snapshot = AccessibilityNodeSnapshot(role: role, title: title, frame: frame)
            self.actions = actions
            self.childNodes = children
        }

        func readAttributes() -> AccessibilityNodeSnapshot { snapshot }
        func readActions() -> Set<String> { actions }
        func children() -> [any AccessibilityNode] { childNodes }
    }

    private final class StaticAccessibilityProvider: AccessibilityTreeProviding, @unchecked Sendable {
        let rootsByWindowID: [UInt32: [any AccessibilityNode]]
        let delayNanoseconds: UInt64
        private let lock = NSLock()
        private(set) var queryCount = 0

        init(
            rootsByWindowID: [UInt32: [any AccessibilityNode]],
            delayNanoseconds: UInt64 = 0
        ) {
            self.rootsByWindowID = rootsByWindowID
            self.delayNanoseconds = delayNanoseconds
        }

        func rootNodesByWindowID(
            ownerPID: Int32,
            targetWindows: [WindowInfo],
            ownerWindows: [WindowInfo],
            searchBounds: QuartzRect,
            shouldStop: () -> Bool
        ) -> [UInt32: [any AccessibilityNode]] {
            lock.lock()
            queryCount += 1
            lock.unlock()
            if delayNanoseconds > 0 {
                Thread.sleep(forTimeInterval: Double(delayNanoseconds) / 1_000_000_000.0)
            }
            var result: [UInt32: [any AccessibilityNode]] = [:]
            for window in targetWindows {
                if let roots = rootsByWindowID[window.windowID] {
                    result[window.windowID] = roots
                }
            }
            return result
        }
    }

    private final class ObservingOverlayPresenter: CandidateOverlayPresenting {
        let wrapped: CandidateOverlayWindowController
        private let timeline: EventTimeline
        var forcedWindowIDs: Set<UInt32> = [9991, 9992]

        var isPresented: Bool { wrapped.isPresented }
        var activeDisplayUUIDs: Set<String> { wrapped.activeDisplayUUIDs }
        var windowIDs: Set<UInt32> { wrapped.windowIDs.union(forcedWindowIDs) }

        private(set) var renderedStates: [CandidateOverlayState] = []
        private(set) var dismissCount = 0

        init(timeline: EventTimeline) {
            self.wrapped = CandidateOverlayWindowController(ordersWindowsFront: false)
            self.timeline = timeline
        }

        func present(displays: [DisplayInfo]) {
            timeline.record("overlay.present")
            wrapped.present(displays: displays)
        }

        func render(state: CandidateOverlayState) {
            renderedStates.append(state)
            wrapped.render(state: state)
        }

        func dismiss() {
            dismissCount += 1
            timeline.record("overlay.dismiss")
            wrapped.dismiss()
        }
    }

    private final class RecordingClickExecutor: MouseClickExecuting, @unchecked Sendable {
        private let lock = NSLock()
        private let timeline: EventTimeline
        private(set) var requests: [ClickExecutionRequest] = []
        var shouldThrow = false

        init(timeline: EventTimeline) {
            self.timeline = timeline
        }

        func execute(_ request: ClickExecutionRequest) throws {
            lock.lock()
            requests.append(request)
            let fail = shouldThrow
            lock.unlock()
            timeline.record("click.execute")
            if fail {
                throw ClickExecutionError.failedToCreateEvent
            }
        }
    }

    private final class EventTimeline: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String] = []

        func record(_ entry: String) {
            lock.lock()
            entries.append(entry)
            lock.unlock()
        }

        var snapshot: [String] {
            lock.lock()
            defer { lock.unlock() }
            return entries
        }
    }

    private final class ManualClock: MonotonicClock, @unchecked Sendable {
        private let lock = NSLock()
        private var current: TimeInterval

        init(_ start: TimeInterval = 100.0) {
            self.current = start
        }

        func now() -> TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return current
        }

        func advance(by delta: TimeInterval) {
            lock.lock()
            current += delta
            lock.unlock()
        }
    }

    // MARK: - Fixtures

    private let mainDisplay = DisplayInfo(
        uuid: "11111111-AAAA-BBBB-CCCC-000000000001",
        frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
        backingScaleFactor: 2,
        isMain: true
    )
    private let leftDisplay = DisplayInfo(
        uuid: "22222222-DDDD-EEEE-FFFF-000000000002",
        frame: QuartzRect(x: -1920, y: -180, width: 1920, height: 1080),
        backingScaleFactor: 2,
        isMain: false
    )

    private func waitUntil(
        timeout: TimeInterval = 1.0,
        condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: - End-to-End Multi-Display Flow

    func testMultiDisplayEndToEndHotkeyPagingNeighborSelectionOverlayCloseBeforeClickAndHook() async throws {
        let timeline = EventTimeline()
        let tapManager = MockEventTapManager()
        let appObserver = MockFrontmostAppObserver()
        let inputEngine = InputControlEngine(eventTap: tapManager, frontmostAppObserver: appObserver)
        let displayProvider = MockDisplayProvider(displays: [mainDisplay, leftDisplay])
        let overlay = ObservingOverlayPresenter(timeline: timeline)
        let clickExecutor = RecordingClickExecutor(timeline: timeline)
        let clock = ManualClock(100.0)

        // メイン画面左端付近（x = 30, y = 450）に視線。半径 300pt 内にメイン画面 8 件 + 隣画面（左）7 件 = 計 15 件。
        let gazePoint = QuartzPoint(x: 30, y: 450)
        let mainWindow = WindowInfo(
            windowID: 10,
            ownerPID: 200,
            bounds: QuartzRect(x: 0, y: 100, width: 600, height: 700)
        )
        let leftWindow = WindowInfo(
            windowID: 20,
            ownerPID: 201,
            bounds: QuartzRect(x: -600, y: 100, width: 600, height: 700)
        )
        // 自身のオーバーレイウィンドウ（windowID 9991）にダミー要素があっても除外されることを併せて検証する。
        let overlayDummyWindow = WindowInfo(
            windowID: 9991,
            ownerPID: 202,
            bounds: QuartzRect(x: 0, y: 0, width: 1440, height: 900)
        )

        var mainButtons: [StaticAXNode] = []
        for i in 0..<8 {
            mainButtons.append(StaticAXNode(
                role: "AXButton",
                title: "Main-\(i)",
                frame: QuartzRect(x: 20.0 + Double(i) * 20.0, y: 440.0, width: 18, height: 18)
            ))
        }
        var leftButtons: [StaticAXNode] = []
        for i in 0..<7 {
            leftButtons.append(StaticAXNode(
                role: "AXButton",
                title: "Left-\(i)",
                frame: QuartzRect(x: -40.0 - Double(i) * 28.0, y: 440.0, width: 22, height: 22)
            ))
        }
        let overlayDummyNode = StaticAXNode(
            role: "AXWindow",
            frame: overlayDummyWindow.bounds,
            children: [
                StaticAXNode(
                    role: "AXButton",
                    title: "SelfOverlayButton",
                    frame: QuartzRect(x: 25, y: 445, width: 20, height: 20)
                ),
            ]
        )

        let searchEngine = UIElementSearchEngine(
            windowListProvider: StaticWindowListProvider(windows: [overlayDummyWindow, mainWindow, leftWindow]),
            accessibilityProvider: StaticAccessibilityProvider(rootsByWindowID: [
                10: [StaticAXNode(role: "AXWindow", frame: mainWindow.bounds, children: mainButtons)],
                20: [StaticAXNode(role: "AXWindow", frame: leftWindow.bounds, children: leftButtons)],
                9991: [overlayDummyNode],
            ])
        )

        let snapshotAtHotkey = GazeSnapshot(
            point: gazePoint,
            timestamp: 99.9,
            modelMode: .headAndPupil,
            validationErrorMargin: 320.0
        )
        var currentAvailability: GazeSnapshotAvailability = .available(snapshotAtHotkey)

        var selectionEvents: [CandidateSelectionEvent] = []
        let coordinator = CandidateSelectionCoordinator(
            inputEngine: inputEngine,
            searchEngine: searchEngine,
            displayProvider: displayProvider,
            overlayPresenter: overlay,
            clickExecutor: clickExecutor,
            gazeSnapshotProvider: { currentAvailability },
            clock: clock
        )
        coordinator.onCandidateSelected = { selectionEvents.append($0) }
        try coordinator.start()

        // 1. ホットキー押下（右 Option 単押し）
        tapManager.emitRightOptionTap(at: 100.0)
        await waitUntil { coordinator.isPresentingCandidates }

        // ホットキー押下瞬間の視線スナップショットと検証誤差マージン（320pt > 短辺1/3=300pt）が反映されている
        XCTAssertEqual(coordinator.lastGazeSnapshot, snapshotAtHotkey)
        XCTAssertEqual(coordinator.lastSearchResult?.initialSearchRadius ?? 0, 320.0, accuracy: 1e-9)
        XCTAssertEqual(coordinator.lastSearchResult?.candidates.count, 15)
        XCTAssertFalse(
            coordinator.lastSearchResult?.candidates.contains { $0.title == "SelfOverlayButton" } ?? true,
            "Own overlay window must be excluded from candidate search"
        )

        // オーバーレイは非アクティブ・マウス透過で両画面（隣画面含む）に表示される
        XCTAssertTrue(overlay.isPresented)
        XCTAssertEqual(
            overlay.activeDisplayUUIDs,
            [mainDisplay.uuid.uppercased(), leftDisplay.uuid.uppercased()]
        )
        for panel in overlay.wrapped.panels {
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(panel.ignoresMouseEvents)
            XCTAssertFalse(panel.canBecomeKey)
            XCTAssertFalse(panel.canBecomeMain)
        }
        XCTAssertEqual(coordinator.currentPage?.pageNumber, 1)
        XCTAssertEqual(coordinator.currentPage?.totalPages, 2)
        XCTAssertEqual(coordinator.currentPage?.items.count, 12)
        XCTAssertTrue(inputEngine.isCandidateModeActive)

        // ホットキー後に視線が手元へ動いても、記録済みスナップショットは変わらない
        currentAvailability = .available(GazeSnapshot(
            point: QuartzPoint(x: 1200, y: 800),
            timestamp: 100.4,
            modelMode: .headAndPupil
        ))

        // 2. Tab で 2 ページ目（残り 3 件・すべて左の隣画面上のボタン）へ切替
        let tabDisposition = tapManager.emit(.keyDown(keyCode: .tab, modifiers: [], timestamp: 100.5))
        XCTAssertEqual(tabDisposition, .consume)
        XCTAssertEqual(coordinator.currentPage?.pageNumber, 2)
        XCTAssertEqual(coordinator.currentPage?.items.count, 3)

        let expectedTarget = try XCTUnwrap(coordinator.currentPage?.items.first?.candidate)
        XCTAssertLessThan(expectedTarget.center.x, 0, "Page 2 first candidate should be on the neighboring left display")

        // 3. ラベル文字 "f" を押下して左クリック実行
        clock.advance(by: 0.7)
        let selectDisposition = tapManager.emit(.keyDown(keyCode: .ansiF, modifiers: [], timestamp: 100.7))
        XCTAssertEqual(selectDisposition, .consume)

        // オーバーレイが閉じてからクリックが実行されていること
        XCTAssertFalse(overlay.isPresented)
        XCTAssertFalse(inputEngine.isCandidateModeActive)
        XCTAssertEqual(coordinator.sessionState, .idle)

        let events = timeline.snapshot
        let dismissIdx = try XCTUnwrap(events.lastIndex(of: "overlay.dismiss"))
        let clickIdx = try XCTUnwrap(events.lastIndex(of: "click.execute"))
        XCTAssertLessThan(dismissIdx, clickIdx, "Overlay must be dismissed before posting CGEvent click")

        XCTAssertEqual(clickExecutor.requests.count, 1)
        XCTAssertEqual(clickExecutor.requests.first?.action, .leftClick)
        XCTAssertEqual(clickExecutor.requests.first?.point, expectedTarget.center)
        XCTAssertEqual(clickExecutor.requests.first?.cursorPolicy, .stayAtTarget)

        // オンライン補正向けフックにホットキー押下瞬間スナップショットと選択要素が渡される
        XCTAssertEqual(selectionEvents.count, 1)
        let hookEvent = try XCTUnwrap(selectionEvents.first)
        XCTAssertEqual(hookEvent.gazeSnapshot, snapshotAtHotkey)
        XCTAssertEqual(hookEvent.selectedCandidate, expectedTarget)
        XCTAssertEqual(hookEvent.clickPoint, expectedTarget.center)
        XCTAssertEqual(hookEvent.pageIndex, 1)
        XCTAssertEqual(hookEvent.totalPages, 2)
        XCTAssertEqual(hookEvent.candidateIndex, 12)
        XCTAssertEqual(hookEvent.totalCandidateCount, 15)
        XCTAssertEqual(hookEvent.didExpandSearchRange, false)

        coordinator.stop()
    }

    // MARK: - Zero Candidates, Unestimatable States & All Cancel Paths

    func testZeroCandidatesShowsFeedbackAndResetsCleanly() async throws {
        let timeline = EventTimeline()
        let tapManager = MockEventTapManager()
        let inputEngine = InputControlEngine(
            eventTap: tapManager,
            frontmostAppObserver: MockFrontmostAppObserver()
        )
        let overlay = ObservingOverlayPresenter(timeline: timeline)
        let clickExecutor = RecordingClickExecutor(timeline: timeline)
        let searchEngine = UIElementSearchEngine(
            windowListProvider: StaticWindowListProvider(windows: []),
            accessibilityProvider: StaticAccessibilityProvider(rootsByWindowID: [:])
        )

        var pendingDismiss: (@MainActor () -> Void)?
        let coordinator = CandidateSelectionCoordinator(
            inputEngine: inputEngine,
            searchEngine: searchEngine,
            displayProvider: MockDisplayProvider(displays: [mainDisplay]),
            overlayPresenter: overlay,
            clickExecutor: clickExecutor,
            gazeSnapshotProvider: {
                .available(GazeSnapshot(point: QuartzPoint(x: 720, y: 450), timestamp: 1.0, modelMode: .headAndPupil))
            },
            feedbackDismissScheduler: { _, action in
                pendingDismiss = action
                return nil
            }
        )
        try coordinator.start()

        tapManager.emitRightOptionTap(at: 1.0)
        await waitUntil { coordinator.sessionState == .feedback(.noCandidates) }

        XCTAssertFalse(inputEngine.isCandidateModeActive)
        XCTAssertTrue(clickExecutor.requests.isEmpty)
        XCTAssertEqual(overlay.renderedStates.last, .feedback(kind: .noCandidates, anchorPoint: QuartzPoint(x: 720, y: 450)))

        // フィードバック自動終了後にクリーンな idle へ戻る
        pendingDismiss?()
        XCTAssertEqual(coordinator.sessionState, .idle)
        XCTAssertFalse(overlay.isPresented)
        XCTAssertFalse(inputEngine.isCandidateModeActive)

        coordinator.stop()
    }

    func testNoFaceUncalibratedAndCameraUnavailableShowFeedbackWithoutSearching() async throws {
        let timeline = EventTimeline()
        let tapManager = MockEventTapManager()
        let inputEngine = InputControlEngine(
            eventTap: tapManager,
            frontmostAppObserver: MockFrontmostAppObserver()
        )
        let overlay = ObservingOverlayPresenter(timeline: timeline)
        let clickExecutor = RecordingClickExecutor(timeline: timeline)
        let axProvider = StaticAccessibilityProvider(rootsByWindowID: [:])
        let searchEngine = UIElementSearchEngine(
            windowListProvider: StaticWindowListProvider(windows: []),
            accessibilityProvider: axProvider
        )

        var availability: GazeSnapshotAvailability = .noFace
        var pendingDismiss: (@MainActor () -> Void)?

        let coordinator = CandidateSelectionCoordinator(
            inputEngine: inputEngine,
            searchEngine: searchEngine,
            displayProvider: MockDisplayProvider(displays: [mainDisplay]),
            overlayPresenter: overlay,
            clickExecutor: clickExecutor,
            gazeSnapshotProvider: { availability },
            feedbackDismissScheduler: { _, action in
                pendingDismiss = action
                return nil
            }
        )
        try coordinator.start()

        let cases: [(GazeSnapshotAvailability, CandidateFeedbackKind)] = [
            (.noFace, .noFace),
            (.uncalibrated, .uncalibrated),
            (.cameraUnavailable, .cameraUnavailable),
        ]

        var time: TimeInterval = 1.0
        for (inputAvailability, expectedFeedback) in cases {
            availability = inputAvailability
            tapManager.emitRightOptionTap(at: time)
            time += 1.0

            XCTAssertEqual(coordinator.sessionState, .feedback(expectedFeedback))
            XCTAssertFalse(inputEngine.isCandidateModeActive)
            XCTAssertEqual(axProvider.queryCount, 0)
            XCTAssertTrue(clickExecutor.requests.isEmpty)

            pendingDismiss?()
            XCTAssertEqual(coordinator.sessionState, .idle)
            XCTAssertFalse(overlay.isPresented)
        }

        coordinator.stop()
    }

    func testAllCancelPathsCleanlyResetStateAndAllowImmediateRestart() async throws {
        let timeline = EventTimeline()
        let tapManager = MockEventTapManager()
        let appObserver = MockFrontmostAppObserver()
        let inputEngine = InputControlEngine(eventTap: tapManager, frontmostAppObserver: appObserver)
        let overlay = ObservingOverlayPresenter(timeline: timeline)
        let clickExecutor = RecordingClickExecutor(timeline: timeline)

        let window = WindowInfo(windowID: 1, ownerPID: 100, bounds: QuartzRect(x: 0, y: 0, width: 800, height: 600))
        let searchEngine = UIElementSearchEngine(
            windowListProvider: StaticWindowListProvider(windows: [window]),
            accessibilityProvider: StaticAccessibilityProvider(rootsByWindowID: [
                1: [
                    StaticAXNode(
                        role: "AXWindow",
                        frame: window.bounds,
                        children: [
                            StaticAXNode(role: "AXButton", title: "OK", frame: QuartzRect(x: 380, y: 280, width: 60, height: 28)),
                            StaticAXNode(role: "AXButton", title: "Cancel", frame: QuartzRect(x: 460, y: 280, width: 60, height: 28)),
                        ]
                    ),
                ],
            ])
        )

        var permissionRevokedCount = 0
        let coordinator = CandidateSelectionCoordinator(
            inputEngine: inputEngine,
            searchEngine: searchEngine,
            displayProvider: MockDisplayProvider(displays: [mainDisplay]),
            overlayPresenter: overlay,
            clickExecutor: clickExecutor,
            gazeSnapshotProvider: {
                .available(GazeSnapshot(point: QuartzPoint(x: 420, y: 300), timestamp: 1.0, modelMode: .headAndPupil))
            }
        )
        coordinator.onEventTapPermissionRevoked = { permissionRevokedCount += 1 }
        try coordinator.start()

        func openCandidates(at t: TimeInterval) async {
            tapManager.emitRightOptionTap(at: t)
            await waitUntil { coordinator.isPresentingCandidates }
            XCTAssertTrue(coordinator.isPresentingCandidates)
            XCTAssertTrue(inputEngine.isCandidateModeActive)
            XCTAssertTrue(overlay.isPresented)
        }

        func assertCleanlyReset(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(coordinator.sessionState, .idle, file: file, line: line)
            XCTAssertNil(coordinator.currentPage, file: file, line: line)
            XCTAssertFalse(inputEngine.isCandidateModeActive, file: file, line: line)
            XCTAssertFalse(overlay.isPresented, file: file, line: line)
            XCTAssertTrue(clickExecutor.requests.isEmpty, file: file, line: line)
        }

        // 1. Esc キーでキャンセル（down/up ともに消費）
        await openCandidates(at: 1.0)
        XCTAssertEqual(tapManager.emit(.keyDown(keyCode: .escape, modifiers: [], timestamp: 1.5)), .consume)
        XCTAssertEqual(tapManager.emit(.keyUp(keyCode: .escape, modifiers: [], timestamp: 1.55)), .consume)
        assertCleanlyReset()

        // 2. ホットキー再押し（右 Option 単押し）でキャンセル（イベントは消費）
        await openCandidates(at: 2.0)
        XCTAssertEqual(
            tapManager.emit(.flagsChanged(
                keyCode: .rightOption,
                modifiers: [.option],
                deviceFlags: ModifierKey.rightOption.deviceFlagMask,
                timestamp: 2.5
            )),
            .consume
        )
        XCTAssertEqual(
            tapManager.emit(.flagsChanged(
                keyCode: .rightOption,
                modifiers: [],
                deviceFlags: 0,
                timestamp: 2.6
            )),
            .consume
        )
        assertCleanlyReset()

        // 3. 未割当キー（z）でキャンセル（通常タイピングとして前面アプリへ透過）
        await openCandidates(at: 3.0)
        XCTAssertEqual(tapManager.emit(.keyDown(keyCode: .ansiZ, modifiers: [], timestamp: 3.5)), .passThrough)
        XCTAssertEqual(tapManager.emit(.keyUp(keyCode: .ansiZ, modifiers: [], timestamp: 3.55)), .passThrough)
        assertCleanlyReset()

        // 4. マウスクリック操作でキャンセル（透過）
        await openCandidates(at: 4.0)
        XCTAssertEqual(tapManager.emit(.mouseInteraction(kind: .leftDown, timestamp: 4.5)), .passThrough)
        assertCleanlyReset()

        // 5. マウススクロール操作でキャンセル（透過）
        await openCandidates(at: 5.0)
        XCTAssertEqual(tapManager.emit(.mouseInteraction(kind: .scrollWheel, timestamp: 5.5)), .passThrough)
        assertCleanlyReset()

        // 6. 前面アプリ切り替えでキャンセル
        await openCandidates(at: 6.0)
        appObserver.simulateSwitch()
        assertCleanlyReset()

        // 7. イベントタップ権限取消（tapDisabledByUserInput）でキャンセル＋通知
        await openCandidates(at: 7.0)
        _ = tapManager.emit(.tapDisabledByUserInput)
        assertCleanlyReset()
        XCTAssertEqual(permissionRevokedCount, 1)

        // キャンセル後に再びホットキーを押して正常起動できること
        await openCandidates(at: 8.0)
        coordinator.cancelSession()
        assertCleanlyReset()

        coordinator.stop()
    }

    func testHotkeyRepressWhileSearchingCancelsInFlightSearchCleanly() async throws {
        let timeline = EventTimeline()
        let tapManager = MockEventTapManager()
        let inputEngine = InputControlEngine(
            eventTap: tapManager,
            frontmostAppObserver: MockFrontmostAppObserver()
        )
        let overlay = ObservingOverlayPresenter(timeline: timeline)
        let clickExecutor = RecordingClickExecutor(timeline: timeline)

        let window = WindowInfo(windowID: 1, ownerPID: 100, bounds: QuartzRect(x: 0, y: 0, width: 800, height: 600))
        // 少し遅れて返る検索エンジン
        let slowAX = StaticAccessibilityProvider(
            rootsByWindowID: [
                1: [
                    StaticAXNode(
                        role: "AXWindow",
                        frame: window.bounds,
                        children: [
                            StaticAXNode(role: "AXButton", title: "SlowButton", frame: QuartzRect(x: 380, y: 280, width: 60, height: 28)),
                        ]
                    ),
                ],
            ],
            delayNanoseconds: 60_000_000
        )
        let searchEngine = UIElementSearchEngine(
            windowListProvider: StaticWindowListProvider(windows: [window]),
            accessibilityProvider: slowAX
        )

        let coordinator = CandidateSelectionCoordinator(
            inputEngine: inputEngine,
            searchEngine: searchEngine,
            displayProvider: MockDisplayProvider(displays: [mainDisplay]),
            overlayPresenter: overlay,
            clickExecutor: clickExecutor,
            gazeSnapshotProvider: {
                .available(GazeSnapshot(point: QuartzPoint(x: 400, y: 300), timestamp: 1.0, modelMode: .headAndPupil))
            }
        )
        try coordinator.start()

        // 1回目ホットキー → searching 開始
        tapManager.emitRightOptionTap(at: 1.0)
        guard case .searching = coordinator.sessionState else {
            XCTFail("Expected .searching state right after hotkey press")
            return
        }

        // 検索完了前にホットキーを再押し → 進行中検索をキャンセルして idle に戻る
        tapManager.emitRightOptionTap(at: 1.2)
        XCTAssertEqual(coordinator.sessionState, .idle)

        // 遅延検索の完了時刻を過ぎても候補オーバーレイが遅延表示されない
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(coordinator.sessionState, .idle)
        XCTAssertFalse(overlay.isPresented)
        XCTAssertFalse(inputEngine.isCandidateModeActive)

        coordinator.stop()
    }

    func testCancelInputsWhileSearchingNeverPresentStaleCandidates() async throws {
        let tapManager = MockEventTapManager()
        let appObserver = MockFrontmostAppObserver()
        let inputEngine = InputControlEngine(eventTap: tapManager, frontmostAppObserver: appObserver)
        let overlay = ObservingOverlayPresenter(timeline: EventTimeline())

        let window = WindowInfo(windowID: 1, ownerPID: 100, bounds: QuartzRect(x: 0, y: 0, width: 800, height: 600))
        let button = StaticAXNode(role: "AXButton", title: "Slow", frame: QuartzRect(x: 380, y: 280, width: 60, height: 28))
        let searchEngine = UIElementSearchEngine(
            windowListProvider: StaticWindowListProvider(windows: [window]),
            accessibilityProvider: StaticAccessibilityProvider(
                rootsByWindowID: [1: [StaticAXNode(role: "AXWindow", frame: window.bounds, children: [button])]],
                delayNanoseconds: 60_000_000
            )
        )
        let coordinator = CandidateSelectionCoordinator(
            inputEngine: inputEngine,
            searchEngine: searchEngine,
            displayProvider: MockDisplayProvider(displays: [mainDisplay]),
            overlayPresenter: overlay,
            clickExecutor: RecordingClickExecutor(timeline: EventTimeline()),
            gazeSnapshotProvider: {
                .available(GazeSnapshot(point: QuartzPoint(x: 400, y: 300), timestamp: 1.0, modelMode: .headAndPupil))
            }
        )
        try coordinator.start()

        let cancellations: [(String, @MainActor () -> Void)] = [
            ("escape", {
                XCTAssertEqual(tapManager.emit(.keyDown(keyCode: .escape, modifiers: [], timestamp: 0)), .consume)
                XCTAssertEqual(tapManager.emit(.keyUp(keyCode: .escape, modifiers: [], timestamp: 0)), .consume)
            }),
            ("typing", {
                XCTAssertEqual(tapManager.emit(.keyDown(keyCode: .ansiF, modifiers: [], timestamp: 0)), .passThrough)
                XCTAssertEqual(tapManager.emit(.keyUp(keyCode: .ansiF, modifiers: [], timestamp: 0)), .passThrough)
            }),
            ("click", {
                XCTAssertEqual(tapManager.emit(.mouseInteraction(kind: .leftDown, timestamp: 0)), .passThrough)
            }),
            ("scroll", {
                XCTAssertEqual(tapManager.emit(.mouseInteraction(kind: .scrollWheel, timestamp: 0)), .passThrough)
            }),
            ("app switch", { appObserver.simulateSwitch() }),
            ("tap revoked", { _ = tapManager.emit(.tapDisabledByUserInput) }),
            ("engine stop", { inputEngine.stop() }),
        ]

        var time: TimeInterval = 1.0
        for (name, cancel) in cancellations {
            tapManager.emitRightOptionTap(at: time)
            time += 1.0
            guard case .searching = coordinator.sessionState else {
                XCTFail("\(name): expected .searching")
                return
            }

            cancel()
            XCTAssertEqual(coordinator.sessionState, .idle, name)
            XCTAssertFalse(inputEngine.isSearchPending, name)

            try? await Task.sleep(nanoseconds: 100_000_000)
            XCTAssertEqual(coordinator.sessionState, .idle, name)
            XCTAssertFalse(overlay.isPresented, name)
            XCTAssertFalse(inputEngine.isCandidateModeActive, name)
        }

        coordinator.stop()
    }

    // MARK: - GazePrototypeController Integration

    private final class MockCameraDiscovery: CameraDiscovering, @unchecked Sendable {
        let cameras: [CameraDeviceInfo]
        init(cameras: [CameraDeviceInfo]) { self.cameras = cameras }
        func availableCameras() -> [CameraDeviceInfo] { cameras }
        func startObservingChanges(_ onChange: @escaping @Sendable ([CameraDeviceInfo]) -> Void) {}
        func stopObservingChanges() {}
    }

    private final class MockCameraAuthorization: CameraAuthorizationChecking, @unchecked Sendable {
        func currentStatus() -> CameraAuthorizationStatus { .authorized }
        func requestAccess() async -> Bool { true }
    }

    private final class MockCameraSession: CameraSessionControlling, @unchecked Sendable {
        private var onFrame: (@Sendable ([FaceFeatureSample], TimeInterval) -> Void)?
        func startCapture(
            deviceID: CameraIdentifier,
            configuration: CaptureConfiguration,
            onFrame: @escaping @Sendable ([FaceFeatureSample], TimeInterval) -> Void,
            onError: @escaping @Sendable (String) -> Void
        ) {
            self.onFrame = onFrame
        }
        func stopCapture() { onFrame = nil }
        func emit(samples: [FaceFeatureSample], at timestamp: TimeInterval) {
            onFrame?(samples, timestamp)
        }
    }

    private final class MockPowerObserver: SystemPowerAndLockObserving, @unchecked Sendable {
        func startObserving(
            onSuspend: @escaping @Sendable (SystemSuspensionReason) -> Void,
            onResume: @escaping @Sendable (SystemSuspensionReason) -> Void
        ) {}
        func stopObserving() {}
    }

    private final class MockCalibrationOverlay: CalibrationOverlayPresenting {
        var onManualConfirm: (() -> Void)?
        var onCancel: (() -> Void)?
        func present(displays: [DisplayInfo]) {}
        func render(state: CalibrationSessionState) {}
        func dismiss() {}
    }

    private final class MockGazeOverlay: GazeOverlayPresenting {
        private(set) var isPresented = false
        var windowIDs: Set<UInt32> = [8888]
        func present(displays: [DisplayInfo]) { isPresented = true }
        func render(state: GazeOverlayState) {}
        func dismiss() { isPresented = false }
    }

    private final class DelayedCameraAuthorization: CameraAuthorizationChecking, @unchecked Sendable {
        var onRequestAccess: (@Sendable () async -> Void)?
        func currentStatus() -> CameraAuthorizationStatus { .notDetermined }
        func requestAccess() async -> Bool {
            await onRequestAccess?()
            return true
        }
    }

    private func makeLifecycleController(
        authorization: any CameraAuthorizationChecking,
        tapManager: MockEventTapManager
    ) -> (GazePrototypeController, FaceCapturePipeline) {
        let camera = CameraDeviceInfo(
            id: CameraIdentifier(uniqueID: "built-in-cam"),
            localizedName: "Built-in Camera",
            isBuiltIn: true
        )
        let displayProvider = MockDisplayProvider(displays: [mainDisplay])
        let store = JSONCalibrationStore(
            directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("kokokamo-lifecycle-\(UUID().uuidString)", isDirectory: true)
        )
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: MockCameraDiscovery(cameras: [camera]),
            authorizationChecker: authorization,
            sessionController: MockCameraSession(),
            powerAndLockObserver: MockPowerObserver()
        )
        let controller = GazePrototypeController(
            pipeline: pipeline,
            displayProvider: displayProvider,
            store: store,
            calibrationCoordinator: CalibrationSessionCoordinator(
                displayProvider: displayProvider,
                store: store,
                overlayPresenter: MockCalibrationOverlay(),
                tickInterval: 0,
                clock: { 0 }
            ),
            validationCoordinator: ValidationSessionCoordinator(
                displayProvider: displayProvider,
                store: store,
                overlayPresenter: MockCalibrationOverlay(),
                tickInterval: 0,
                clock: { 0 }
            ),
            gazeOverlay: MockGazeOverlay()
        )
        controller.attachCandidateSelectionCoordinator(CandidateSelectionCoordinator(
            inputEngine: InputControlEngine(
                eventTap: tapManager,
                frontmostAppObserver: MockFrontmostAppObserver()
            ),
            searchEngine: UIElementSearchEngine(
                windowListProvider: StaticWindowListProvider(windows: []),
                accessibilityProvider: StaticAccessibilityProvider(rootsByWindowID: [:])
            ),
            displayProvider: displayProvider,
            overlayPresenter: ObservingOverlayPresenter(timeline: EventTimeline()),
            clickExecutor: RecordingClickExecutor(timeline: EventTimeline()),
            gazeSnapshotProvider: { .noFace }
        ))
        return (controller, pipeline)
    }

    func testPermissionRevocationStopsCameraAndRetryRestartsIt() {
        let tapManager = MockEventTapManager()
        let (controller, pipeline) = makeLifecycleController(
            authorization: MockCameraAuthorization(),
            tapManager: tapManager
        )
        controller.start()
        XCTAssertTrue(pipeline.pipelineState.isRunning)

        _ = tapManager.emit(.tapDisabledByUserInput)

        XCTAssertEqual(pipeline.pipelineState, .stopped)
        XCTAssertNil(controller.latestGazeSnapshot)
        XCTAssertEqual(controller.candidateInputStatus, .permissionRevoked)

        XCTAssertTrue(controller.retryCandidateInputStart())
        XCTAssertTrue(pipeline.pipelineState.isRunning)

        controller.stop()
    }

    func testStopDuringPermissionRequestDoesNotStartInputMonitoring() async {
        let authorization = DelayedCameraAuthorization()
        let tapManager = MockEventTapManager()
        let (controller, pipeline) = makeLifecycleController(
            authorization: authorization,
            tapManager: tapManager
        )
        authorization.onRequestAccess = { await MainActor.run { controller.stop() } }

        await controller.startWithPermissionRequest()

        XCTAssertEqual(pipeline.pipelineState, .stopped)
        XCTAssertFalse(tapManager.isRunning)
        XCTAssertEqual(controller.candidateInputStatus, .stopped)
    }

    func testPrototypeControllerFeedsGazeSnapshotWhenDebugOverlayDisabledAndCancelsOnPause() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kokokamo-p2-integration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = JSONCalibrationStore(directoryURL: tempDir)
        let camera = CameraDeviceInfo(
            id: CameraIdentifier(uniqueID: "built-in-cam"),
            localizedName: "Built-in Camera",
            isBuiltIn: true
        )
        let displays = [mainDisplay]

        func syntheticFaceSample(for point: QuartzPoint, timestamp: TimeInterval) -> FaceFeatureSample {
            let nx = (point.x - 720.0) / 720.0
            let ny = (point.y - 450.0) / 450.0
            let eye = EyeFeature(
                pupilRelativePosition: NormalizedPoint(x: 0.5 + 0.08 * nx, y: 0.5 - 0.08 * ny),
                aspectRatio: 0.30
            )
            return FaceFeatureSample(
                timestamp: timestamp,
                confidence: 0.99,
                headPose: HeadPose(yaw: 0.30 * nx, pitch: -0.22 * ny, roll: 0),
                boundingBox: NormalizedRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4),
                leftEye: eye,
                rightEye: eye,
                quality: FaceFeatureQuality(
                    leftEyeAspectRatio: 0.30,
                    rightEyeAspectRatio: 0.30,
                    averageEyeAspectRatio: 0.30,
                    hasLeftPupil: true,
                    hasRightPupil: true,
                    isLikelyBlinking: false,
                    hasCompleteHeadPose: true
                )
            )
        }

        // 単純な線形モデルを学習・保存
        let targets = CalibrationPointGenerator.generate(for: displays)
        let samples = targets.map { target in
            GazeCalibrationSample(
                sample: syntheticFaceSample(for: target.point, timestamp: 0),
                target: target.point
            )
        }
        let headOnly = try GazeEstimationModel.train(
            samples: samples,
            configuration: GazeModelConfiguration(mode: .headOnly)
        )
        let headAndPupil = try GazeEstimationModel.train(
            samples: samples,
            configuration: GazeModelConfiguration(mode: .headAndPupil)
        )
        let record = CalibrationRecord(
            key: CalibrationKey(cameraID: camera.id, displays: displays),
            model: headAndPupil,
            headOnlyModel: headOnly,
            calibrationPointCount: samples.count
        )
        try store.save(record)

        let displayProvider = MockDisplayProvider(displays: displays)
        let session = MockCameraSession()
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: MockCameraDiscovery(cameras: [camera]),
            authorizationChecker: MockCameraAuthorization(),
            sessionController: session,
            powerAndLockObserver: MockPowerObserver()
        )
        let controller = GazePrototypeController(
            pipeline: pipeline,
            displayProvider: displayProvider,
            store: store,
            calibrationCoordinator: CalibrationSessionCoordinator(
                displayProvider: displayProvider,
                store: store,
                overlayPresenter: MockCalibrationOverlay(),
                tickInterval: 0,
                clock: { 0 }
            ),
            validationCoordinator: ValidationSessionCoordinator(
                displayProvider: displayProvider,
                store: store,
                overlayPresenter: MockCalibrationOverlay(),
                tickInterval: 0,
                clock: { 0 }
            ),
            gazeOverlay: MockGazeOverlay(),
            isOverlayEnabled: false,
            autoValidateAfterCalibration: false
        )

        let timeline = EventTimeline()
        let tapManager = MockEventTapManager()
        let inputEngine = InputControlEngine(
            eventTap: tapManager,
            frontmostAppObserver: MockFrontmostAppObserver()
        )
        let overlay = ObservingOverlayPresenter(timeline: timeline)
        let clickExecutor = RecordingClickExecutor(timeline: timeline)
        let window = WindowInfo(windowID: 1, ownerPID: 50, bounds: QuartzRect(x: 0, y: 0, width: 1440, height: 900))
        let searchEngine = UIElementSearchEngine(
            windowListProvider: StaticWindowListProvider(windows: [window]),
            accessibilityProvider: StaticAccessibilityProvider(rootsByWindowID: [
                1: [
                    StaticAXNode(
                        role: "AXWindow",
                        frame: window.bounds,
                        children: [
                            StaticAXNode(
                                role: "AXButton",
                                title: "CenterButton",
                                frame: QuartzRect(x: 690, y: 435, width: 60, height: 30)
                            ),
                        ]
                    ),
                ],
            ])
        )
        let candidateCoordinator = CandidateSelectionCoordinator(
            inputEngine: inputEngine,
            searchEngine: searchEngine,
            displayProvider: displayProvider,
            overlayPresenter: overlay,
            clickExecutor: clickExecutor,
            gazeSnapshotProvider: { [weak controller] in
                controller?.currentGazeSnapshotAvailability ?? .cameraUnavailable
            },
            excludedWindowIDsProvider: { [weak controller] in
                controller?.gazeOverlayWindowIDs ?? []
            }
        )
        controller.attachCandidateSelectionCoordinator(candidateCoordinator)

        var forwardedEvents: [CandidateSelectionEvent] = []
        controller.onCandidateSelected = { forwardedEvents.append($0) }

        controller.start()
        XCTAssertEqual(controller.snapshot.candidateInputStatus, .running)

        // デバッグ用の視線点オーバーレイが OFF でもフレームから視線スナップショットが更新される
        let centerFace = syntheticFaceSample(for: QuartzPoint(x: 720, y: 450), timestamp: 1.0)
        session.emit(samples: [centerFace], at: 1.0)
        await waitUntil {
            if case .available = controller.currentGazeSnapshotAvailability { return true }
            return false
        }

        // ホットキー押下 → 候補表示 → "f" でクリック → controller.onCandidateSelected へ転送
        tapManager.emitRightOptionTap(at: 2.0)
        await waitUntil { candidateCoordinator.isPresentingCandidates }
        XCTAssertTrue(candidateCoordinator.isPresentingCandidates)
        XCTAssertEqual(tapManager.emit(.keyDown(keyCode: .ansiF, modifiers: [], timestamp: 2.5)), .consume)
        XCTAssertEqual(tapManager.emit(.keyUp(keyCode: .ansiF, modifiers: [], timestamp: 2.55)), .consume)
        XCTAssertEqual(clickExecutor.requests.count, 1)
        XCTAssertEqual(forwardedEvents.count, 1)
        XCTAssertEqual(forwardedEvents.first?.selectedCandidate.title, "CenterButton")

        // 候補表示中にカメラ一時停止したら候補オーバーレイもクリーンにキャンセルされる
        tapManager.emitRightOptionTap(at: 3.0)
        await waitUntil { candidateCoordinator.isPresentingCandidates }
        XCTAssertTrue(candidateCoordinator.isPresentingCandidates)
        controller.togglePause()
        XCTAssertEqual(candidateCoordinator.sessionState, .idle)
        XCTAssertFalse(overlay.isPresented)
        XCTAssertEqual(controller.currentGazeSnapshotAvailability, .cameraUnavailable)

        controller.stop()
    }
}
