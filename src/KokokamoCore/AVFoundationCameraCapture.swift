import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// 低負荷キャプチャ用の解像度プリセット。
public enum CaptureResolutionPreset: Equatable, Codable, Sendable {
    case vga640x480
    case medium
    case low

    var avPreset: AVCaptureSession.Preset {
        switch self {
        case .vga640x480:
            return .vga640x480
        case .medium:
            return .medium
        case .low:
            return .low
        }
    }

    var fallbackPresets: [AVCaptureSession.Preset] {
        switch self {
        case .vga640x480:
            return [.vga640x480, .medium, .low]
        case .medium:
            return [.medium, .vga640x480, .low]
        case .low:
            return [.low, .vga640x480, .medium]
        }
    }
}

/// カメラキャプチャおよび特徴量抽出パイプラインの設定。
public struct CaptureConfiguration: Equatable, Codable, Sendable {
    public var resolutionPreset: CaptureResolutionPreset
    public var targetFPS: Double
    public var noFaceTimeout: TimeInterval
    public var blinkEARThreshold: Double

    public init(
        resolutionPreset: CaptureResolutionPreset = .vga640x480,
        targetFPS: Double = 15.0,
        noFaceTimeout: TimeInterval = FaceTrackingStateMachine.defaultNoFaceTimeout,
        blinkEARThreshold: Double = FaceFeatureExtractor.defaultBlinkEARThreshold
    ) {
        self.resolutionPreset = resolutionPreset
        self.targetFPS = targetFPS.isFinite && targetFPS > 0 ? targetFPS : 15.0
        self.noFaceTimeout = max(0, noFaceTimeout)
        self.blinkEARThreshold = blinkEARThreshold
    }
}

/// `AVCaptureSession` の開始・停止を抽象化するインターフェース。テストでは差し替える。
public protocol CameraSessionControlling: AnyObject {
    func startCapture(
        deviceID: CameraIdentifier,
        configuration: CaptureConfiguration,
        onFrame: @escaping @Sendable ([FaceFeatureSample], TimeInterval) -> Void,
        onError: @escaping @Sendable (String) -> Void
    )
    func stopCapture()
}

/// AVFoundation によるカメラ一覧取得・接続変化監視。
public final class AVFoundationCameraDiscovery: CameraDiscovering {
    private let notificationCenter: NotificationCenter
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []

    public init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
    }

    deinit {
        stopObservingChanges()
    }

    public func availableCameras() -> [CameraDeviceInfo] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        return session.devices.map { device in
            CameraDeviceInfo(
                id: CameraIdentifier(uniqueID: device.uniqueID),
                localizedName: device.localizedName,
                isBuiltIn: device.deviceType == .builtInWideAngleCamera,
                isConnected: device.isConnected
            )
        }
    }

    public func startObservingChanges(_ handler: @escaping @Sendable ([CameraDeviceInfo]) -> Void) {
        stopObservingChanges()

        let connected = notificationCenter.addObserver(
            forName: AVCaptureDevice.wasConnectedNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            handler(self.availableCameras())
        }

        let disconnected = notificationCenter.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            handler(self.availableCameras())
        }

        lock.lock()
        tokens = [connected, disconnected]
        lock.unlock()
    }

    public func stopObservingChanges() {
        lock.lock()
        let current = tokens
        tokens = []
        lock.unlock()

        for token in current {
            notificationCenter.removeObserver(token)
        }
    }
}

/// AVFoundation によるカメラ権限の確認と要求。
public struct AVFoundationCameraAuthorizationChecker: CameraAuthorizationChecking {
    public init() {}

    public func currentStatus() -> CameraAuthorizationStatus {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            return .notDetermined
        case .authorized:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        @unknown default:
            return .denied
        }
    }

    public func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }
}

/// `AVCaptureSession` を低解像度・低 FPS で駆動し、映像フレームをメモリ上でのみ解析して即破棄する。
public final class AVFoundationCameraSession: NSObject, CameraSessionControlling {
    private let analyzer: any FaceFeatureAnalyzing
    private let sessionQueue = DispatchQueue(label: "kokokamo.camera.session", qos: .userInitiated)
    private let videoOutputQueue = DispatchQueue(label: "kokokamo.camera.video-output", qos: .userInitiated)
    private let stateLock = NSLock()

    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()

    private var generation: UInt64 = 0
    private var isActive = false
    private var frameRateLimiter = FrameRateLimiter()
    private var frameHandler: (@Sendable ([FaceFeatureSample], TimeInterval) -> Void)?
    private var errorHandler: (@Sendable (String) -> Void)?
    /// `sessionQueue` 上でのみ読み書きする（`deinit` を除く）。
    private var runtimeErrorObserver: NSObjectProtocol?

    public init(analyzer: any FaceFeatureAnalyzing = VisionFaceFeatureAnalyzer()) {
        self.analyzer = analyzer
        super.init()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
    }

    deinit {
        videoOutput.setSampleBufferDelegate(nil, queue: nil)
        if let runtimeErrorObserver {
            NotificationCenter.default.removeObserver(runtimeErrorObserver)
        }
        let session = self.session
        sessionQueue.async {
            if session.isRunning {
                session.stopRunning()
            }
            session.beginConfiguration()
            for input in session.inputs {
                session.removeInput(input)
            }
            session.commitConfiguration()
        }
    }

    public func startCapture(
        deviceID: CameraIdentifier,
        configuration: CaptureConfiguration,
        onFrame: @escaping @Sendable ([FaceFeatureSample], TimeInterval) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) {
        stateLock.lock()
        generation &+= 1
        let targetGeneration = generation
        // 旧カメラの callback が新しい handler を取得しないよう、排出が終わるまで公開しない。
        isActive = false
        frameHandler = nil
        errorHandler = nil
        stateLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.removeRuntimeErrorObserver()
            if self.session.isRunning {
                self.session.stopRunning()
            }
            // 配送済みの旧フレームの callback が終わるまで待つ。
            self.videoOutputQueue.sync {}

            self.stateLock.lock()
            guard self.generation == targetGeneration else {
                self.stateLock.unlock()
                return
            }
            self.isActive = true
            self.frameRateLimiter = FrameRateLimiter(targetFPS: configuration.targetFPS)
            self.frameHandler = onFrame
            self.errorHandler = onError
            self.stateLock.unlock()

            self.configureAndStart(
                deviceID: deviceID,
                configuration: configuration,
                expectedGeneration: targetGeneration
            )
        }
    }

    public func stopCapture() {
        stateLock.lock()
        generation &+= 1
        isActive = false
        frameHandler = nil
        errorHandler = nil
        frameRateLimiter.reset()
        stateLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.removeRuntimeErrorObserver()
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.session.beginConfiguration()
            for input in self.session.inputs {
                self.session.removeInput(input)
            }
            self.session.commitConfiguration()
        }
    }

    private func isCurrentGeneration(_ expected: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isActive && generation == expected
    }

    private func configureAndStart(
        deviceID: CameraIdentifier,
        configuration: CaptureConfiguration,
        expectedGeneration: UInt64
    ) {
        guard isCurrentGeneration(expectedGeneration) else { return }

        guard let device = AVCaptureDevice(uniqueID: deviceID.uniqueID) else {
            reportError("指定されたカメラ（\(deviceID.uniqueID)）が見つかりません。", expectedGeneration: expectedGeneration)
            return
        }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            reportError("カメラ入力の作成に失敗しました: \(error.localizedDescription)", expectedGeneration: expectedGeneration)
            return
        }

        session.beginConfiguration()
        for existingInput in session.inputs {
            session.removeInput(existingInput)
        }

        // 先に input を追加してから preset を評価することで、デバイス固有の対応解像度へ安全にフォールバックできる。
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            reportError("カメラ入力をセッションに追加できません。", expectedGeneration: expectedGeneration)
            return
        }
        session.addInput(input)

        if !session.outputs.contains(videoOutput) {
            Self.configurePixelFormat(for: videoOutput)
            guard session.canAddOutput(videoOutput) else {
                session.commitConfiguration()
                reportError("ビデオ出力をセッションに追加できません。", expectedGeneration: expectedGeneration)
                return
            }
            session.addOutput(videoOutput)
        }

        Self.applyResolutionPreset(configuration.resolutionPreset, to: session)
        session.commitConfiguration()

        Self.configureFrameRate(for: device, targetFPS: configuration.targetFPS)

        guard isCurrentGeneration(expectedGeneration) else { return }
        observeRuntimeErrors(expectedGeneration: expectedGeneration)
        // `startRunning()` は失敗しても例外を投げないため、通知と起動後の状態の両方で検知する。
        session.startRunning()
        if !session.isRunning {
            reportError("カメラセッションを開始できませんでした。", expectedGeneration: expectedGeneration)
        }
    }

    private func observeRuntimeErrors(expectedGeneration: UInt64) {
        runtimeErrorObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
            let detail = error?.localizedDescription ?? "不明なエラー"
            self?.reportError(
                "カメラセッションでエラーが発生しました: \(detail)",
                expectedGeneration: expectedGeneration
            )
        }
    }

    private func removeRuntimeErrorObserver() {
        guard let observer = runtimeErrorObserver else { return }
        NotificationCenter.default.removeObserver(observer)
        runtimeErrorObserver = nil
    }

    private func reportError(_ message: String, expectedGeneration: UInt64) {
        stateLock.lock()
        let handler = (isActive && generation == expectedGeneration) ? errorHandler : nil
        stateLock.unlock()
        handler?(message)
    }

    static func applyResolutionPreset(
        _ preset: CaptureResolutionPreset,
        to session: AVCaptureSession
    ) {
        for candidate in preset.fallbackPresets where session.canSetSessionPreset(candidate) {
            session.sessionPreset = candidate
            return
        }
    }

    static func configurePixelFormat(for output: AVCaptureVideoDataOutput) {
        let preferred: [OSType] = [
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_32BGRA,
        ]
        let available = output.availableVideoPixelFormatTypes
        if let format = preferred.first(where: { available.contains($0) }) {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
        }
    }

    static func configureFrameRate(for device: AVCaptureDevice, targetFPS: Double) {
        guard targetFPS.isFinite, targetFPS > 0 else { return }
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        guard let range = ranges.first(where: { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate })
            ?? ranges.min(by: { $0.minFrameRate < $1.minFrameRate }) else {
            return
        }

        let desiredDuration = CMTime(seconds: 1.0 / targetFPS, preferredTimescale: 600)
        let clampedDuration = CMTimeMinimum(
            CMTimeMaximum(desiredDuration, range.minFrameDuration),
            range.maxFrameDuration
        )

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.activeVideoMinFrameDuration = clampedDuration
            device.activeVideoMaxFrameDuration = clampedDuration
        } catch {
            // ハードウェア側のフレームレート設定が失敗しても FrameRateLimiter で制御する。
        }
    }
}

extension AVFoundationCameraSession: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        var pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        // 撮影時刻を `ProcessInfo.systemUptime` と同じホスト時計の時間軸へそろえる。
        if let clock = session.synchronizationClock {
            pts = CMSyncConvertTime(pts, from: clock, to: CMClockGetHostTimeClock())
        }
        let rawSeconds = CMTimeGetSeconds(pts)
        let timestamp = (pts.isValid && rawSeconds.isFinite)
            ? rawSeconds
            : ProcessInfo.processInfo.systemUptime

        stateLock.lock()
        let active = isActive
        let shouldProcess = active && frameRateLimiter.shouldProcess(timestamp: timestamp)
        let currentFrameHandler = shouldProcess ? frameHandler : nil
        let activeGeneration = generation
        stateLock.unlock()

        guard shouldProcess, let currentFrameHandler else { return }

        // 映像フレームはメモリ上でのみ処理し、autoreleasepool を抜けると即破棄される。
        autoreleasepool {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            do {
                let samples = try analyzer.analyze(pixelBuffer: pixelBuffer, timestamp: timestamp)
                guard isCurrentGeneration(activeGeneration) else { return }
                currentFrameHandler(samples, timestamp)
            } catch {
                // 単発フレームの Vision 解析エラーではセッションを落とさず未検出フレームとして扱う。
                guard isCurrentGeneration(activeGeneration) else { return }
                currentFrameHandler([], timestamp)
            }
        }
    }
}
