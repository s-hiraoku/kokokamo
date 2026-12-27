import Foundation

/// メニューバー上の一時停止理由。
public enum MenuBarPauseReason: Equatable, Sendable {
    case user
    case systemSuspended
    case stopped
}

/// メニューバーのカメラ稼働状態インジケータ（稼働中／一時停止／権限不足／未キャリブレーション／エラー）。
public enum MenuBarCameraIndicator: Equatable, Sendable {
    case running(cameraName: String)
    case uncalibrated(cameraName: String?)
    case paused(reason: MenuBarPauseReason)
    case permissionMissing(
        missing: [AppPermissionKind],
        isRevoked: Bool,
        requiresRestartHint: Bool
    )
    case error(message: String)

    /// ステータスバーボタンのアイコン記号付きタイトル。
    public var statusBarTitle: String {
        switch self {
        case .running:
            return "● ここかも"
        case .uncalibrated:
            return "○ ここかも"
        case .paused:
            return "⏸ ここかも"
        case .permissionMissing, .error:
            return "⚠ ここかも"
        }
    }

    /// メニュー最上段に表示するインジケータ行の文言。
    public var menuTitle: String {
        switch self {
        case .running(let cameraName):
            return "状態: 稼働中（\(cameraName)）"
        case .uncalibrated(let cameraName):
            if let cameraName {
                return "状態: 未キャリブレーション（\(cameraName)）"
            }
            return "状態: 未キャリブレーション"
        case .paused(let reason):
            switch reason {
            case .user:
                return "状態: 一時停止中"
            case .systemSuspended:
                return "状態: 一時停止中（スリープ／画面ロック）"
            case .stopped:
                return "状態: 停止中"
            }
        case .permissionMissing(let missing, let isRevoked, _):
            let names = (missing.isEmpty ? [.accessibility] : missing)
                .map(\.displayName)
                .joined(separator: "・")
            if isRevoked {
                return "状態: 権限不足（\(names)が取り消されました）"
            }
            return "状態: 権限不足（\(names)）"
        case .error(let message):
            return "状態: エラー（\(message)）"
        }
    }
}

/// メニューバー UI の各項目タイトル・有効状態・権限案内表示を表す純粋なプレゼンテーションモデル。
public struct MenuBarPresentation: Equatable, Sendable {
    public let indicator: MenuBarCameraIndicator
    public let statusBarTitle: String
    public let statusBarToolTip: String
    public let indicatorMenuTitle: String
    public let detailStatusTitle: String

    public let showsPermissionSection: Bool
    public let permissionGuidanceTitle: String?
    public let permissionRestartHint: String?
    public let missingPermissionShortcuts: [AppPermissionKind]

    public let pauseResumeTitle: String
    public let isPauseResumeEnabled: Bool

    public let calibrateTitle: String
    public let isCalibrateEnabled: Bool

    public let resetOnlineCalibrationTitle: String
    public let isResetOnlineCalibrationEnabled: Bool

    public let openSettingsTitle: String
    public let isOpenSettingsEnabled: Bool

    public let quitTitle: String

    public init(snapshot: PrototypeStatusSnapshot) {
        let resolvedIndicator = Self.resolveIndicator(from: snapshot)
        self.indicator = resolvedIndicator
        self.statusBarTitle = resolvedIndicator.statusBarTitle
        self.indicatorMenuTitle = resolvedIndicator.menuTitle
        self.statusBarToolTip = resolvedIndicator.menuTitle
        self.detailStatusTitle = "詳細: \(snapshot.statusMessage)"

        let hasPermissionIssue = !snapshot.permissionState.isAllGranted
            || Self.hasFallbackUnauthorized(snapshot)
        let missing = Self.resolvedMissingPermissions(from: snapshot)

        self.showsPermissionSection = hasPermissionIssue
        if hasPermissionIssue {
            if !snapshot.permissionState.isAllGranted {
                self.permissionGuidanceTitle = snapshot.permissionState.statusSummary
                self.permissionRestartHint = snapshot.permissionState.restartGuidanceMessage
            } else {
                let names = missing.map(\.displayName).joined(separator: "・")
                self.permissionGuidanceTitle = "権限不足: \(names)の許可が必要です"
                self.permissionRestartHint = missing.contains(.inputMonitoring)
                    ? "権限を許可しても再開しない場合は、macOS の仕様によりアプリの再起動が必要です"
                    : nil
            }
            self.missingPermissionShortcuts = missing
        } else {
            self.permissionGuidanceTitle = nil
            self.permissionRestartHint = nil
            self.missingPermissionShortcuts = []
        }

        switch snapshot.pipelineState {
        case .pausedByUser, .stopped:
            self.pauseResumeTitle = "再開"
        default:
            self.pauseResumeTitle = "一時停止"
        }
        self.isPauseResumeEnabled = !hasPermissionIssue && snapshot.activity == .idle

        self.calibrateTitle = snapshot.activity == .calibrating
            ? "キャリブレーションをキャンセル"
            : "合わせ直し（キャリブレーション）"
        self.isCalibrateEnabled = snapshot.activity == .calibrating
            || (!hasPermissionIssue && snapshot.activity == .idle)

        if !snapshot.isOnlineCalibrationEnabled {
            self.resetOnlineCalibrationTitle = "オンライン補正をリセット（未有効）"
            self.isResetOnlineCalibrationEnabled = false
        } else if snapshot.hasOnlineCalibrationOffset {
            self.resetOnlineCalibrationTitle = "オンライン補正をリセット"
            self.isResetOnlineCalibrationEnabled = true
        } else {
            self.resetOnlineCalibrationTitle = "オンライン補正をリセット（補正なし）"
            self.isResetOnlineCalibrationEnabled = false
        }

        // 権限不足時でも設定画面は常に開ける。
        self.openSettingsTitle = "設定…"
        self.isOpenSettingsEnabled = true
        self.quitTitle = "終了"
    }

    private static func resolveIndicator(
        from snapshot: PrototypeStatusSnapshot
    ) -> MenuBarCameraIndicator {
        if !snapshot.permissionState.isAllGranted {
            return .permissionMissing(
                missing: snapshot.permissionState.missingPermissions,
                isRevoked: snapshot.permissionState.isRevoked,
                requiresRestartHint: snapshot.permissionState.requiresRestartHint
            )
        }

        if Self.hasFallbackUnauthorized(snapshot) {
            return .permissionMissing(
                missing: Self.resolvedMissingPermissions(from: snapshot),
                isRevoked: snapshot.candidateInputStatus == .permissionRevoked,
                requiresRestartHint: false
            )
        }

        switch snapshot.pipelineState {
        case .failed(let message):
            return .error(message: message)
        case .noCamera:
            return .error(message: "利用可能なカメラが見つかりません")
        case .pausedByUser:
            return .paused(reason: .user)
        case .suspended:
            return .paused(reason: .systemSuspended)
        case .stopped:
            if snapshot.candidateInputStatus == .failed {
                return .error(message: "イベント監視を開始できませんでした")
            }
            return .paused(reason: .stopped)
        case .unauthorized:
            return .permissionMissing(
                missing: [.camera],
                isRevoked: false,
                requiresRestartHint: false
            )
        case .running(let camera):
            if snapshot.candidateInputStatus == .failed {
                return .error(message: "イベント監視を開始できませんでした")
            }
            if !snapshot.isCalibrated {
                return .uncalibrated(cameraName: camera.localizedName)
            }
            return .running(cameraName: camera.localizedName)
        }
    }

    private static func hasFallbackUnauthorized(_ snapshot: PrototypeStatusSnapshot) -> Bool {
        if case .unauthorized = snapshot.pipelineState {
            return true
        }
        switch snapshot.candidateInputStatus {
        case .permissionRequired, .permissionRevoked:
            return true
        case .disabled, .stopped, .running, .failed:
            return false
        }
    }

    private static func resolvedMissingPermissions(
        from snapshot: PrototypeStatusSnapshot
    ) -> [AppPermissionKind] {
        if !snapshot.permissionState.isAllGranted {
            let missing = snapshot.permissionState.missingPermissions
            if !missing.isEmpty {
                return missing
            }
            let revoked = snapshot.permissionState.revokedPermissions
            return revoked.isEmpty ? [.accessibility] : revoked
        }

        var missing: [AppPermissionKind] = []
        if case .unauthorized = snapshot.pipelineState {
            missing.append(.camera)
        }
        switch snapshot.candidateInputStatus {
        case .permissionRequired(let status):
            if !status.isAccessibilityTrusted {
                missing.append(.accessibility)
            } else if !status.isListenEventAccessGranted {
                missing.append(.inputMonitoring)
            }
        case .permissionRevoked:
            missing.append(.accessibility)
        case .disabled, .stopped, .running, .failed:
            break
        }
        return missing
    }
}
