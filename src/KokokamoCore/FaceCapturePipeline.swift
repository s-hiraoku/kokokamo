import Foundation

/// カメラ管理・Vision 特徴量抽出・一時停止／スリープ連動を統合するパイプライン。
@MainActor
public final class FaceCapturePipeline {
    public let configuration: CaptureConfiguration

    public private(set) var availableCameras: [CameraDeviceInfo] = []
    public private(set) var selectedCamera: CameraDeviceInfo?
    public private(set) var preferredCameraID: CameraIdentifier?
    public private(set) var pipelineState: CapturePipelineState
    public private(set) var trackingState: FaceTrackingState = .noFace

    public var onPipelineStateChange: ((CapturePipelineState) -> Void)?
    public var onTrackingStateChange: ((FaceTrackingState) -> Void)?
    public var onCameraDevicesChange: ((CameraDeviceChangeEvent) -> Void)?

    private let cameraDiscovery: any CameraDiscovering
    private let authorizationChecker: any CameraAuthorizationChecking
    private let sessionController: any CameraSessionControlling
    private let powerAndLockObserver: any SystemPowerAndLockObserving

    private var lifecycle: CaptureLifecycleStateMachine
    private var trackingStateMachine: FaceTrackingStateMachine
    private var isObservingCameraChanges = false
    /// カメラ接続監視の購読ごとの世代。停止前に積まれた通知タスクを再購読後に処理しないために使う。
    private var cameraObservationGeneration: UInt64 = 0
    private var isObservingPowerAndLock = false
    private var startRequestGeneration: UInt64 = 0
    private var sessionRunToken: UInt64 = 0
    private var pipelineStateRevision: UInt64 = 0

    public init(
        configuration: CaptureConfiguration = CaptureConfiguration(),
        cameraDiscovery: any CameraDiscovering,
        authorizationChecker: any CameraAuthorizationChecking,
        sessionController: any CameraSessionControlling,
        powerAndLockObserver: any SystemPowerAndLockObserving,
        preferredCameraID: CameraIdentifier? = nil
    ) {
        self.configuration = configuration
        self.cameraDiscovery = cameraDiscovery
        self.authorizationChecker = authorizationChecker
        self.sessionController = sessionController
        self.powerAndLockObserver = powerAndLockObserver
        self.preferredCameraID = preferredCameraID

        let initialAuth = authorizationChecker.currentStatus()
        let initialCameras = cameraDiscovery.availableCameras()
        let initialSelection = CameraSelector.select(
            from: initialCameras,
            preferredID: preferredCameraID
        )

        self.availableCameras = initialCameras
        self.selectedCamera = initialSelection.selected
        self.lifecycle = CaptureLifecycleStateMachine(
            authorizationStatus: initialAuth,
            selectedCamera: initialSelection.selected
        )
        self.pipelineState = lifecycle.state
        self.trackingStateMachine = FaceTrackingStateMachine(
            noFaceTimeout: configuration.noFaceTimeout
        )
    }

    public static func makeSystemDefault(
        configuration: CaptureConfiguration = CaptureConfiguration(),
        preferredCameraID: CameraIdentifier? = nil
    ) -> FaceCapturePipeline {
        let analyzer = VisionFaceFeatureAnalyzer(
            blinkEARThreshold: configuration.blinkEARThreshold
        )
        return FaceCapturePipeline(
            configuration: configuration,
            cameraDiscovery: AVFoundationCameraDiscovery(),
            authorizationChecker: AVFoundationCameraAuthorizationChecker(),
            sessionController: AVFoundationCameraSession(analyzer: analyzer),
            powerAndLockObserver: SystemPowerAndLockObserver(),
            preferredCameraID: preferredCameraID
        )
    }

    /// パイプラインを開始し、カメラ接続変化・スリープ／画面ロックの監視を始める。
    public func start() {
        startObservingSystemEventsIfNeeded()
        mutateLifecycle {
            refreshDevicesAndSelection()
            _ = lifecycle.updateAuthorization(authorizationChecker.currentStatus())
            _ = lifecycle.start()
        }
    }

    /// カメラ権限が未決定なら許可を求め、その後パイプラインを開始する。
    /// 許可の応答を待つ間に `stop()` が呼ばれた場合は開始しない。
    public func startWithPermissionRequest() async {
        let requestGeneration = startRequestGeneration
        if authorizationChecker.currentStatus() == .notDetermined {
            _ = await authorizationChecker.requestAccess()
        }
        guard requestGeneration == startRequestGeneration else { return }
        start()
    }

    /// パイプラインを完全停止し、カメラ接続監視とカメラセッションを終了する。
    ///
    /// スリープ／画面ロックの監視は継続する。停止中の解除を取りこぼすと、
    /// 再開時に古い停止理由が残るため。
    public func stop() {
        startRequestGeneration &+= 1
        stopObservingCameraChanges()
        mutateLifecycle {
            _ = lifecycle.stop()
        }
    }

    /// ユーザー操作として一時停止する。スリープや画面ロック解除時も自動再開しない。
    public func pause() {
        mutateLifecycle {
            _ = lifecycle.pause()
        }
    }

    /// ユーザー一時停止を解除し、稼働条件を満たしていればキャプチャを再開する。
    public func resume() {
        mutateLifecycle {
            refreshDevicesAndSelection()
            _ = lifecycle.updateAuthorization(authorizationChecker.currentStatus())
            _ = lifecycle.resume()
        }
    }

    /// 使用するカメラを切り替える。`nil` を渡すとデフォルト（内蔵優先＋フォールバック）に戻る。
    public func selectCamera(_ id: CameraIdentifier?) {
        preferredCameraID = id
        let previousDevices = availableCameras
        let currentDevices = cameraDiscovery.availableCameras()
        let selection = CameraSelector.select(from: currentDevices, preferredID: preferredCameraID)
        availableCameras = currentDevices
        selectedCamera = selection.selected

        mutateLifecycle {
            _ = lifecycle.updateCamera(selection.selected)
        }
        notifyCameraDevicesChange(previous: previousDevices)
    }

    /// パイプライン停止中（権限未許可時等）を含め、接続カメラ一覧と選択予定カメラを最新化する。
    public func refreshAvailableCameras() {
        let previousDevices = availableCameras
        let previousSelected = selectedCamera
        let currentDevices = cameraDiscovery.availableCameras()
        let selection = CameraSelector.select(from: currentDevices, preferredID: preferredCameraID)
        availableCameras = currentDevices
        selectedCamera = selection.selected

        mutateLifecycle {
            _ = lifecycle.updateCamera(selection.selected)
        }
        if previousDevices != availableCameras || previousSelected != selectedCamera {
            notifyCameraDevicesChange(previous: previousDevices)
        }
    }

    /// カメラ権限の最新状態を再評価する（システム設定変更後など）。
    public func refreshAuthorizationStatus() {
        mutateLifecycle {
            _ = lifecycle.updateAuthorization(authorizationChecker.currentStatus())
        }
    }

    private func startObservingSystemEventsIfNeeded() {
        startObservingCameraChangesIfNeeded()
        startObservingPowerAndLockIfNeeded()
    }

    private func startObservingCameraChangesIfNeeded() {
        guard !isObservingCameraChanges else { return }
        isObservingCameraChanges = true
        cameraObservationGeneration &+= 1
        let generation = cameraObservationGeneration

        cameraDiscovery.startObservingChanges { [weak self] devices in
            Task { @MainActor [weak self] in
                self?.handleCameraDevicesUpdated(devices, generation: generation)
            }
        }
    }

    private func startObservingPowerAndLockIfNeeded() {
        guard !isObservingPowerAndLock else { return }
        isObservingPowerAndLock = true

        powerAndLockObserver.startObserving(
            onSuspend: { [weak self] reason in
                Task { @MainActor [weak self] in
                    self?.handleSystemSuspend(reason)
                }
            },
            onResume: { [weak self] reason in
                Task { @MainActor [weak self] in
                    self?.handleSystemResume(reason)
                }
            }
        )
    }

    private func stopObservingCameraChanges() {
        guard isObservingCameraChanges else { return }
        isObservingCameraChanges = false
        cameraObservationGeneration &+= 1
        cameraDiscovery.stopObservingChanges()
    }

    private func refreshDevicesAndSelection() {
        let currentDevices = cameraDiscovery.availableCameras()
        let selection = CameraSelector.select(from: currentDevices, preferredID: preferredCameraID)
        availableCameras = currentDevices
        selectedCamera = selection.selected
        _ = lifecycle.updateCamera(selection.selected)
    }

    /// 受信側が `selectCamera` を再入呼び出しできるため、選択とライフサイクルへの反映後に呼ぶ。
    private func notifyCameraDevicesChange(previous: [CameraDeviceInfo]) {
        let event = CameraSelector.diff(
            previous: previous,
            current: availableCameras,
            selected: selectedCamera
        )
        onCameraDevicesChange?(event)
    }

    private func handleCameraDevicesUpdated(_ devices: [CameraDeviceInfo], generation: UInt64) {
        guard generation == cameraObservationGeneration else { return }
        let previousDevices = availableCameras
        let selection = CameraSelector.select(from: devices, preferredID: preferredCameraID)
        availableCameras = devices
        selectedCamera = selection.selected

        mutateLifecycle {
            _ = lifecycle.updateCamera(selection.selected)
        }
        notifyCameraDevicesChange(previous: previousDevices)
    }

    private func handleSystemSuspend(_ reason: SystemSuspensionReason) {
        mutateLifecycle {
            _ = lifecycle.systemDidSuspend(reason)
        }
    }

    private func handleSystemResume(_ reason: SystemSuspensionReason) {
        let previousDevices = availableCameras
        let previousSelected = selectedCamera
        mutateLifecycle {
            if lifecycle.isStarted {
                refreshDevicesAndSelection()
            }
            _ = lifecycle.updateAuthorization(authorizationChecker.currentStatus())
            _ = lifecycle.systemDidResume(reason)
        }
        if previousDevices != availableCameras || previousSelected != selectedCamera {
            notifyCameraDevicesChange(previous: previousDevices)
        }
    }

    private func mutateLifecycle(_ body: () -> Void) {
        let previous = pipelineState
        body()
        apply(CaptureLifecycleTransition(previousState: previous, state: lifecycle.state))
    }

    /// 通知の受信側は `pause()` などを再入呼び出しできるため、
    /// セッション操作をすべて終えてから通知する。
    private func apply(_ transition: CaptureLifecycleTransition) {
        let nextState = transition.state
        let stateDidChange = pipelineState != nextState
        pipelineState = nextState
        if stateDidChange {
            pipelineStateRevision &+= 1
        }
        let revision = pipelineStateRevision
        var trackingReset: FaceTrackingUpdate?

        if transition.shouldStopSession {
            sessionRunToken &+= 1
            sessionController.stopCapture()
            trackingReset = resetTrackingState()
        } else if let camera = transition.cameraToStart {
            sessionRunToken &+= 1
            let token = sessionRunToken
            trackingReset = resetTrackingState()
            sessionController.startCapture(
                deviceID: camera.id,
                configuration: configuration,
                onFrame: { [weak self] samples, timestamp in
                    Task { @MainActor [weak self] in
                        self?.handleFrame(samples: samples, timestamp: timestamp, token: token)
                    }
                },
                onError: { [weak self] message in
                    Task { @MainActor [weak self] in
                        self?.handleSessionError(message, token: token)
                    }
                }
            )
        }

        if let trackingReset, trackingReset.shouldNotify {
            onTrackingStateChange?(trackingReset.state)
        }
        // 追跡通知の中で状態が遷移した場合、内側の呼び出しが通知済みなので古い状態は送らない。
        if stateDidChange, revision == pipelineStateRevision {
            onPipelineStateChange?(nextState)
        }
    }

    private func handleFrame(
        samples: [FaceFeatureSample],
        timestamp: TimeInterval,
        token: UInt64
    ) {
        guard token == sessionRunToken, pipelineState.isRunning else { return }
        let primary = PrimaryFaceSelector.selectPrimary(from: samples)
        let update = trackingStateMachine.ingest(sample: primary, at: timestamp)
        trackingState = update.state
        if update.shouldNotify {
            onTrackingStateChange?(update.state)
        }
    }

    private func handleSessionError(_ message: String, token: UInt64) {
        guard token == sessionRunToken else { return }
        mutateLifecycle {
            _ = lifecycle.recordFailure(message)
        }
    }

    /// 追跡状態を初期化する。通知は呼び出し元がセッション操作の完了後に行う。
    private func resetTrackingState() -> FaceTrackingUpdate {
        let update = trackingStateMachine.reset()
        trackingState = update.state
        return update
    }
}
