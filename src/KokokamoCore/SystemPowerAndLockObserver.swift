import AppKit
import Foundation

/// システムのスリープ・画面スリープ・画面ロック通知を購読するインターフェース。テストでは差し替える。
public protocol SystemPowerAndLockObserving: AnyObject {
    func startObserving(
        onSuspend: @escaping @Sendable (SystemSuspensionReason) -> Void,
        onResume: @escaping @Sendable (SystemSuspensionReason) -> Void
    )
    func stopObserving()
}

/// `NSWorkspace` および `DistributedNotificationCenter` からスリープ／画面ロック通知を監視する。
public final class SystemPowerAndLockObserver: SystemPowerAndLockObserving {
    public static let screenLockedNotification = Notification.Name("com.apple.screenIsLocked")
    public static let screenUnlockedNotification = Notification.Name("com.apple.screenIsUnlocked")

    private let workspaceCenter: NotificationCenter
    private let distributedCenter: NotificationCenter
    private let lock = NSLock()
    private var workspaceTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []

    public init(
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        distributedCenter: NotificationCenter = DistributedNotificationCenter.default()
    ) {
        self.workspaceCenter = workspaceCenter
        self.distributedCenter = distributedCenter
    }

    deinit {
        stopObserving()
    }

    public func startObserving(
        onSuspend: @escaping @Sendable (SystemSuspensionReason) -> Void,
        onResume: @escaping @Sendable (SystemSuspensionReason) -> Void
    ) {
        stopObserving()

        let wsTokens: [NSObjectProtocol] = [
            workspaceCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: nil
            ) { _ in
                onSuspend(.systemSleep)
            },
            workspaceCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: nil
            ) { _ in
                onResume(.systemSleep)
            },
            workspaceCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: nil
            ) { _ in
                onSuspend(.screenSleep)
            },
            workspaceCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: nil
            ) { _ in
                onResume(.screenSleep)
            },
        ]

        let distTokens: [NSObjectProtocol] = [
            distributedCenter.addObserver(
                forName: Self.screenLockedNotification,
                object: nil,
                queue: nil
            ) { _ in
                onSuspend(.screenLocked)
            },
            distributedCenter.addObserver(
                forName: Self.screenUnlockedNotification,
                object: nil,
                queue: nil
            ) { _ in
                onResume(.screenLocked)
            },
        ]

        lock.lock()
        workspaceTokens = wsTokens
        distributedTokens = distTokens
        lock.unlock()
    }

    public func stopObserving() {
        lock.lock()
        let wsTokens = workspaceTokens
        let distTokens = distributedTokens
        workspaceTokens = []
        distributedTokens = []
        lock.unlock()

        for token in wsTokens {
            workspaceCenter.removeObserver(token)
        }
        for token in distTokens {
            distributedCenter.removeObserver(token)
        }
    }
}
