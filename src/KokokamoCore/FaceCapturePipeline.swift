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
    private var isObservingSystemEvents = false
    private var sessionRunToken: UInt64 = 0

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
            refreshDevicesAndSelection(notifyIfChanged: false)
            _ = lifecycle.updateAuthorization(authorizationChecker.currentStatus())
            _ = lifecycle.start()
        }
    }

    /// カメラ権限が未決定なら許可を求め、その後パイプラインを開始する。
    public func startWithPermissionRequest() async {
        if authorizationChecker.currentStatus() == .notDetermined {
            _ = await authorizationChecker.requestAccess()
        }
        start()
    }

    /// パイプラインを完全停止し、監視とカメラセッションを終了する。
    public func stop() {
        stopObservingSystemEvents()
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
            refreshDevicesAndSelection(notifyIfChanged: false)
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

        let event = CameraSelector.diff(
            previous: previousDevices,
            current: currentDevices,
            selected: selection.selected
        )
        onCameraDevicesChange?(event)

        mutateLifecycle {
            _ = lifecycle.updateCamera(selection.selected)
        }
    }

    /// カメラ権限の最新状態を再評価する（システム設定変更後など）。
    public func refreshAuthorizationStatus() {
        mutateLifecycle {
            _ = lifecycle.updateAuthorization(authorizationChecker.currentStatus())
        }
    }

    private func startObservingSystemEventsIfNeeded() {
        guard !isObservingSystemEvents else { return }
        isObservingSystemEvents = true

        cameraDiscovery.startObservingChanges { [weak self] devices in
            Task { @MainActor [weak self] in
                self?.handleCameraDevicesUpdated(devices)
            }
        }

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

    private func stopObservingSystemEvents() {
        guard isObservingSystemEvents else { return }
        isObservingSystemEvents = false
        cameraDiscovery.stopObservingChanges()
        powerAndLockObserver.stopObserving()
    }

    private func refreshDevicesAndSelection(notifyIfChanged: Bool) {
        let previousDevices = availableCameras
        let previousSelected = selectedCamera
        let currentDevices = cameraDiscovery.availableCameras()
        let selection = CameraSelector.select(from: currentDevices, preferredID: preferredCameraID)
        availableCameras = currentDevices
        selectedCamera = selection.selected
        _ = lifecycle.updateCamera(selection.selected)

        if notifyIfChanged && (previousDevices != currentDevices || previousSelected != selection.selected) {
            let event = CameraSelector.diff(
                previous: previousDevices,
                current: currentDevices,
                selected: selection.selected
            )
            onCameraDevicesChange?(event)
        }
    }

    private func handleCameraDevicesUpdated(_ devices: [CameraDeviceInfo]) {
        let previousDevices = availableCameras
        let selection = CameraSelector.select(from: devices, preferredID: preferredCameraID)
        availableCameras = devices
        selectedCamera = selection.selected

        let event = CameraSelector.diff(
            previous: previousDevices,
            current: devices,
            selected: selection.selected
        )
        onCameraDevicesChange?(event)

        mutateLifecycle {
            _ = lifecycle.updateCamera(selection.selected)
        }
    }

    private func handleSystemSuspend(_ reason: SystemSuspensionReason) {
        mutateLifecycle {
            _ = lifecycle.systemDidSuspend(reason)
        }
    }

    private func handleSystemResume(_ reason: SystemSuspensionReason) {
        mutateLifecycle {
            refreshDevicesAndSelection(notifyIfChanged: true)
            _ = lifecycle.updateAuthorization(authorizationChecker.currentStatus())
            _ = lifecycle.systemDidResume(reason)
        }
    }

    private func mutateLifecycle(_ body: () -> Void) {
        let previous = pipelineState
        body()
        apply(CaptureLifecycleTransition(previousState: previous, state: lifecycle.state))
    }

    private func apply(_ transition: CaptureLifecycleTransition) {
        let nextState = transition.state
        let stateDidChange = pipelineState != nextState
        pipelineState = nextState

        if transition.shouldStopSession {
            sessionRunToken &+= 1
            sessionController.stopCapture()
            resetTrackingState()
        } else if let camera = transition.cameraToStart {
            sessionRunToken &+= 1
            let token = sessionRunToken
            resetTrackingState()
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

        if stateDidChange {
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

    private func resetTrackingState() {
        let update = trackingStateMachine.reset()
        trackingState = update.state
        if update.shouldNotify {
            onTrackingStateChange?(update.state)
        }
    }
}
