import Foundation
import XCTest
@testable import KokokamoCore

private final class MockCameraDiscovery: CameraDiscovering {
    var cameras: [CameraDeviceInfo]
    private var changeHandler: (@Sendable ([CameraDeviceInfo]) -> Void)?

    init(cameras: [CameraDeviceInfo]) {
        self.cameras = cameras
    }

    func availableCameras() -> [CameraDeviceInfo] {
        cameras
    }

    func startObservingChanges(_ handler: @escaping @Sendable ([CameraDeviceInfo]) -> Void) {
        changeHandler = handler
    }

    func stopObservingChanges() {
        changeHandler = nil
    }

    func emitChange(_ updated: [CameraDeviceInfo]) {
        cameras = updated
        changeHandler?(updated)
    }
}

private final class MockCameraAuthorizationChecker: CameraAuthorizationChecking, @unchecked Sendable {
    var status: CameraAuthorizationStatus
    var grantOnRequest: Bool
    var onRequestAccess: (@Sendable () async -> Void)?

    init(status: CameraAuthorizationStatus, grantOnRequest: Bool = true) {
        self.status = status
        self.grantOnRequest = grantOnRequest
    }

    func currentStatus() -> CameraAuthorizationStatus {
        status
    }

    func requestAccess() async -> Bool {
        await onRequestAccess?()
        if grantOnRequest {
            status = .authorized
            return true
        } else {
            status = .denied
            return false
        }
    }
}

private final class MockCameraSessionController: CameraSessionControlling {
    struct StartRecord: Equatable {
        let deviceID: CameraIdentifier
        let configuration: CaptureConfiguration
    }

    private(set) var startRecords: [StartRecord] = []
    private(set) var stopCount: Int = 0
    private(set) var isRunning: Bool = false

    private var frameHandler: (@Sendable ([FaceFeatureSample], TimeInterval) -> Void)?
    private var errorHandler: (@Sendable (String) -> Void)?

    func startCapture(
        deviceID: CameraIdentifier,
        configuration: CaptureConfiguration,
        onFrame: @escaping @Sendable ([FaceFeatureSample], TimeInterval) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) {
        isRunning = true
        startRecords.append(StartRecord(deviceID: deviceID, configuration: configuration))
        frameHandler = onFrame
        errorHandler = onError
    }

    func stopCapture() {
        isRunning = false
        stopCount += 1
        frameHandler = nil
        errorHandler = nil
    }

    func emitFrame(_ samples: [FaceFeatureSample], at timestamp: TimeInterval) {
        frameHandler?(samples, timestamp)
    }

    func emitError(_ message: String) {
        errorHandler?(message)
    }
}

private final class MockPowerAndLockObserver: SystemPowerAndLockObserving {
    private var onSuspend: (@Sendable (SystemSuspensionReason) -> Void)?
    private var onResume: (@Sendable (SystemSuspensionReason) -> Void)?

    func startObserving(
        onSuspend: @escaping @Sendable (SystemSuspensionReason) -> Void,
        onResume: @escaping @Sendable (SystemSuspensionReason) -> Void
    ) {
        self.onSuspend = onSuspend
        self.onResume = onResume
    }

    func stopObserving() {
        onSuspend = nil
        onResume = nil
    }

    func suspend(_ reason: SystemSuspensionReason) {
        onSuspend?(reason)
    }

    func resume(_ reason: SystemSuspensionReason) {
        onResume?(reason)
    }
}

@MainActor
final class FaceCapturePipelineTests: XCTestCase {
    private let builtIn = CameraDeviceInfo(
        id: CameraIdentifier(uniqueID: "builtin-cam"),
        localizedName: "Built-in Camera",
        isBuiltIn: true
    )
    private let external = CameraDeviceInfo(
        id: CameraIdentifier(uniqueID: "external-cam"),
        localizedName: "USB Camera",
        isBuiltIn: false
    )

    private func makeFace(
        timestamp: TimeInterval,
        centerX: Double = 0.5,
        centerY: Double = 0.5,
        size: Double = 0.3
    ) -> FaceFeatureSample {
        FaceFeatureExtractor.makeSample(
            timestamp: timestamp,
            confidence: 0.95,
            boundingBox: NormalizedRect(
                x: centerX - size / 2.0,
                y: centerY - size / 2.0,
                width: size,
                height: size
            ),
            imageSize: CGSize(width: 640, height: 480),
            yaw: 0.1,
            pitch: -0.05,
            roll: 0.02,
            leftEyePoints: [],
            leftPupilPoints: [],
            rightEyePoints: [],
            rightPupilPoints: []
        )
    }

    private func drainMainActor() async {
        for _ in 0..<5 {
            await Task.yield()
        }
    }

    func testPipelineSelectsBuiltInStartsLowLoadSessionAndTracksPrimaryFaceWith500msTimeout() async {
        let discovery = MockCameraDiscovery(cameras: [external, builtIn])
        let auth = MockCameraAuthorizationChecker(status: .authorized)
        let session = MockCameraSessionController()
        let power = MockPowerAndLockObserver()

        let config = CaptureConfiguration(
            resolutionPreset: .vga640x480,
            targetFPS: 15.0,
            noFaceTimeout: 0.5
        )
        let pipeline = FaceCapturePipeline(
            configuration: config,
            cameraDiscovery: discovery,
            authorizationChecker: auth,
            sessionController: session,
            powerAndLockObserver: power
        )

        var trackingHistory: [FaceTrackingState] = []
        pipeline.onTrackingStateChange = { trackingHistory.append($0) }

        pipeline.start()

        XCTAssertEqual(pipeline.pipelineState, .running(builtIn))
        XCTAssertEqual(session.startRecords.count, 1)
        XCTAssertEqual(session.startRecords[0].deviceID, builtIn.id)
        XCTAssertEqual(session.startRecords[0].configuration.resolutionPreset, .vga640x480)
        XCTAssertEqual(session.startRecords[0].configuration.targetFPS, 15.0)

        let bystander = makeFace(timestamp: 1.0, centerX: 0.15, centerY: 0.5, size: 0.12)
        let mainUser = makeFace(timestamp: 1.0, centerX: 0.5, centerY: 0.5, size: 0.32)
        session.emitFrame([bystander, mainUser], at: 1.0)
        await drainMainActor()

        XCTAssertEqual(pipeline.trackingState, .tracking(mainUser))

        // Under 500ms absence retains previous tracking state
        session.emitFrame([], at: 1.2)
        session.emitFrame([], at: 1.45) // 450ms since last detection
        await drainMainActor()
        XCTAssertEqual(pipeline.trackingState, .tracking(mainUser))

        // >= 500ms absence transitions to .noFace
        session.emitFrame([], at: 1.5)
        await drainMainActor()
        XCTAssertEqual(pipeline.trackingState, .noFace)
        XCTAssertEqual(trackingHistory, [.tracking(mainUser), .noFace])
    }

    func testPipelineHandlesCameraDisconnectFallbackNoCameraAndReconnect() async {
        let discovery = MockCameraDiscovery(cameras: [builtIn, external])
        let auth = MockCameraAuthorizationChecker(status: .authorized)
        let session = MockCameraSessionController()
        let power = MockPowerAndLockObserver()

        let pipeline = FaceCapturePipeline(
            cameraDiscovery: discovery,
            authorizationChecker: auth,
            sessionController: session,
            powerAndLockObserver: power
        )

        var deviceEvents: [CameraDeviceChangeEvent] = []
        pipeline.onCameraDevicesChange = { deviceEvents.append($0) }

        pipeline.start()
        XCTAssertEqual(pipeline.pipelineState, .running(builtIn))

        // Built-in disappears (e.g., clamshell closed) -> switches to external fallback
        discovery.emitChange([external])
        await drainMainActor()

        XCTAssertEqual(pipeline.pipelineState, .running(external))
        XCTAssertEqual(session.startRecords.map(\.deviceID), [builtIn.id, external.id])
        XCTAssertEqual(deviceEvents.last?.removed, [builtIn])
        XCTAssertEqual(deviceEvents.last?.selected, external)

        // All cameras unplugged -> stops session and enters .noCamera
        discovery.emitChange([])
        await drainMainActor()

        XCTAssertEqual(pipeline.pipelineState, .noCamera)
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.stopCount, 1)

        // External camera plugged back in -> automatically restarts
        discovery.emitChange([external])
        await drainMainActor()

        XCTAssertEqual(pipeline.pipelineState, .running(external))
        XCTAssertTrue(session.isRunning)
    }

    func testPipelineSuspendsOnSleepAndLockAndPreservesManualPauseOnWake() async {
        let discovery = MockCameraDiscovery(cameras: [builtIn])
        let auth = MockCameraAuthorizationChecker(status: .authorized)
        let session = MockCameraSessionController()
        let power = MockPowerAndLockObserver()

        let pipeline = FaceCapturePipeline(
            cameraDiscovery: discovery,
            authorizationChecker: auth,
            sessionController: session,
            powerAndLockObserver: power
        )

        pipeline.start()
        XCTAssertEqual(pipeline.pipelineState, .running(builtIn))
        XCTAssertTrue(session.isRunning)

        // Auto-stop on screen lock and auto-resume on unlock when NOT paused by user
        power.suspend(.screenLocked)
        await drainMainActor()
        XCTAssertEqual(pipeline.pipelineState, .suspended([.screenLocked]))
        XCTAssertFalse(session.isRunning)

        power.resume(.screenLocked)
        await drainMainActor()
        XCTAssertEqual(pipeline.pipelineState, .running(builtIn))
        XCTAssertTrue(session.isRunning)

        // User manually pauses -> sleep & lock -> wake & unlock -> MUST stay paused
        pipeline.pause()
        XCTAssertEqual(pipeline.pipelineState, .pausedByUser)
        XCTAssertFalse(session.isRunning)
        let startsBeforeSleep = session.startRecords.count

        power.suspend(.systemSleep)
        power.suspend(.screenSleep)
        power.suspend(.screenLocked)
        await drainMainActor()

        power.resume(.systemSleep)
        power.resume(.screenSleep)
        power.resume(.screenLocked)
        await drainMainActor()

        XCTAssertEqual(pipeline.pipelineState, .pausedByUser)
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.startRecords.count, startsBeforeSleep)

        // Explicit user resume restarts capture
        pipeline.resume()
        XCTAssertEqual(pipeline.pipelineState, .running(builtIn))
        XCTAssertTrue(session.isRunning)
        XCTAssertEqual(session.startRecords.count, startsBeforeSleep + 1)
    }

    func testPipelineChecksCameraPermissionBeforeStartingSession() async {
        let discovery = MockCameraDiscovery(cameras: [builtIn])
        let auth = MockCameraAuthorizationChecker(status: .notDetermined, grantOnRequest: false)
        let session = MockCameraSessionController()
        let power = MockPowerAndLockObserver()

        let pipeline = FaceCapturePipeline(
            cameraDiscovery: discovery,
            authorizationChecker: auth,
            sessionController: session,
            powerAndLockObserver: power
        )

        await pipeline.startWithPermissionRequest()
        XCTAssertEqual(pipeline.pipelineState, .unauthorized(.denied))
        XCTAssertTrue(session.startRecords.isEmpty)

        // User grants permission later and app refreshes authorization status
        auth.status = .authorized
        pipeline.refreshAuthorizationStatus()
        XCTAssertEqual(pipeline.pipelineState, .running(builtIn))
        XCTAssertEqual(session.startRecords.count, 1)
    }

    func testPipelineSwitchesCameraAndDropsStaleFramesAfterPauseOrSwitch() async {
        let discovery = MockCameraDiscovery(cameras: [builtIn, external])
        let auth = MockCameraAuthorizationChecker(status: .authorized)
        let session = MockCameraSessionController()
        let power = MockPowerAndLockObserver()

        let pipeline = FaceCapturePipeline(
            cameraDiscovery: discovery,
            authorizationChecker: auth,
            sessionController: session,
            powerAndLockObserver: power
        )

        pipeline.start()
        XCTAssertEqual(pipeline.pipelineState, .running(builtIn))

        let sampleA = makeFace(timestamp: 1.0)
        session.emitFrame([sampleA], at: 1.0)
        await drainMainActor()
        XCTAssertEqual(pipeline.trackingState, .tracking(sampleA))

        // Switch to external camera -> resets tracking state & restarts session with external
        pipeline.selectCamera(external.id)
        XCTAssertEqual(pipeline.pipelineState, .running(external))
        XCTAssertEqual(pipeline.trackingState, .noFace)
        XCTAssertEqual(session.startRecords.map(\.deviceID), [builtIn.id, external.id])

        // Emit frame right before pause -> stale in-flight frame must be ignored once paused
        let staleFrame = makeFace(timestamp: 2.0)
        session.emitFrame([staleFrame], at: 2.0)
        pipeline.pause()
        await drainMainActor()

        XCTAssertEqual(pipeline.pipelineState, .pausedByUser)
        XCTAssertEqual(pipeline.trackingState, .noFace)

        pipeline.stop()
        XCTAssertEqual(pipeline.pipelineState, .stopped)
    }

    /// アプリは開始に失敗すると `stop()` するため、同じ理由の再試行でも再び通知される必要がある。
    func testRestartAfterStopNotifiesSameFailureStateAgain() {
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: MockCameraDiscovery(cameras: []),
            authorizationChecker: MockCameraAuthorizationChecker(status: .authorized),
            sessionController: MockCameraSessionController(),
            powerAndLockObserver: MockPowerAndLockObserver()
        )
        var states: [CapturePipelineState] = []
        pipeline.onPipelineStateChange = { states.append($0) }

        pipeline.start()
        pipeline.stop()
        pipeline.start()

        XCTAssertEqual(states, [.noCamera, .stopped, .noCamera])
    }

    func testStopDuringPermissionRequestKeepsPipelineStopped() async {
        let auth = MockCameraAuthorizationChecker(status: .notDetermined)
        let session = MockCameraSessionController()
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: MockCameraDiscovery(cameras: [builtIn]),
            authorizationChecker: auth,
            sessionController: session,
            powerAndLockObserver: MockPowerAndLockObserver()
        )
        auth.onRequestAccess = { await MainActor.run { pipeline.stop() } }

        await pipeline.startWithPermissionRequest()

        XCTAssertEqual(pipeline.pipelineState, .stopped)
        XCTAssertTrue(session.startRecords.isEmpty)
    }

    func testUnlockWhileStoppedDoesNotLeaveStaleSuspensionOnRestart() async {
        let session = MockCameraSessionController()
        let power = MockPowerAndLockObserver()
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: MockCameraDiscovery(cameras: [builtIn]),
            authorizationChecker: MockCameraAuthorizationChecker(status: .authorized),
            sessionController: session,
            powerAndLockObserver: power
        )

        pipeline.start()
        power.suspend(.screenLocked)
        await drainMainActor()
        pipeline.stop()

        // Restarting while still locked must stay suspended
        pipeline.start()
        XCTAssertEqual(pipeline.pipelineState, .suspended([.screenLocked]))
        pipeline.stop()

        power.resume(.screenLocked)
        await drainMainActor()
        XCTAssertEqual(pipeline.pipelineState, .stopped)

        pipeline.start()
        XCTAssertEqual(pipeline.pipelineState, .running(builtIn))
        XCTAssertTrue(session.isRunning)
    }

    func testCameraNotificationQueuedBeforeStopIsIgnoredAfterRestart() async {
        let discovery = MockCameraDiscovery(cameras: [builtIn])
        let session = MockCameraSessionController()
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: discovery,
            authorizationChecker: MockCameraAuthorizationChecker(status: .authorized),
            sessionController: session,
            powerAndLockObserver: MockPowerAndLockObserver()
        )
        pipeline.start()

        // The disconnect task is still pending while the pipeline restarts
        discovery.emitChange([])
        pipeline.stop()
        discovery.cameras = [builtIn]
        pipeline.start()
        await drainMainActor()

        XCTAssertEqual(pipeline.pipelineState, .running(builtIn))
        XCTAssertTrue(session.isRunning)
    }

    func testPauseFromTrackingCallbackDuringCameraSwitchKeepsSessionStopped() async {
        let session = MockCameraSessionController()
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: MockCameraDiscovery(cameras: [builtIn, external]),
            authorizationChecker: MockCameraAuthorizationChecker(status: .authorized),
            sessionController: session,
            powerAndLockObserver: MockPowerAndLockObserver()
        )
        pipeline.start()
        session.emitFrame([makeFace(timestamp: 1.0)], at: 1.0)
        await drainMainActor()

        var states: [CapturePipelineState] = []
        pipeline.onPipelineStateChange = { states.append($0) }
        pipeline.onTrackingStateChange = { [weak pipeline] state in
            if state == .noFace {
                pipeline?.pause()
            }
        }
        pipeline.selectCamera(external.id)

        XCTAssertEqual(pipeline.pipelineState, .pausedByUser)
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(states, [.pausedByUser])
    }

    func testReselectingCameraFromChangeCallbackKeepsStateConsistent() {
        let session = MockCameraSessionController()
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: MockCameraDiscovery(cameras: [builtIn, external]),
            authorizationChecker: MockCameraAuthorizationChecker(status: .authorized),
            sessionController: session,
            powerAndLockObserver: MockPowerAndLockObserver()
        )
        pipeline.start()

        let builtInID = builtIn.id
        var didReselect = false
        pipeline.onCameraDevicesChange = { [weak pipeline] _ in
            guard !didReselect else { return }
            didReselect = true
            pipeline?.selectCamera(builtInID)
        }
        pipeline.selectCamera(external.id)

        XCTAssertEqual(pipeline.selectedCamera, builtIn)
        XCTAssertEqual(pipeline.pipelineState, .running(builtIn))
        XCTAssertEqual(session.startRecords.last?.deviceID, builtIn.id)
    }
}
