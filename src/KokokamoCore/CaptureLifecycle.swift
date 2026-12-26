import Foundation

/// システム要因によるカメラ自動停止の理由。
public enum SystemSuspensionReason: Hashable, Sendable {
    case systemSleep
    case screenSleep
    case screenLocked
}

/// カメラキャプチャパイプラインの稼働状態。
public enum CapturePipelineState: Equatable, Sendable {
    case stopped
    case unauthorized(CameraAuthorizationStatus)
    case noCamera
    case pausedByUser
    case suspended(Set<SystemSuspensionReason>)
    case running(CameraDeviceInfo)
    case failed(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var activeCamera: CameraDeviceInfo? {
        if case let .running(camera) = self { return camera }
        return nil
    }
}

/// ライフサイクル遷移の結果。
public struct CaptureLifecycleTransition: Equatable, Sendable {
    public let previousState: CapturePipelineState
    public let state: CapturePipelineState

    public var stateChanged: Bool {
        previousState != state
    }

    public var activeCameraChanged: Bool {
        previousState.activeCamera != state.activeCamera
    }

    public var shouldStopSession: Bool {
        previousState.activeCamera != nil && state.activeCamera == nil
    }

    public var cameraToStart: CameraDeviceInfo? {
        guard let next = state.activeCamera, next != previousState.activeCamera else {
            return nil
        }
        return next
    }
}

/// 一時停止・スリープ・画面ロック・カメラ有無・権限を統合管理する純粋な状態機械。
///
/// 手動一時停止（`isUserPaused == true`）はスリープ復帰や画面ロック解除では自動解除されない。
public struct CaptureLifecycleStateMachine: Sendable {
    public private(set) var isStarted: Bool = false
    public private(set) var isUserPaused: Bool = false
    public private(set) var suspensionReasons: Set<SystemSuspensionReason> = []
    public private(set) var authorizationStatus: CameraAuthorizationStatus
    public private(set) var selectedCamera: CameraDeviceInfo?
    public private(set) var failureMessage: String?

    public var state: CapturePipelineState {
        guard isStarted else { return .stopped }
        guard authorizationStatus == .authorized else {
            return .unauthorized(authorizationStatus)
        }
        if isUserPaused {
            return .pausedByUser
        }
        if !suspensionReasons.isEmpty {
            return .suspended(suspensionReasons)
        }
        guard let selectedCamera else {
            return .noCamera
        }
        if let failureMessage {
            return .failed(failureMessage)
        }
        return .running(selectedCamera)
    }

    public init(
        authorizationStatus: CameraAuthorizationStatus = .notDetermined,
        selectedCamera: CameraDeviceInfo? = nil
    ) {
        self.authorizationStatus = authorizationStatus
        self.selectedCamera = selectedCamera
    }

    @discardableResult
    public mutating func start() -> CaptureLifecycleTransition {
        transition { machine in
            machine.isStarted = true
            machine.failureMessage = nil
        }
    }

    @discardableResult
    public mutating func stop() -> CaptureLifecycleTransition {
        transition { machine in
            machine.isStarted = false
            machine.isUserPaused = false
            machine.failureMessage = nil
        }
    }

    @discardableResult
    public mutating func pause() -> CaptureLifecycleTransition {
        transition { machine in
            machine.isUserPaused = true
        }
    }

    @discardableResult
    public mutating func resume() -> CaptureLifecycleTransition {
        transition { machine in
            machine.isUserPaused = false
            machine.failureMessage = nil
        }
    }

    @discardableResult
    public mutating func systemDidSuspend(_ reason: SystemSuspensionReason) -> CaptureLifecycleTransition {
        transition { machine in
            machine.suspensionReasons.insert(reason)
        }
    }

    @discardableResult
    public mutating func systemDidResume(_ reason: SystemSuspensionReason) -> CaptureLifecycleTransition {
        transition { machine in
            machine.suspensionReasons.remove(reason)
            if machine.suspensionReasons.isEmpty {
                machine.failureMessage = nil
            }
        }
    }

    @discardableResult
    public mutating func updateCamera(_ camera: CameraDeviceInfo?) -> CaptureLifecycleTransition {
        transition { machine in
            if machine.selectedCamera != camera {
                machine.failureMessage = nil
            }
            machine.selectedCamera = camera
        }
    }

    @discardableResult
    public mutating func updateAuthorization(_ status: CameraAuthorizationStatus) -> CaptureLifecycleTransition {
        transition { machine in
            if machine.authorizationStatus != status {
                machine.failureMessage = nil
            }
            machine.authorizationStatus = status
        }
    }

    @discardableResult
    public mutating func recordFailure(_ message: String) -> CaptureLifecycleTransition {
        transition { machine in
            machine.failureMessage = message
        }
    }

    private mutating func transition(_ mutate: (inout Self) -> Void) -> CaptureLifecycleTransition {
        let previous = state
        mutate(&self)
        return CaptureLifecycleTransition(previousState: previous, state: state)
    }
}
