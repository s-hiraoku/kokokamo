import Foundation

/// 試作1アプリの現在の動作モード。
public enum PrototypeActivity: Equatable, Sendable {
    case idle
    case calibrating
    case validating
}

/// ホットキー入力監視・候補選択機能の稼働状態。
public enum CandidateInputStatus: Equatable, Sendable {
    case disabled
    case stopped
    case running
    case permissionRequired(EventTapPermissionStatus)
    case permissionRevoked
    case failed
}

/// メニューバー UI 描画用の状態スナップショット。
public struct PrototypeStatusSnapshot: Equatable, Sendable {
    public let pipelineState: CapturePipelineState
    public let activity: PrototypeActivity
    public let isCalibrated: Bool
    public let isOverlayEnabled: Bool
    public let selectedModelMode: GazeModelMode
    public let canSelectHeadAndPupil: Bool
    public let canSelectHeadOnly: Bool
    public let canStartValidation: Bool
    public let activeRecord: CalibrationRecord?
    public let lastValidationReport: GazeValidationReport?
    public let statusMessage: String
    public let candidateInputStatus: CandidateInputStatus
    public let permissionState: PermissionOverallState
    public let permissionSnapshot: PermissionSnapshot
    public let isOnlineCalibrationEnabled: Bool
    public let hasOnlineCalibrationOffset: Bool
    public let activeHotkey: Hotkey
    public let availableCameras: [CameraDeviceInfo]
    public let selectedCamera: CameraDeviceInfo?
    public let settings: AppSettings

    public init(
        pipelineState: CapturePipelineState,
        activity: PrototypeActivity,
        isCalibrated: Bool,
        isOverlayEnabled: Bool,
        selectedModelMode: GazeModelMode,
        canSelectHeadAndPupil: Bool,
        canSelectHeadOnly: Bool,
        canStartValidation: Bool,
        activeRecord: CalibrationRecord?,
        lastValidationReport: GazeValidationReport?,
        statusMessage: String,
        candidateInputStatus: CandidateInputStatus = .disabled,
        permissionState: PermissionOverallState = .allGranted,
        permissionSnapshot: PermissionSnapshot = .allBaselineGranted,
        isOnlineCalibrationEnabled: Bool = false,
        hasOnlineCalibrationOffset: Bool = false,
        activeHotkey: Hotkey = .default,
        availableCameras: [CameraDeviceInfo] = [],
        selectedCamera: CameraDeviceInfo? = nil,
        settings: AppSettings = .default
    ) {
        self.pipelineState = pipelineState
        self.activity = activity
        self.isCalibrated = isCalibrated
        self.isOverlayEnabled = isOverlayEnabled
        self.selectedModelMode = selectedModelMode
        self.canSelectHeadAndPupil = canSelectHeadAndPupil
        self.canSelectHeadOnly = canSelectHeadOnly
        self.canStartValidation = canStartValidation
        self.activeRecord = activeRecord
        self.lastValidationReport = lastValidationReport
        self.statusMessage = statusMessage
        self.candidateInputStatus = candidateInputStatus
        self.permissionState = permissionState
        self.permissionSnapshot = permissionSnapshot
        self.isOnlineCalibrationEnabled = isOnlineCalibrationEnabled
        self.hasOnlineCalibrationOffset = hasOnlineCalibrationOffset
        self.activeHotkey = activeHotkey
        self.availableCameras = availableCameras
        self.selectedCamera = selectedCamera
        self.settings = settings
    }

    /// メニューバー UI 表示用のプレゼンテーションモデル。
    public var menuBarPresentation: MenuBarPresentation {
        MenuBarPresentation(snapshot: self)
    }

    /// メニューバー上のカメラ稼働状態表示文字列。
    public var cameraStatusTitle: String {
        switch pipelineState {
        case .running(let camera):
            return "カメラ: 稼働中（\(camera.localizedName)）"
        case .pausedByUser:
            return "カメラ: 一時停止中"
        case .suspended:
            return "カメラ: スリープ／画面ロックにより停止中"
        case .unauthorized:
            return "カメラ: 権限が未許可です"
        case .noCamera:
            return "カメラ: 利用可能なカメラが見つかりません"
        case .failed(let message):
            return "カメラ: エラー（\(message)）"
        case .stopped:
            return "カメラ: 停止中"
        }
    }

    /// 現在実際に推論に使われる推定モード。
    private var effectiveModelMode: GazeModelMode {
        switch selectedModelMode {
        case .headAndPupil:
            if canSelectHeadAndPupil { return .headAndPupil }
            if canSelectHeadOnly { return .headOnly }
            return .headAndPupil
        case .headOnly:
            if canSelectHeadOnly { return .headOnly }
            if canSelectHeadAndPupil { return .headAndPupil }
            return .headOnly
        }
    }

    /// メニューバー上のキャリブレーション・検証状態文字列。
    public var modelStatusTitle: String {
        guard let record = activeRecord else {
            return "キャリブレーション: 未実施"
        }
        let mode = effectiveModelMode
        let modeText = mode == .headAndPupil ? "瞳補正あり" : "頭のみ"
        if let metrics = record.metadata.validationMetrics(for: mode) {
            let medianText = String(format: "%.0fpt", metrics.medianError)
            let p90Text = String(format: "%.0fpt", metrics.p90Error)
            return "キャリブレーション済み（\(modeText) / 中央値 \(medianText)・p90 \(p90Text)）"
        }
        return "キャリブレーション済み（\(modeText) / 未測定）"
    }

    /// 一時停止／再開メニュー項目のタイトル。
    public var pauseResumeTitle: String {
        switch pipelineState {
        case .pausedByUser, .stopped:
            return "カメラを再開"
        default:
            return "カメラを一時停止"
        }
    }

    /// メニューバー上のホットキー・候補クリック稼働状態文字列。
    public var candidateInputStatusTitle: String {
        switch candidateInputStatus {
        case .disabled:
            return "ホットキー: 無効"
        case .stopped:
            return "ホットキー: 停止中"
        case .running:
            return "ホットキー: 稼働中（\(activeHotkey.displayName)）"
        case .permissionRequired(let status):
            if !status.isAccessibilityTrusted && !status.isListenEventAccessGranted {
                return "ホットキー: アクセシビリティ・入力監視権限が必要です"
            }
            if !status.isAccessibilityTrusted {
                return "ホットキー: アクセシビリティ権限が必要です"
            }
            return "ホットキー: 入力監視権限が必要です"
        case .permissionRevoked:
            return "ホットキー: 権限が取り消されました（再開してください）"
        case .failed:
            return "ホットキー: イベント監視を開始できませんでした"
        }
    }

    /// ホットキー監視の再試行メニューを有効にすべきか。
    public var canRetryCandidateInput: Bool {
        switch candidateInputStatus {
        case .permissionRequired, .permissionRevoked, .failed, .stopped:
            return true
        case .disabled, .running:
            return false
        }
    }
}

/// 試作1の全機能（常時視線推定＋リアルタイムオーバーレイ、9点キャリブレーション、
/// 検証点ズレ測定、頭のみ／瞳補正あり切替、一時停止／再開）を統合管理するコントローラ。
@MainActor
public final class GazePrototypeController {
    private enum PendingAction {
        case calibration
        case validation
    }

    public let pipeline: FaceCapturePipeline
    public let calibrationCoordinator: CalibrationSessionCoordinator
    public let validationCoordinator: ValidationSessionCoordinator

    public var autoValidateAfterCalibration: Bool
    public private(set) var isOverlayEnabled: Bool
    public private(set) var selectedModelMode: GazeModelMode
    public private(set) var activeRecord: CalibrationRecord?
    public private(set) var lastValidationReport: GazeValidationReport?
    public private(set) var currentDisplays: [DisplayInfo] = []
    public private(set) var lastStatusMessage: String = "待機中"
    public private(set) var candidateSelectionCoordinator: CandidateSelectionCoordinator?
    public private(set) var candidateInputStatus: CandidateInputStatus = .disabled
    public private(set) var latestGazeSnapshot: GazeSnapshot?
    public private(set) var permissionMonitor: PermissionMonitor?
    public private(set) var isOnlineCalibrationEnabled: Bool = false
    public private(set) var hasOnlineCalibrationOffset: Bool = false
    public private(set) var settings: AppSettings

    public var onSnapshotChange: ((PrototypeStatusSnapshot) -> Void)?
    public var onValidationReport: ((GazeValidationReport) -> Void)?
    /// 候補選択・クリック完了イベントの転送フック（試作3のオンライン補正で利用）。
    public var onCandidateSelected: ((CandidateSelectionEvent) -> Void)?
    /// オンライン補正のリセット要求フック（試作3で接続）。
    public var onResetOnlineCalibration: (() -> Void)?

    private let displayProvider: any DisplayProviding
    private let store: any CalibrationStoring
    private let settingsStore: any AppSettingsStoring
    private let gazeOverlay: any GazeOverlayPresenting

    private var gazeEstimator: GazeEstimator
    private var headOnlyModel: GazeEstimationModel?
    private var headAndPupilModel: GazeEstimationModel?
    private var pendingAction: PendingAction?
    /// 開始要求の世代。`stop()` より前に権限応答を待っていた要求を無効化する。
    private var startRequestGeneration: UInt64 = 0
    /// 入力監視の権限取消でカメラを停止したか。監視の再試行に成功したらカメラも再開する。
    private var isCameraStoppedByPermissionRevocation = false
    /// コントローラが起動済みか（権限復帰時の自動再開判定に使う）。
    private var isStarted = false
    /// 権限取消前にユーザーが明示的に一時停止していたか。
    private var wasPausedByUserBeforePermissionStop = false
    /// 権限遷移ハンドラの再入を防ぐフラグ。
    private var isHandlingPermissionTransition = false

    /// ホットキー押下時点での視線推定スナップショット取得可否。
    public var currentGazeSnapshotAvailability: GazeSnapshotAvailability {
        guard pipeline.pipelineState.isRunning, activity == .idle else {
            return .cameraUnavailable
        }
        guard activeRecord != nil, gazeEstimator.model != nil else {
            return .uncalibrated
        }
        guard let latestGazeSnapshot else {
            return .noFace
        }
        return .available(latestGazeSnapshot)
    }

    public var gazeOverlayWindowIDs: Set<UInt32> {
        gazeOverlay.windowIDs
    }

    public var activity: PrototypeActivity {
        if calibrationCoordinator.isRunning {
            return .calibrating
        }
        if validationCoordinator.isRunning {
            return .validating
        }
        return .idle
    }

    public var snapshot: PrototypeStatusSnapshot {
        PrototypeStatusSnapshot(
            pipelineState: pipeline.pipelineState,
            activity: activity,
            isCalibrated: activeRecord != nil,
            isOverlayEnabled: isOverlayEnabled,
            selectedModelMode: selectedModelMode,
            canSelectHeadAndPupil: headAndPupilModel != nil,
            canSelectHeadOnly: headOnlyModel != nil,
            canStartValidation: activeRecord != nil && headOnlyModel != nil,
            activeRecord: activeRecord,
            lastValidationReport: lastValidationReport,
            statusMessage: lastStatusMessage,
            candidateInputStatus: candidateInputStatus,
            permissionState: permissionMonitor?.state ?? .allGranted,
            permissionSnapshot: permissionMonitor?.lastSnapshot ?? .allBaselineGranted,
            isOnlineCalibrationEnabled: isOnlineCalibrationEnabled,
            hasOnlineCalibrationOffset: hasOnlineCalibrationOffset,
            activeHotkey: settings.hotkey,
            availableCameras: pipeline.availableCameras,
            selectedCamera: pipeline.selectedCamera,
            settings: settings
        )
    }

    public init(
        pipeline: FaceCapturePipeline,
        displayProvider: any DisplayProviding,
        store: any CalibrationStoring,
        calibrationCoordinator: CalibrationSessionCoordinator,
        validationCoordinator: ValidationSessionCoordinator,
        gazeOverlay: any GazeOverlayPresenting,
        gazeEstimator: GazeEstimator = GazeEstimator(filter: OneEuroPointFilter()),
        initialModelMode: GazeModelMode = .headAndPupil,
        isOverlayEnabled: Bool = true,
        autoValidateAfterCalibration: Bool = true,
        permissionMonitor: PermissionMonitor? = nil,
        settingsStore: any AppSettingsStoring = InMemoryAppSettingsStore()
    ) {
        self.pipeline = pipeline
        self.displayProvider = displayProvider
        self.store = store
        self.settingsStore = settingsStore
        self.calibrationCoordinator = calibrationCoordinator
        self.validationCoordinator = validationCoordinator
        self.gazeOverlay = gazeOverlay
        self.gazeEstimator = gazeEstimator
        self.selectedModelMode = initialModelMode
        self.isOverlayEnabled = isOverlayEnabled
        self.autoValidateAfterCalibration = autoValidateAfterCalibration

        let loadedSettings = (try? settingsStore.load()) ?? .default
        self.settings = loadedSettings

        bindCallbacks()
        if pipeline.preferredCameraID != loadedSettings.preferredCameraID {
            pipeline.selectCamera(loadedSettings.preferredCameraID)
        }
        if let permissionMonitor {
            attachPermissionMonitor(permissionMonitor)
        }
    }

    public static func makeSystemDefault(
        store: any CalibrationStoring = JSONCalibrationStore.makeDefault(),
        settingsStore: any AppSettingsStoring = UserDefaultsAppSettingsStore(),
        autoValidateAfterCalibration: Bool = true,
        enableCandidateSelection: Bool = true,
        candidateConfiguration: CandidateSessionConfiguration = CandidateSessionConfiguration(
            excludedOwnerPIDs: [ProcessInfo.processInfo.processIdentifier]
        ),
        permissionMonitor: PermissionMonitor? = nil
    ) -> GazePrototypeController {
        let initialSettings = (try? settingsStore.load()) ?? .default
        let displayProvider = SystemDisplayProvider()
        let pipeline = FaceCapturePipeline.makeSystemDefault(
            preferredCameraID: initialSettings.preferredCameraID
        )
        let calibrationCoordinator = CalibrationSessionCoordinator(
            displayProvider: displayProvider,
            store: store,
            overlayPresenter: CalibrationOverlayWindowController(purpose: .calibration)
        )
        let validationCoordinator = ValidationSessionCoordinator(
            displayProvider: displayProvider,
            store: store,
            overlayPresenter: CalibrationOverlayWindowController(purpose: .validation)
        )
        let gazeOverlay = GazeOverlayWindowController()
        let resolvedPermissionMonitor = permissionMonitor ?? PermissionMonitor.makeSystemDefault()
        let controller = GazePrototypeController(
            pipeline: pipeline,
            displayProvider: displayProvider,
            store: store,
            calibrationCoordinator: calibrationCoordinator,
            validationCoordinator: validationCoordinator,
            gazeOverlay: gazeOverlay,
            autoValidateAfterCalibration: autoValidateAfterCalibration,
            permissionMonitor: resolvedPermissionMonitor,
            settingsStore: settingsStore
        )

        if enableCandidateSelection {
            var resolvedCandidateConfig = candidateConfiguration
            resolvedCandidateConfig.maxCandidatesPerPage = initialSettings.maxCandidatesPerPage
            resolvedCandidateConfig.labelCharacters = initialSettings.labelCharacters
            resolvedCandidateConfig.searchRadiusScale = initialSettings.searchRadiusScale

            let candidateCoordinator = CandidateSelectionCoordinator(
                inputEngine: InputControlEngine.makeSystemDefault(
                    configuration: InputControlConfiguration(hotkey: initialSettings.hotkey)
                ),
                searchEngine: UIElementSearchEngine.makeSystemDefault(),
                displayProvider: displayProvider,
                overlayPresenter: CandidateOverlayWindowController(),
                clickExecutor: CGEventMouseClickExecutor(),
                gazeSnapshotProvider: { [weak controller] in
                    controller?.currentGazeSnapshotAvailability ?? .cameraUnavailable
                },
                excludedWindowIDsProvider: { [weak controller] in
                    controller?.gazeOverlayWindowIDs ?? []
                },
                configuration: resolvedCandidateConfig
            )
            controller.attachCandidateSelectionCoordinator(candidateCoordinator)
        }

        return controller
    }

    /// 権限モニタ（状態機械・定期監視・システム設定ショートカット）を接続する。
    public func attachPermissionMonitor(_ monitor: PermissionMonitor) {
        permissionMonitor = monitor
        monitor.onTransition = { [weak self] transition in
            self?.handlePermissionTransition(transition)
        }
        if !monitor.state.isAllGranted {
            lastStatusMessage = monitor.state.statusSummary
            syncCandidateInputStatusForPermissionState(monitor.state, snapshot: monitor.lastSnapshot)
        }
        notifySnapshot()
    }

    /// 候補選択・クリック実行コーディネータを接続する。
    public func attachCandidateSelectionCoordinator(_ coordinator: CandidateSelectionCoordinator) {
        candidateSelectionCoordinator = coordinator
        applyCandidateSettings(settings)
        if let monitor = permissionMonitor, !monitor.state.isAllGranted {
            syncCandidateInputStatusForPermissionState(monitor.state, snapshot: monitor.lastSnapshot)
        } else {
            candidateInputStatus = coordinator.isRunning ? .running : .stopped
        }
        coordinator.onCandidateSelected = { [weak self] event in
            self?.onCandidateSelected?(event)
        }
        coordinator.onEventTapPermissionRevoked = { [weak self] in
            guard let self else { return }
            if let monitor = self.permissionMonitor {
                _ = monitor.reportEventTapRevoked()
                return
            }
            self.candidateSelectionCoordinator?.stop()
            self.stopCameraForPermissionRevocation()
            self.candidateInputStatus = .permissionRevoked
            self.lastStatusMessage = "アクセシビリティ／入力監視権限が取り消されたためホットキー監視を停止しました"
            self.notifySnapshot()
        }
        notifySnapshot()
    }

    /// 権限付与後などにホットキー入力監視の開始を再試行する。
    @discardableResult
    public func retryCandidateInputStart() -> Bool {
        if let monitor = permissionMonitor {
            _ = monitor.refreshNow()
            guard monitor.state.isAllGranted || monitor.state.isRevoked else {
                notifySnapshot()
                return false
            }
            attemptRecoveryFromPermissionIssue(monitor: monitor)
            return candidateInputStatus == .running
        }
        let started = startCandidateInputIfPossible()
        if started, isCameraStoppedByPermissionRevocation {
            isCameraStoppedByPermissionRevocation = false
            if pipeline.pipelineState == .stopped {
                pipeline.start()
                syncOverlayPresentation()
            }
        }
        notifySnapshot()
        return started
    }

    /// 権限状態を手動で即座に再確認する。
    public func refreshPermissions() {
        guard let monitor = permissionMonitor else {
            pipeline.refreshAuthorizationStatus()
            notifySnapshot()
            return
        }
        _ = monitor.refreshNow()
        notifySnapshot()
    }

    /// 指定した権限の macOS システム設定ペインを開く。
    @discardableResult
    public func openSystemSettings(for permission: AppPermissionKind) -> Bool {
        permissionMonitor?.openSystemSettings(for: permission) ?? false
    }

    /// 指定した権限の許可リクエスト（またはシステム設定オープン）を実行する。
    public func requestPermission(_ permission: AppPermissionKind) async {
        guard let monitor = permissionMonitor else { return }
        _ = await monitor.requestPermission(permission)
        notifySnapshot()
    }

    /// オンライン補正の連携状態とリセットハンドラを設定する（試作3向け連携フック）。
    public func configureOnlineCalibration(
        isEnabled: Bool,
        hasOffset: Bool = false,
        onReset: (() -> Void)? = nil
    ) {
        isOnlineCalibrationEnabled = isEnabled
        hasOnlineCalibrationOffset = isEnabled && hasOffset
        onResetOnlineCalibration = onReset
        notifySnapshot()
    }

    /// オンライン補正の適用有無を更新する。
    public func setHasOnlineCalibrationOffset(_ hasOffset: Bool) {
        hasOnlineCalibrationOffset = isOnlineCalibrationEnabled && hasOffset
        notifySnapshot()
    }

    /// オンライン補正オフセットをリセットする。
    public func resetOnlineCalibration() {
        guard isOnlineCalibrationEnabled, hasOnlineCalibrationOffset else { return }
        onResetOnlineCalibration?()
        hasOnlineCalibrationOffset = false
        lastStatusMessage = "オンライン補正をリセットしました"
        notifySnapshot()
    }

    // MARK: - Settings & Calibration Management

    /// バリデーションを通過した設定を永続化し、ホットキー・カメラ・候補表示パラメータへ即座に反映する。
    ///
    /// バリデーションまたは保存に失敗した場合は例外を投げ、稼働中の設定・ストアを変更しない。
    public func updateSettings(_ newSettings: AppSettings) throws {
        let normalized: AppSettings
        switch AppSettingsValidator.validate(newSettings) {
        case .success(let valid):
            normalized = valid
        case .failure(let failure):
            throw AppSettingsStoreError.validationFailed(failure.errors)
        }

        try settingsStore.save(normalized)
        settings = normalized

        applyCandidateSettings(normalized)

        if pipeline.preferredCameraID != normalized.preferredCameraID {
            pipeline.selectCamera(normalized.preferredCameraID)
        }

        refreshOverlayForCurrentTrackingState()
        notifySnapshot()
    }

    /// 設定を既定値へ戻して永続化・反映する。
    public func resetSettingsToDefault() throws {
        try updateSettings(.default)
    }

    /// 設定画面でホットキー記録中のみ、グローバルホットキーの発火・消費を一時抑止する。
    public func setHotkeyRecordingActive(_ isRecording: Bool) {
        candidateSelectionCoordinator?.inputEngine.isSuspended = isRecording
    }

    /// 接続中のカメラ一覧を最新化し、設定画面等へ反映する。
    public func refreshAvailableCameras() {
        pipeline.refreshAvailableCameras()
        notifySnapshot()
    }

    /// 保存済みキャリブレーション一覧を作成する（作成日時の新しい順）。
    public func savedCalibrationRecords() throws -> [CalibrationRecord] {
        try store.allRecords().sorted { $0.metadata.createdAt > $1.metadata.createdAt }
    }

    /// 指定キーの保存済みキャリブレーションを個別削除する。現在使用中のモデルなら未キャリブレーション状態へ戻す。
    @discardableResult
    public func deleteSavedCalibration(for key: CalibrationKey) throws -> Bool {
        let deleted = try store.delete(for: key)
        guard deleted else { return false }

        if activeRecord?.key == key {
            if validationCoordinator.isRunning {
                validationCoordinator.cancel()
            }
            candidateSelectionCoordinator?.cancelSession()
            clearLoadedModels()
            lastStatusMessage = "保存済みキャリブレーションを削除しました（未キャリブレーション）"
            syncOverlayPresentation()
        }
        notifySnapshot()
        return true
    }

    /// 保存済みキャリブレーションをすべて削除し、未キャリブレーション状態へ戻す。
    public func deleteAllSavedCalibrations() throws {
        try store.deleteAll()
        if activeRecord != nil {
            if validationCoordinator.isRunning {
                validationCoordinator.cancel()
            }
            candidateSelectionCoordinator?.cancelSession()
            clearLoadedModels()
            lastStatusMessage = "保存済みキャリブレーションをすべて削除しました（未キャリブレーション）"
            syncOverlayPresentation()
        }
        notifySnapshot()
    }

    private func applyCandidateSettings(_ newSettings: AppSettings) {
        guard let coordinator = candidateSelectionCoordinator else { return }
        coordinator.inputEngine.hotkey = newSettings.hotkey
        coordinator.configuration.maxCandidatesPerPage = newSettings.maxCandidatesPerPage
        coordinator.configuration.labelCharacters = newSettings.labelCharacters
        coordinator.configuration.searchRadiusScale = newSettings.searchRadiusScale
    }

    // MARK: - Lifecycle & Menu Actions

    /// カメラパイプラインを開始し、現在のカメラ×画面構成に一致するキャリブレーションを読み込む。
    public func start() {
        isStarted = true
        isCameraStoppedByPermissionRevocation = false
        refreshDisplays()

        if let monitor = permissionMonitor {
            monitor.startMonitoring()
            withPermissionTransitionGuard {
                _ = monitor.refreshNow()
            }
            if !monitor.state.isAllGranted {
                stopActiveFeaturesForPermissionIssue(state: monitor.state)
                return
            }
        }

        if !wasPausedByUserBeforePermissionStop {
            pipeline.start()
        }
        if let camera = pipeline.pipelineState.activeCamera {
            loadSavedCalibration(for: camera.id)
        }
        let startedInput = startCandidateInputIfPossible()
        if let monitor = permissionMonitor {
            if startedInput {
                withPermissionTransitionGuard {
                    _ = monitor.markEventTapStarted()
                }
            } else if !monitor.state.isAllGranted {
                stopActiveFeaturesForPermissionIssue(state: monitor.state)
                return
            }
        }
        syncOverlayPresentation()
        notifySnapshot()
    }

    /// 必要に応じてカメラ権限を要求したうえで開始する。
    public func startWithPermissionRequest() async {
        isStarted = true
        isCameraStoppedByPermissionRevocation = false
        let requestGeneration = startRequestGeneration
        refreshDisplays()

        if let monitor = permissionMonitor {
            monitor.startMonitoring()
            if monitor.lastSnapshot.camera == .notDetermined {
                _ = await monitor.requestPermission(.camera)
            }
            guard requestGeneration == startRequestGeneration else { return }
            start()
            return
        }

        await pipeline.startWithPermissionRequest()
        guard requestGeneration == startRequestGeneration else { return }
        if let camera = pipeline.pipelineState.activeCamera {
            loadSavedCalibration(for: camera.id)
        }
        _ = startCandidateInputIfPossible()
        syncOverlayPresentation()
        notifySnapshot()
    }

    /// アプリ終了時などの完全停止。
    public func stop() {
        isStarted = false
        startRequestGeneration &+= 1
        isCameraStoppedByPermissionRevocation = false
        wasPausedByUserBeforePermissionStop = false
        pendingAction = nil
        permissionMonitor?.stopMonitoring()
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.cancel()
        }
        if validationCoordinator.isRunning {
            validationCoordinator.cancel()
        }
        candidateSelectionCoordinator?.stop()
        if candidateSelectionCoordinator != nil {
            candidateInputStatus = .stopped
        }
        gazeOverlay.dismiss()
        pipeline.stop()
        gazeEstimator.resetFilter()
        latestGazeSnapshot = nil
        lastStatusMessage = "停止中"
        notifySnapshot()
    }

    /// カメラ処理を一時停止または再開する。
    public func togglePause() {
        if let monitor = permissionMonitor, !monitor.state.isAllGranted {
            lastStatusMessage = monitor.state.statusSummary
            notifySnapshot()
            return
        }
        switch pipeline.pipelineState {
        case .pausedByUser:
            wasPausedByUserBeforePermissionStop = false
            lastStatusMessage = "カメラを再開しています…"
            pipeline.resume()
        case .stopped:
            wasPausedByUserBeforePermissionStop = false
            lastStatusMessage = "カメラを開始しています…"
            Task { [weak self] in
                await self?.startWithPermissionRequest()
            }
        default:
            wasPausedByUserBeforePermissionStop = true
            pendingAction = nil
            if calibrationCoordinator.isRunning {
                calibrationCoordinator.cancel()
            }
            if validationCoordinator.isRunning {
                validationCoordinator.cancel()
            }
            candidateSelectionCoordinator?.cancelSession()
            gazeOverlay.dismiss()
            gazeEstimator.resetFilter()
            latestGazeSnapshot = nil
            lastStatusMessage = "一時停止中"
            pipeline.pause()
        }
        notifySnapshot()
    }

    /// 9 点キャリブレーションを開始（実行中ならキャンセル）する。
    public func toggleCalibration() {
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.cancel()
            return
        }
        startCalibration()
    }

    /// 9 点キャリブレーションを開始する。カメラ未稼働なら起動してから開始する。
    public func startCalibration() {
        if let monitor = permissionMonitor, !monitor.state.isAllGranted {
            pendingAction = nil
            lastStatusMessage = monitor.state.statusSummary
            notifySnapshot()
            return
        }
        if validationCoordinator.isRunning {
            validationCoordinator.cancel()
        }
        if let camera = pipeline.pipelineState.activeCamera {
            beginCalibration(with: camera)
            return
        }

        beginPendingActionIfPossible(.calibration, preparingMessage: "カメラを起動してキャリブレーションを準備中…")
    }

    /// 検証点ズレ測定を開始（実行中ならキャンセル）する。
    public func toggleValidation() {
        if validationCoordinator.isRunning {
            validationCoordinator.cancel()
            return
        }
        startValidation()
    }

    /// 保存済みモデルに対して検証点ズレ測定を開始する。
    public func startValidation() {
        if let monitor = permissionMonitor, !monitor.state.isAllGranted {
            pendingAction = nil
            lastStatusMessage = monitor.state.statusSummary
            notifySnapshot()
            return
        }
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.cancel()
        }
        refreshDisplays()
        if activeRecord == nil, let camera = pipeline.pipelineState.activeCamera ?? pipeline.selectedCamera {
            loadSavedCalibration(for: camera.id)
        }
        guard activeRecord != nil else {
            lastStatusMessage = "先に9点キャリブレーションを実施してください"
            notifySnapshot()
            return
        }

        if let camera = pipeline.pipelineState.activeCamera {
            beginValidation(for: camera.id)
            return
        }

        beginPendingActionIfPossible(.validation, preparingMessage: "カメラを起動してズレ測定を準備中…")
    }

    /// 表示に使う視線推定モデル（頭のみ／瞳補正あり）を切り替える。
    public func setModelMode(_ mode: GazeModelMode) {
        selectedModelMode = mode
        applyActiveModelToEstimator()
        refreshOverlayForCurrentTrackingState()
        lastStatusMessage = mode == .headAndPupil
            ? "推定モードを「瞳補正あり」に切り替えました"
            : "推定モードを「頭のみ」に切り替えました"
        notifySnapshot()
    }

    /// リアルタイム視線点オーバーレイ表示の ON / OFF を切り替える。
    public func setOverlayEnabled(_ enabled: Bool) {
        isOverlayEnabled = enabled
        syncOverlayPresentation()
        notifySnapshot()
    }

    /// オーバーレイ表示の ON / OFF を反転する。
    public func toggleOverlayEnabled() {
        setOverlayEnabled(!isOverlayEnabled)
    }

    /// ディスプレイ構成変更通知を受け取り、保存済みキャリブレーションを再照合しオーバーレイを再配置する。
    public func handleDisplayConfigurationChanged() {
        candidateSelectionCoordinator?.cancelSession()
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.cancel()
        }
        if validationCoordinator.isRunning {
            validationCoordinator.cancel()
        }
        refreshDisplays()
        if let camera = pipeline.pipelineState.activeCamera ?? pipeline.selectedCamera {
            loadSavedCalibration(for: camera.id)
        } else {
            clearLoadedModels()
        }
        if gazeOverlay.isPresented {
            gazeOverlay.dismiss()
        }
        syncOverlayPresentation()
        notifySnapshot()
    }

    // MARK: - Private Wiring

    private func withPermissionTransitionGuard(_ body: () -> Void) {
        let wasHandling = isHandlingPermissionTransition
        isHandlingPermissionTransition = true
        defer { isHandlingPermissionTransition = wasHandling }
        body()
    }

    private func handlePermissionTransition(_ transition: PermissionTransition) {
        guard !isHandlingPermissionTransition else { return }
        guard let monitor = permissionMonitor else { return }

        withPermissionTransitionGuard {
            if transition.shouldStopActiveFeatures {
                stopActiveFeaturesForPermissionIssue(state: transition.state)
                return
            }

            if transition.shouldAttemptRecovery {
                guard isStarted else {
                    notifySnapshot()
                    return
                }
                attemptRecoveryFromPermissionIssue(monitor: monitor)
                return
            }

            if transition.didBecomeAllGranted {
                if isStarted {
                    attemptRecoveryFromPermissionIssue(monitor: monitor)
                } else {
                    lastStatusMessage = transition.state.statusSummary
                    notifySnapshot()
                }
                return
            }

            if !transition.state.isAllGranted {
                syncCandidateInputStatusForPermissionState(transition.state, snapshot: monitor.lastSnapshot)
                lastStatusMessage = transition.state.statusSummary
            }
            notifySnapshot()
        }
    }

    private func stopActiveFeaturesForPermissionIssue(state: PermissionOverallState) {
        if pipeline.pipelineState == .pausedByUser {
            wasPausedByUserBeforePermissionStop = true
        }
        candidateSelectionCoordinator?.stop()
        stopCameraForPermissionRevocation()
        if let monitor = permissionMonitor {
            syncCandidateInputStatusForPermissionState(state, snapshot: monitor.lastSnapshot)
        } else if candidateSelectionCoordinator != nil {
            candidateInputStatus = state.isRevoked ? .permissionRevoked : .stopped
        }
        lastStatusMessage = state.statusSummary
        notifySnapshot()
    }

    private func syncCandidateInputStatusForPermissionState(
        _ state: PermissionOverallState,
        snapshot: PermissionSnapshot
    ) {
        guard candidateSelectionCoordinator != nil else { return }
        if state.isRevoked {
            candidateInputStatus = .permissionRevoked
            return
        }
        if !snapshot.isAccessibilityTrusted
            || (snapshot.isInputMonitoringRequired && !snapshot.isInputMonitoringGranted)
        {
            candidateInputStatus = .permissionRequired(
                EventTapPermissionStatus(
                    isAccessibilityTrusted: snapshot.isAccessibilityTrusted,
                    isListenEventAccessGranted: snapshot.isInputMonitoringGranted
                )
            )
        } else {
            candidateInputStatus = .stopped
        }
    }

    private func attemptRecoveryFromPermissionIssue(monitor: PermissionMonitor) {
        refreshDisplays()

        if candidateSelectionCoordinator != nil {
            let result = startCandidateInputReturningError()
            switch result {
            case .started:
                _ = monitor.markEventTapStarted()
            case .failed(let error):
                _ = monitor.reportEventTapStartFailed(error)
                if case .failedToCreateTap = error {
                    _ = monitor.reportRecoveryAttemptFailed(
                        requiresRestart: true,
                        failedPermission: monitor.isInputMonitoringRequired ? .inputMonitoring : .accessibility
                    )
                }
                stopActiveFeaturesForPermissionIssue(state: monitor.state)
                return
            case .disabled:
                break
            }
        }

        if wasPausedByUserBeforePermissionStop {
            isCameraStoppedByPermissionRevocation = false
            pipeline.refreshAuthorizationStatus()
            lastStatusMessage = "権限が復帰しました（カメラは一時停止中）"
        } else {
            isCameraStoppedByPermissionRevocation = false
            pipeline.refreshAuthorizationStatus()
            if !pipeline.pipelineState.isRunning {
                pipeline.start()
            }
            if let camera = pipeline.pipelineState.activeCamera {
                loadSavedCalibration(for: camera.id)
                lastStatusMessage = activeRecord != nil
                    ? "リアルタイム視線推定中"
                    : "未キャリブレーション（合わせ直しを実行してください）"
            } else if case .unauthorized = pipeline.pipelineState {
                _ = monitor.reportRecoveryAttemptFailed(
                    requiresRestart: true,
                    failedPermission: .camera
                )
                stopActiveFeaturesForPermissionIssue(state: monitor.state)
                return
            }
        }

        syncOverlayPresentation()
        notifySnapshot()
    }

    /// 権限取消時にカメラ推定を止める。ユーザーの一時停止はそのまま保つ。
    private func stopCameraForPermissionRevocation() {
        startRequestGeneration &+= 1
        pendingAction = nil
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.cancel()
        }
        if validationCoordinator.isRunning {
            validationCoordinator.cancel()
        }
        if pipeline.pipelineState != .pausedByUser {
            isCameraStoppedByPermissionRevocation = pipeline.pipelineState != .stopped
            pipeline.stop()
        }
        gazeOverlay.dismiss()
        gazeEstimator.resetFilter()
        latestGazeSnapshot = nil
    }

    private func bindCallbacks() {
        pipeline.onTrackingStateChange = { [weak self] trackingState in
            self?.handleTrackingStateChange(trackingState)
        }
        pipeline.onPipelineStateChange = { [weak self] pipelineState in
            self?.handlePipelineStateChange(pipelineState)
        }
        pipeline.onCameraDevicesChange = { [weak self] _ in
            self?.notifySnapshot()
        }
        calibrationCoordinator.onCompletion = { [weak self] outcome in
            self?.handleCalibrationCompletion(outcome)
        }
        validationCoordinator.onCompletion = { [weak self] outcome in
            self?.handleValidationCompletion(outcome)
        }
    }

    private func handlePipelineStateChange(_ state: CapturePipelineState) {
        if let pending = pendingAction {
            switch state {
            case .running(let camera):
                pendingAction = nil
                switch pending {
                case .calibration:
                    beginCalibration(with: camera)
                case .validation:
                    beginValidation(for: camera.id)
                }
                return
            case .unauthorized:
                pendingAction = nil
                lastStatusMessage = "カメラ権限が許可されていません"
            case .noCamera:
                pendingAction = nil
                lastStatusMessage = "利用可能なカメラが見つかりません"
            case .failed(let message):
                pendingAction = nil
                lastStatusMessage = "カメラ起動エラー: \(message)"
            case .suspended:
                pendingAction = nil
                lastStatusMessage = "スリープまたは画面ロック中のため開始できません"
            case .pausedByUser, .stopped:
                break
            }
            syncOverlayPresentation()
            notifySnapshot()
            return
        }

        if calibrationCoordinator.isRunning {
            calibrationCoordinator.handle(pipelineState: state)
            if !calibrationCoordinator.isRunning {
                lastStatusMessage = "カメラが停止または切り替わったためキャリブレーションを中止しました"
            }
        }
        if validationCoordinator.isRunning {
            validationCoordinator.handle(pipelineState: state)
            if !validationCoordinator.isRunning {
                lastStatusMessage = "カメラが停止または切り替わったためズレ測定を中止しました"
            }
        }

        switch state {
        case .running(let camera):
            refreshDisplays()
            if activeRecord?.key.cameraID != camera.id {
                loadSavedCalibration(for: camera.id)
            }
            if activity == .idle {
                lastStatusMessage = activeRecord != nil
                    ? "リアルタイム視線推定中"
                    : "未キャリブレーション（合わせ直しを実行してください）"
            }
        case .pausedByUser:
            candidateSelectionCoordinator?.cancelSession()
            gazeEstimator.resetFilter()
            latestGazeSnapshot = nil
            lastStatusMessage = "一時停止中"
        case .suspended:
            candidateSelectionCoordinator?.cancelSession()
            gazeEstimator.resetFilter()
            latestGazeSnapshot = nil
            lastStatusMessage = "スリープ／画面ロックにより停止中"
        case .unauthorized:
            candidateSelectionCoordinator?.cancelSession()
            gazeEstimator.resetFilter()
            latestGazeSnapshot = nil
            lastStatusMessage = "カメラ権限が許可されていません"
            if let monitor = permissionMonitor, !isHandlingPermissionTransition {
                _ = monitor.refreshNow()
                if !monitor.state.isAllGranted {
                    return
                }
            }
        case .noCamera:
            candidateSelectionCoordinator?.cancelSession()
            gazeEstimator.resetFilter()
            latestGazeSnapshot = nil
            lastStatusMessage = "カメラが見つかりません"
        case .failed(let message):
            candidateSelectionCoordinator?.cancelSession()
            gazeEstimator.resetFilter()
            latestGazeSnapshot = nil
            lastStatusMessage = "カメラエラー: \(message)"
            if let monitor = permissionMonitor, !isHandlingPermissionTransition {
                _ = monitor.refreshNow()
                if !monitor.state.isAllGranted {
                    return
                }
            }
        case .stopped:
            candidateSelectionCoordinator?.cancelSession()
            gazeEstimator.resetFilter()
            latestGazeSnapshot = nil
            lastStatusMessage = "停止中"
        }

        syncOverlayPresentation()
        notifySnapshot()
    }

    private func handleTrackingStateChange(_ trackingState: FaceTrackingState) {
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.ingest(trackingState: trackingState)
            return
        }
        if validationCoordinator.isRunning {
            validationCoordinator.ingest(trackingState: trackingState)
            return
        }
        guard pipeline.pipelineState.isRunning else { return }

        guard activeRecord != nil, let activeModel = gazeEstimator.model else {
            latestGazeSnapshot = nil
            if isOverlayEnabled {
                ensureOverlayPresented()
                gazeOverlay.render(state: .uncalibrated)
            }
            return
        }

        let effectiveMode = activeModel.mode
        let errorMargin = activeRecord?.metadata.recommendedSearchErrorMargin(for: effectiveMode)
        if let output = gazeEstimator.process(trackingState) {
            latestGazeSnapshot = GazeSnapshot(
                point: output.smoothedPoint,
                timestamp: output.timestamp,
                modelMode: effectiveMode,
                validationErrorMargin: errorMargin
            )
            if isOverlayEnabled {
                ensureOverlayPresented()
                let radius = GazeOverlayLayout.guideRadius(
                    for: output.smoothedPoint,
                    in: currentDisplays,
                    shortSideRatio: settings.effectiveSearchRadiusShortSideRatio,
                    validationErrorMargin: errorMargin
                )
                gazeOverlay.render(
                    state: .tracking(
                        point: output.smoothedPoint,
                        guideRadius: radius,
                        mode: effectiveMode
                    )
                )
            }
        } else {
            latestGazeSnapshot = nil
            if isOverlayEnabled {
                ensureOverlayPresented()
                gazeOverlay.render(state: .noFace(mode: effectiveMode))
            }
        }
    }

    private func beginCalibration(with camera: CameraDeviceInfo) {
        candidateSelectionCoordinator?.cancelSession()
        gazeOverlay.dismiss()
        gazeEstimator.resetFilter()
        latestGazeSnapshot = nil
        lastStatusMessage = "キャリブレーション中（\(camera.localizedName)）"
        calibrationCoordinator.start(cameraID: camera.id)
        notifySnapshot()
    }

    private func beginPendingActionIfPossible(_ action: PendingAction, preparingMessage: String) {
        switch pipeline.pipelineState {
        case .running(let camera):
            switch action {
            case .calibration:
                beginCalibration(with: camera)
            case .validation:
                beginValidation(for: camera.id)
            }
        case .pausedByUser:
            // 明示的な再開なので、権限復帰時に参照する一時停止の記録も解除する。
            wasPausedByUserBeforePermissionStop = false
            pendingAction = action
            lastStatusMessage = preparingMessage
            notifySnapshot()
            pipeline.resume()
        case .stopped:
            pendingAction = action
            lastStatusMessage = preparingMessage
            notifySnapshot()
            Task { [weak self] in
                await self?.pipeline.startWithPermissionRequest()
            }
        case .unauthorized:
            pipeline.refreshAuthorizationStatus()
            if pipeline.pipelineState.activeCamera != nil {
                beginPendingActionIfPossible(action, preparingMessage: preparingMessage)
                return
            }
            pendingAction = nil
            lastStatusMessage = "カメラ権限が許可されていません"
            notifySnapshot()
        case .noCamera:
            pendingAction = nil
            lastStatusMessage = "利用可能なカメラが見つかりません"
            notifySnapshot()
        case .suspended:
            pendingAction = nil
            lastStatusMessage = "スリープまたは画面ロック中のため開始できません"
            notifySnapshot()
        case .failed(let message):
            pendingAction = nil
            lastStatusMessage = "カメラ起動エラー: \(message)"
            notifySnapshot()
        }
    }

    private func beginValidation(for cameraID: CameraIdentifier) {
        refreshDisplays()
        if activeRecord?.key.cameraID != cameraID {
            loadSavedCalibration(for: cameraID)
        }
        guard let record = activeRecord else {
            lastStatusMessage = "現在の構成に一致するキャリブレーションがありません"
            syncOverlayPresentation()
            notifySnapshot()
            return
        }

        candidateSelectionCoordinator?.cancelSession()
        gazeOverlay.dismiss()
        gazeEstimator.resetFilter()
        latestGazeSnapshot = nil
        lastStatusMessage = "検証点ズレ測定中…"
        validationCoordinator.start(record: record)
        notifySnapshot()
    }

    private func handleCalibrationCompletion(_ outcome: CalibrationSessionOutcome) {
        switch outcome {
        case .completed(let result):
            refreshDisplays()
            applyLoadedRecord(
                result.savedRecord,
                headOnly: result.models.headOnly,
                headAndPupil: result.models.headAndPupil
            )
            let collected = result.collection.collectedCount
            let total = result.collection.totalTargetCount
            if autoValidateAfterCalibration, pipeline.pipelineState.isRunning {
                lastStatusMessage = "キャリブレーション完了（\(collected)/\(total)点）・続けてズレ測定を開始します"
                notifySnapshot()
                validationCoordinator.start(record: result.savedRecord)
                notifySnapshot()
                return
            }
            lastStatusMessage = "キャリブレーション完了（\(collected)/\(total)点・モデル保存済み）"
        case .cancelled:
            lastStatusMessage = "キャリブレーションをキャンセルしました"
        case .failed(let error):
            switch error {
            case .noDisplays:
                lastStatusMessage = "失敗: 有効なディスプレイが見つかりません"
            case .displayQueryFailed(let detail):
                lastStatusMessage = "失敗: ディスプレイ取得エラー（\(detail)）"
            case .insufficientSamples(let required, let actual):
                lastStatusMessage = "失敗: 有効サンプル不足（\(actual)/\(required)点）"
            case .trainingFailed:
                lastStatusMessage = "失敗: モデルの学習に失敗しました"
            case .persistenceFailed:
                lastStatusMessage = "失敗: モデルの保存に失敗しました"
            }
        }

        syncOverlayPresentation()
        notifySnapshot()
    }

    private func handleValidationCompletion(_ outcome: ValidationSessionOutcome) {
        switch outcome {
        case .completed(let result):
            refreshDisplays()
            applyLoadedRecord(result.updatedRecord)
            lastValidationReport = result.report
            let preferred = result.report.preferredSummary
            let medianText = String(format: "%.0fpt", preferred.metrics.medianError)
            let p90Text = String(format: "%.0fpt", preferred.metrics.p90Error)
            if result.report.recommendedRecalibration {
                lastStatusMessage = "ズレ測定完了（中央値 \(medianText) / p90 \(p90Text)・合わせ直し推奨）"
            } else {
                lastStatusMessage = "ズレ測定完了（中央値 \(medianText) / p90 \(p90Text)・目安達成）"
            }
            syncOverlayPresentation()
            notifySnapshot()
            onValidationReport?(result.report)
            return
        case .cancelled:
            lastStatusMessage = "ズレ測定をキャンセルしました"
        case .failed(let error):
            switch error {
            case .noDisplays:
                lastStatusMessage = "ズレ測定失敗: 有効なディスプレイが見つかりません"
            case .displayQueryFailed(let detail):
                lastStatusMessage = "ズレ測定失敗: ディスプレイ取得エラー（\(detail)）"
            case .displayConfigurationMismatch:
                lastStatusMessage = "ズレ測定失敗: 画面構成が変わっています（合わせ直しが必要です）"
            case .missingHeadOnlyModel, .invalidStoredModels:
                lastStatusMessage = "ズレ測定失敗: 保存済みモデルを読み込めませんでした"
            case .insufficientSamples:
                lastStatusMessage = "ズレ測定失敗: 有効な検証サンプルが不足しています"
            case .evaluationFailed:
                lastStatusMessage = "ズレ測定失敗: 誤差の評価に失敗しました"
            case .persistenceFailed:
                lastStatusMessage = "ズレ測定失敗: 測定結果の保存に失敗しました"
            }
        }

        syncOverlayPresentation()
        notifySnapshot()
    }

    // MARK: - Calibration Loading & Overlay Synchronization

    private func refreshDisplays() {
        if let queried = try? displayProvider.currentDisplays() {
            currentDisplays = CalibrationPointGenerator.orderedDisplays(from: queried)
        }
    }

    private func loadSavedCalibration(for cameraID: CameraIdentifier) {
        guard !currentDisplays.isEmpty else {
            clearLoadedModels()
            return
        }
        do {
            let lookup = try store.load(cameraID: cameraID, displays: currentDisplays)
            switch lookup {
            case .calibrated(let record):
                applyLoadedRecord(record)
            case .uncalibrated:
                clearLoadedModels()
            }
        } catch {
            clearLoadedModels()
        }
    }

    private func applyLoadedRecord(
        _ record: CalibrationRecord,
        headOnly: GazeEstimationModel? = nil,
        headAndPupil: GazeEstimationModel? = nil
    ) {
        let resolvedHeadOnly: GazeEstimationModel?
        let resolvedHeadAndPupil: GazeEstimationModel?
        if let headOnly {
            resolvedHeadOnly = headOnly
            resolvedHeadAndPupil = headAndPupil
        } else {
            let primary = try? record.makeModel()
            resolvedHeadOnly = try? record.makeHeadOnlyModel()
            resolvedHeadAndPupil = primary?.mode == .headAndPupil ? primary : nil
        }

        activeRecord = record
        headOnlyModel = resolvedHeadOnly
        headAndPupilModel = resolvedHeadAndPupil
        applyActiveModelToEstimator()
    }

    private func clearLoadedModels() {
        activeRecord = nil
        headOnlyModel = nil
        headAndPupilModel = nil
        gazeEstimator.setModel(nil)
        latestGazeSnapshot = nil
    }

    private func applyActiveModelToEstimator() {
        latestGazeSnapshot = nil
        switch selectedModelMode {
        case .headAndPupil:
            if let headAndPupilModel {
                gazeEstimator.setModel(headAndPupilModel)
            } else if let headOnlyModel {
                gazeEstimator.setModel(headOnlyModel)
            } else {
                gazeEstimator.setModel(nil)
            }
        case .headOnly:
            if let headOnlyModel {
                gazeEstimator.setModel(headOnlyModel)
            } else if let headAndPupilModel {
                gazeEstimator.setModel(headAndPupilModel)
            } else {
                gazeEstimator.setModel(nil)
            }
        }
    }

    private enum CandidateInputStartResult {
        case disabled
        case started
        case failed(EventTapStartError)
    }

    private func startCandidateInputReturningError() -> CandidateInputStartResult {
        guard let coordinator = candidateSelectionCoordinator else {
            candidateInputStatus = .disabled
            return .disabled
        }
        if coordinator.isRunning {
            candidateInputStatus = .running
            return .started
        }
        do {
            try coordinator.start()
            candidateInputStatus = .running
            return .started
        } catch let error as EventTapStartError {
            switch error {
            case .permissionDenied(let status):
                candidateInputStatus = .permissionRequired(status)
            case .failedToCreateTap:
                candidateInputStatus = .failed
            }
            return .failed(error)
        } catch {
            candidateInputStatus = .failed
            return .failed(.failedToCreateTap)
        }
    }

    private func startCandidateInputIfPossible() -> Bool {
        switch startCandidateInputReturningError() {
        case .disabled:
            return false
        case .started:
            return true
        case .failed(let error):
            if let monitor = permissionMonitor {
                withPermissionTransitionGuard {
                    _ = monitor.reportEventTapStartFailed(error)
                }
            }
            return false
        }
    }

    private func syncOverlayPresentation() {
        guard isOverlayEnabled,
              activity == .idle,
              pipeline.pipelineState.isRunning,
              !currentDisplays.isEmpty else {
            if gazeOverlay.isPresented {
                gazeOverlay.render(state: .hidden)
                gazeOverlay.dismiss()
            }
            return
        }

        ensureOverlayPresented()
        refreshOverlayForCurrentTrackingState()
    }

    private func ensureOverlayPresented() {
        guard !gazeOverlay.isPresented, !currentDisplays.isEmpty else { return }
        gazeOverlay.present(displays: currentDisplays)
    }

    private func refreshOverlayForCurrentTrackingState() {
        guard gazeOverlay.isPresented else { return }
        guard activeRecord != nil, let activeModel = gazeEstimator.model else {
            gazeOverlay.render(state: .uncalibrated)
            return
        }
        if let point = gazeEstimator.lastSmoothedPoint {
            let radius = GazeOverlayLayout.guideRadius(
                for: point,
                in: currentDisplays,
                shortSideRatio: settings.effectiveSearchRadiusShortSideRatio,
                validationErrorMargin: activeRecord?.metadata.recommendedSearchErrorMargin(for: activeModel.mode)
            )
            gazeOverlay.render(
                state: .tracking(point: point, guideRadius: radius, mode: activeModel.mode)
            )
        } else {
            gazeOverlay.render(state: .noFace(mode: activeModel.mode))
        }
    }

    private func notifySnapshot() {
        onSnapshotChange?(snapshot)
    }
}
