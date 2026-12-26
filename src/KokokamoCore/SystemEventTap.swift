import ApplicationServices
import CoreGraphics
import Foundation

/// イベント監視に必要な macOS 権限のスナップショット。
public struct EventTapPermissionStatus: Equatable, Sendable {
    public let isAccessibilityTrusted: Bool
    public let isListenEventAccessGranted: Bool

    public init(
        isAccessibilityTrusted: Bool,
        isListenEventAccessGranted: Bool
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isListenEventAccessGranted = isListenEventAccessGranted
    }
}

/// イベント監視権限を確認するインターフェース（プロンプトは表示しない）。
public protocol EventTapPermissionChecking: Sendable {
    func currentStatus() -> EventTapPermissionStatus
}

/// macOS のアクセシビリティ権限および入力監視権限を問い合わせる実装。
public struct SystemEventTapPermissionChecker: EventTapPermissionChecking {
    public init() {}

    public func currentStatus() -> EventTapPermissionStatus {
        EventTapPermissionStatus(
            isAccessibilityTrusted: AXIsProcessTrusted(),
            isListenEventAccessGranted: CGPreflightListenEventAccess()
        )
    }
}

/// `CGEventTap` の開始失敗理由。
public enum EventTapStartError: Error, Equatable, Sendable {
    case permissionDenied(EventTapPermissionStatus)
    case failedToCreateTap
}

/// `CGEventTap` のライフサイクルを抽象化するインターフェース。テストでは差し替える。
public protocol EventTapManaging: AnyObject {
    var isRunning: Bool { get }
    func start(handler: @escaping @Sendable (InputEvent) -> EventDisposition) throws
    func stop()
}

/// `CGEvent` を `InputEvent` へ変換し、`EventDisposition` に応じてイベントを通過／消費する変換器。
public enum CGEventInputTranslator {
    /// 監視対象とする `CGEventMask`（キーボード・修飾キー・マウスクリック／スクロール）。
    public static let eventMask: CGEventMask = [
        CGEventType.keyDown,
        CGEventType.keyUp,
        CGEventType.flagsChanged,
        CGEventType.leftMouseDown,
        CGEventType.rightMouseDown,
        CGEventType.otherMouseDown,
        CGEventType.scrollWheel,
    ].reduce(0) { mask, type in
        mask | (1 << type.rawValue)
    }

    /// `CGEvent` を物理キーコード基準の `InputEvent` へ変換する。
    ///
    /// IME の変換状態（日本語入力オン等）や Unicode 文字列には依存せず、
    /// `CGEventField.keyboardEventKeycode` のみでキーを識別する。
    public static func translate(
        type: CGEventType,
        event: CGEvent,
        timestampOverride: TimeInterval? = nil
    ) -> InputEvent? {
        let timestamp = resolveTimestamp(event: event, override: timestampOverride)

        switch type {
        case .keyDown:
            guard let keyCode = extractKeyCode(from: event) else { return nil }
            let modifiers = ModifierFlags(cgEventFlags: event.flags)
            let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            return .keyDown(
                keyCode: keyCode,
                modifiers: modifiers,
                isAutoRepeat: isAutoRepeat,
                timestamp: timestamp
            )

        case .keyUp:
            guard let keyCode = extractKeyCode(from: event) else { return nil }
            let modifiers = ModifierFlags(cgEventFlags: event.flags)
            return .keyUp(
                keyCode: keyCode,
                modifiers: modifiers,
                timestamp: timestamp
            )

        case .flagsChanged:
            guard let keyCode = extractKeyCode(from: event) else { return nil }
            let modifiers = ModifierFlags(cgEventFlags: event.flags)
            let deviceFlags = ModifierKey.extractDeviceFlags(from: event.flags)
            return .flagsChanged(
                keyCode: keyCode,
                modifiers: modifiers,
                deviceFlags: deviceFlags,
                timestamp: timestamp
            )

        case .leftMouseDown:
            return .mouseInteraction(kind: .leftDown, timestamp: timestamp)

        case .rightMouseDown:
            return .mouseInteraction(kind: .rightDown, timestamp: timestamp)

        case .otherMouseDown:
            return .mouseInteraction(kind: .otherDown, timestamp: timestamp)

        case .scrollWheel:
            return .mouseInteraction(kind: .scrollWheel, timestamp: timestamp)

        case .tapDisabledByTimeout:
            return .tapDisabledByTimeout

        case .tapDisabledByUserInput:
            return .tapDisabledByUserInput

        default:
            return nil
        }
    }

    /// `CGEvent` をハンドラへ渡し、`.consume` なら `nil`（イベント消費）、`.passThrough` ならそのまま返す。
    public static func handleCGEvent(
        type: CGEventType,
        event: CGEvent,
        timestampOverride: TimeInterval? = nil,
        handler: (InputEvent) -> EventDisposition
    ) -> Unmanaged<CGEvent>? {
        guard let inputEvent = translate(
            type: type,
            event: event,
            timestampOverride: timestampOverride
        ) else {
            return Unmanaged.passUnretained(event)
        }
        switch handler(inputEvent) {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .consume:
            return nil
        }
    }

    private static func extractKeyCode(from event: CGEvent) -> PhysicalKeyCode? {
        let raw = event.getIntegerValueField(.keyboardEventKeycode)
        guard raw >= 0, raw <= Int64(UInt16.max) else { return nil }
        return PhysicalKeyCode(rawValue: UInt16(raw))
    }

    private static func resolveTimestamp(
        event: CGEvent,
        override: TimeInterval?
    ) -> TimeInterval {
        if let override {
            return override
        }
        let raw = event.timestamp
        if raw != 0 {
            return TimeInterval(raw) / 1_000_000_000.0
        }
        return TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }
}

/// CoreGraphics の `CGEventTap` 操作を差し替え可能にする内部ドライバ。
protocol CGEventTapDriving: AnyObject {
    func createTap(
        location: CGEventTapLocation,
        place: CGEventTapPlacement,
        options: CGEventTapOptions,
        eventsOfInterest: CGEventMask,
        callback: @escaping (CGEventType, CGEvent) -> Unmanaged<CGEvent>?
    ) -> AnyObject?
    func setTapEnabled(_ handle: AnyObject, enabled: Bool)
    func isTapEnabled(_ handle: AnyObject) -> Bool
    func invalidateTap(_ handle: AnyObject)
}

/// 実環境の `CGEvent.tapCreate`（`.defaultTap`）＋ RunLoop 実装。
final class CoreGraphicsEventTapDriver: CGEventTapDriving {
    private final class TapSession {
        let machPort: CFMachPort
        let runLoopSource: CFRunLoopSource
        let runLoop: CFRunLoop

        init(
            machPort: CFMachPort,
            runLoopSource: CFRunLoopSource,
            runLoop: CFRunLoop
        ) {
            self.machPort = machPort
            self.runLoopSource = runLoopSource
            self.runLoop = runLoop
        }
    }

    private final class CallbackBox {
        let callback: (CGEventType, CGEvent) -> Unmanaged<CGEvent>?

        init(_ callback: @escaping (CGEventType, CGEvent) -> Unmanaged<CGEvent>?) {
            self.callback = callback
        }
    }

    private let targetRunLoop: () -> CFRunLoop

    init(targetRunLoop: @escaping () -> CFRunLoop = { CFRunLoopGetMain() }) {
        self.targetRunLoop = targetRunLoop
    }

    func createTap(
        location: CGEventTapLocation,
        place: CGEventTapPlacement,
        options: CGEventTapOptions,
        eventsOfInterest: CGEventMask,
        callback: @escaping (CGEventType, CGEvent) -> Unmanaged<CGEvent>?
    ) -> AnyObject? {
        let box = CallbackBox(callback)
        let userInfo = Unmanaged.passRetained(box).toOpaque()

        let cCallback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let callbackBox = Unmanaged<CallbackBox>.fromOpaque(userInfo).takeUnretainedValue()
            return callbackBox.callback(type, event)
        }

        guard let machPort = CGEvent.tapCreate(
            tap: location,
            place: place,
            options: options,
            eventsOfInterest: eventsOfInterest,
            callback: cCallback,
            userInfo: userInfo
        ) else {
            Unmanaged<CallbackBox>.fromOpaque(userInfo).release()
            return nil
        }

        guard let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, machPort, 0) else {
            CFMachPortInvalidate(machPort)
            Unmanaged<CallbackBox>.fromOpaque(userInfo).release()
            return nil
        }

        // 呼び出し側でハンドル登録を終えるまで無効状態にしておき、起動直後の競合を防ぐ。
        CGEvent.tapEnable(tap: machPort, enable: false)

        let runLoop = targetRunLoop()
        CFRunLoopAddSource(runLoop, runLoopSource, .commonModes)

        let session = RetainedTapSession(
            tapSession: TapSession(
                machPort: machPort,
                runLoopSource: runLoopSource,
                runLoop: runLoop
            ),
            callbackBoxPointer: userInfo
        )
        return session
    }

    func setTapEnabled(_ handle: AnyObject, enabled: Bool) {
        guard let session = handle as? RetainedTapSession else { return }
        CGEvent.tapEnable(tap: session.tapSession.machPort, enable: enabled)
    }

    func isTapEnabled(_ handle: AnyObject) -> Bool {
        guard let session = handle as? RetainedTapSession else { return false }
        return CGEvent.tapIsEnabled(tap: session.tapSession.machPort)
    }

    func invalidateTap(_ handle: AnyObject) {
        guard let session = handle as? RetainedTapSession else { return }
        session.invalidate()
    }

    /// `CFMachPort` の無効化と `userInfo` の解放を安全に同期するラッパー。
    private final class RetainedTapSession {
        let tapSession: TapSession
        private let lock = NSLock()
        private var callbackBoxPointer: UnsafeMutableRawPointer?

        init(tapSession: TapSession, callbackBoxPointer: UnsafeMutableRawPointer) {
            self.tapSession = tapSession
            self.callbackBoxPointer = callbackBoxPointer
        }

        deinit {
            invalidate()
        }

        func invalidate() {
            lock.lock()
            let pointer = callbackBoxPointer
            callbackBoxPointer = nil
            lock.unlock()

            guard let pointer else { return }

            CGEvent.tapEnable(tap: tapSession.machPort, enable: false)
            CFRunLoopRemoveSource(tapSession.runLoop, tapSession.runLoopSource, .commonModes)
            CFMachPortInvalidate(tapSession.machPort)
            CFRunLoopWakeUp(tapSession.runLoop)

            // 対象 RunLoop 上で実行中のコールバックが完了してから CallbackBox を解放する。
            let releaseBlock: @convention(block) () -> Void = {
                Unmanaged<CallbackBox>.fromOpaque(pointer).release()
            }
            if CFRunLoopGetCurrent() === tapSession.runLoop {
                releaseBlock()
            } else {
                CFRunLoopPerformBlock(tapSession.runLoop, CFRunLoopMode.commonModes.rawValue, releaseBlock)
                CFRunLoopWakeUp(tapSession.runLoop)
            }
        }
    }
}

/// `CGEventTap`（`.defaultTap`）を作成・監視し、タイムアウト時の自動再有効化および
/// 権限取消時の通知を仲介するマネージャ。
public final class CGEventTapManager: EventTapManaging {
    public let tapLocation: CGEventTapLocation

    private let driver: any CGEventTapDriving
    private let permissionChecker: any EventTapPermissionChecking
    private let lock = NSLock()
    private var activeHandle: AnyObject?
    private var activeHandler: (@Sendable (InputEvent) -> EventDisposition)?

    public var isRunning: Bool {
        lock.lock()
        let handle = activeHandle
        lock.unlock()
        guard let handle else { return false }
        return driver.isTapEnabled(handle)
    }

    public convenience init(
        tapLocation: CGEventTapLocation = .cgSessionEventTap,
        permissionChecker: any EventTapPermissionChecking = SystemEventTapPermissionChecker()
    ) {
        self.init(
            tapLocation: tapLocation,
            driver: CoreGraphicsEventTapDriver(),
            permissionChecker: permissionChecker
        )
    }

    init(
        tapLocation: CGEventTapLocation = .cgSessionEventTap,
        driver: any CGEventTapDriving,
        permissionChecker: any EventTapPermissionChecking = SystemEventTapPermissionChecker()
    ) {
        self.tapLocation = tapLocation
        self.driver = driver
        self.permissionChecker = permissionChecker
    }

    deinit {
        stop()
    }

    public func start(
        handler: @escaping @Sendable (InputEvent) -> EventDisposition
    ) throws {
        stop()

        let handle = driver.createTap(
            location: tapLocation,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventInputTranslator.eventMask,
            callback: { [weak self] type, event in
                guard let self else {
                    return Unmanaged.passUnretained(event)
                }
                return self.handleRawTapEvent(type: type, event: event)
            }
        )

        guard let handle else {
            let status = permissionChecker.currentStatus()
            if !status.isAccessibilityTrusted || !status.isListenEventAccessGranted {
                throw EventTapStartError.permissionDenied(status)
            }
            throw EventTapStartError.failedToCreateTap
        }

        lock.lock()
        activeHandle = handle
        activeHandler = handler
        lock.unlock()

        driver.setTapEnabled(handle, enabled: true)
    }

    public func stop() {
        lock.lock()
        let handle = activeHandle
        activeHandle = nil
        activeHandler = nil
        lock.unlock()

        if let handle {
            driver.invalidateTap(handle)
        }
    }

    private func handleRawTapEvent(
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        lock.lock()
        let handle = activeHandle
        let handler = activeHandler
        lock.unlock()

        guard let handler else {
            return Unmanaged.passUnretained(event)
        }

        if type == .tapDisabledByTimeout {
            if let handle {
                driver.setTapEnabled(handle, enabled: true)
                if driver.isTapEnabled(handle) {
                    _ = handler(.tapDisabledByTimeout)
                } else {
                    _ = handler(.tapDisabledByUserInput)
                }
            } else {
                _ = handler(.tapDisabledByTimeout)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .tapDisabledByUserInput {
            _ = handler(.tapDisabledByUserInput)
            return Unmanaged.passUnretained(event)
        }

        return CGEventInputTranslator.handleCGEvent(
            type: type,
            event: event,
            handler: handler
        )
    }
}
