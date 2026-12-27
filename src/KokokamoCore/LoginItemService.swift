import Foundation
import ServiceManagement

/// macOS ログイン時起動（`SMAppService.mainApp`）のシステム登録状態。
public enum LoginItemRegistrationStatus: Equatable, Hashable, Sendable {
    case enabled
    case notRegistered
    case requiresApproval
    case notFound

    /// 現在ログイン時起動が有効かどうか。
    public var isEnabled: Bool {
        self == .enabled
    }

    /// 設定画面向けの分かりやすい状態説明。
    public var statusDescription: String {
        switch self {
        case .enabled:
            return "有効（macOS ログイン時に自動起動します）"
        case .notRegistered:
            return "無効"
        case .requiresApproval:
            return "システム設定 ＞ 一般 ＞ ログイン項目 での承認が必要です"
        case .notFound:
            return "アプリバンドル（.app）から起動した場合に利用できます"
        }
    }
}

/// `SMAppService.mainApp` によるログイン時起動の登録・解除・状態確認インターフェース。テストでは差し替える。
public protocol LoginItemManaging: Sendable {
    func currentStatus() -> LoginItemRegistrationStatus
    func register() throws
    func unregister() throws
    func openSystemSettingsLoginItems()
}

/// `SMAppService.mainApp` を用いる本番実装。
public struct SystemLoginItemManager: LoginItemManaging {
    public init() {}

    public func currentStatus() -> LoginItemRegistrationStatus {
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .notRegistered
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .notFound
        @unknown default:
            return .notRegistered
        }
    }

    public func register() throws {
        try SMAppService.mainApp.register()
    }

    public func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    public func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
