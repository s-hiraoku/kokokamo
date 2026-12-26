import AppKit
import Foundation

/// 前面アプリケーションの切り替えを購読するインターフェース。テストでは差し替える。
public protocol FrontmostApplicationObserving: AnyObject {
    func startObserving(onFrontmostApplicationChange: @escaping @Sendable () -> Void)
    func stopObserving()
}

/// `NSWorkspace.didActivateApplicationNotification` を監視する実装。
public final class WorkspaceFrontmostApplicationObserver: FrontmostApplicationObserving {
    private let workspaceCenter: NotificationCenter
    private let lock = NSLock()
    private var observerToken: NSObjectProtocol?

    public init(workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.workspaceCenter = workspaceCenter
    }

    deinit {
        stopObserving()
    }

    public func startObserving(onFrontmostApplicationChange: @escaping @Sendable () -> Void) {
        stopObserving()

        let token = workspaceCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { _ in
            onFrontmostApplicationChange()
        }

        lock.lock()
        observerToken = token
        lock.unlock()
    }

    public func stopObserving() {
        lock.lock()
        let token = observerToken
        observerToken = nil
        lock.unlock()

        if let token {
            workspaceCenter.removeObserver(token)
        }
    }
}
