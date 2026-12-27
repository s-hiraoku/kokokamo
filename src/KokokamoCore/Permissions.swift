import Foundation

/// アプリが動作するために必要（または環境依存で追加要求される）macOS 権限の種別。
public enum AppPermissionKind: String, CaseIterable, Hashable, Codable, Sendable {
    case camera
    case accessibility
    case inputMonitoring

    /// 画面・メニュー表示用の権限名。
    public var displayName: String {
        switch self {
        case .camera:
            return "カメラ"
        case .accessibility:
            return "アクセシビリティ"
        case .inputMonitoring:
            return "入力監視"
        }
    }

    /// メニューやステータス表示用の簡潔な用途説明。
    public var shortReason: String {
        switch self {
        case .camera:
            return "顔と頭の向きから視線を推定するために必要です"
        case .accessibility:
            return "押せる要素の取得・クリック実行・ホットキー監視に必要です"
        case .inputMonitoring:
            return "この macOS 環境でホットキーとキー入力を監視するために追加で必要です"
        }
    }

    /// 初回オンボーディングで 1 つずつ説明するための詳細文言。
    public var onboardingExplanation: String {
        switch self {
        case .camera:
            return "顔と頭の向きから見ている場所を推定するためにカメラを使用します。映像は保存せず、メモリ上でのみ処理して即座に破棄します。"
        case .accessibility:
            return "画面上の押せる要素の取得、クリック実行、およびホットキー検知と候補選択時のキー消費（.defaultTap）のためにアクセシビリティ権限が必要です。"
        case .inputMonitoring:
            return "お使いの macOS 環境ではイベント監視に追加で「入力監視」権限が求められました。許可後、反映されない場合はアプリの再起動が必要です。"
        }
    }

    /// macOS システム設定の該当プライバシーペインを開く URL 文字列。
    public var systemSettingsURLString: String {
        switch self {
        case .camera:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .inputMonitoring:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        }
    }

    /// macOS システム設定の該当プライバシーペイン URL。
    public var systemSettingsURL: URL {
        URL(string: systemSettingsURLString)!
    }

    /// メニューバーの許可先ショートカット項目タイトル。
    public var systemSettingsMenuTitle: String {
        "システム設定で「\(displayName)」を開く…"
    }

    /// 常に必須の権限か（入力監視は OS 要求時のみ対象）。
    public var isBaselineRequired: Bool {
        switch self {
        case .camera, .accessibility:
            return true
        case .inputMonitoring:
            return false
        }
    }

    /// macOS の仕様上、付与・再付与後にアプリ再起動が必要になりやすい権限か。
    public var mayRequireRestartAfterGrant: Bool {
        switch self {
        case .camera, .inputMonitoring:
            return true
        case .accessibility:
            return false
        }
    }
}

/// ある時点の OS 権限チェック結果のスナップショット。
public struct PermissionSnapshot: Equatable, Sendable {
    public let camera: CameraAuthorizationStatus
    public let isAccessibilityTrusted: Bool
    public let isInputMonitoringGranted: Bool
    public let isInputMonitoringRequired: Bool

    public init(
        camera: CameraAuthorizationStatus,
        isAccessibilityTrusted: Bool,
        isInputMonitoringGranted: Bool = false,
        isInputMonitoringRequired: Bool = false
    ) {
        self.camera = camera
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isInputMonitoringGranted = isInputMonitoringGranted
        self.isInputMonitoringRequired = isInputMonitoringRequired
    }

    /// すべての必須権限が許可済みとみなす既定値（テスト用／フォールバック用）。
    public static let allBaselineGranted = PermissionSnapshot(
        camera: .authorized,
        isAccessibilityTrusted: true,
        isInputMonitoringGranted: true,
        isInputMonitoringRequired: false
    )

    public var isCameraAuthorized: Bool {
        camera == .authorized
    }

    /// 現在チェック対象となる権限の一覧（表示・案内順）。
    public var requiredPermissions: [AppPermissionKind] {
        var result: [AppPermissionKind] = [.camera, .accessibility]
        if isInputMonitoringRequired {
            result.append(.inputMonitoring)
        }
        return result
    }

    public func isGranted(_ kind: AppPermissionKind) -> Bool {
        switch kind {
        case .camera:
            return isCameraAuthorized
        case .accessibility:
            return isAccessibilityTrusted
        case .inputMonitoring:
            return isInputMonitoringGranted
        }
    }

    /// 現在不足している必須権限の一覧。
    public var missingPermissions: [AppPermissionKind] {
        requiredPermissions.filter { !isGranted($0) }
    }

    /// 現在許可済みの必須権限の一覧。
    public var grantedRequiredPermissions: [AppPermissionKind] {
        requiredPermissions.filter { isGranted($0) }
    }

    public var areAllRequiredPermissionsGranted: Bool {
        missingPermissions.isEmpty
    }

    public var hasAnyRequiredPermissionGranted: Bool {
        !grantedRequiredPermissions.isEmpty
    }

    public func requiringInputMonitoring(_ required: Bool) -> PermissionSnapshot {
        PermissionSnapshot(
            camera: camera,
            isAccessibilityTrusted: isAccessibilityTrusted,
            isInputMonitoringGranted: isInputMonitoringGranted,
            isInputMonitoringRequired: required
        )
    }
}

/// 権限状態機械の全体状態。
public enum PermissionOverallState: Equatable, Sendable {
    /// 必須権限が 1 つも許可されていない。
    case noneGranted(missing: [AppPermissionKind])
    /// 一部の必須権限のみ許可されている。
    case partiallyGranted(granted: [AppPermissionKind], missing: [AppPermissionKind])
    /// すべての必須権限が揃っており稼働可能。
    case allGranted
    /// 稼働後に権限が取り消された（またはイベントタップが無効化された）。
    case revoked(
        revoked: [AppPermissionKind],
        missing: [AppPermissionKind],
        requiresRestartHint: Bool
    )

    public var isAllGranted: Bool {
        if case .allGranted = self { return true }
        return false
    }

    public var isRevoked: Bool {
        if case .revoked = self { return true }
        return false
    }

    public var missingPermissions: [AppPermissionKind] {
        switch self {
        case .noneGranted(let missing), .partiallyGranted(_, let missing):
            return missing
        case .revoked(_, let missing, _):
            return missing
        case .allGranted:
            return []
        }
    }

    public var revokedPermissions: [AppPermissionKind] {
        if case .revoked(let revoked, _, _) = self {
            return revoked
        }
        return []
    }

    public var requiresRestartHint: Bool {
        switch self {
        case .revoked(_, _, let requiresRestartHint):
            return requiresRestartHint
        case .noneGranted(let missing), .partiallyGranted(_, let missing):
            return missing.contains(.inputMonitoring)
        case .allGranted:
            return false
        }
    }

    /// メニューバーや案内バナーに表示する状態理由の要約。
    public var statusSummary: String {
        switch self {
        case .allGranted:
            return "必要な権限はすべて許可済みです"
        case .noneGranted(let missing):
            let names = Self.joinedNames(missing)
            return "権限不足: \(names)の許可が必要です"
        case .partiallyGranted(_, let missing):
            let names = Self.joinedNames(missing)
            return "権限不足: \(names)の許可が必要です"
        case .revoked(let revoked, let missing, _):
            let target = missing.isEmpty ? revoked : missing
            let names = Self.joinedNames(target)
            return "権限取消: \(names)が取り消されたため機能を停止しました"
        }
    }

    /// 再起動が必要になりうる場合の補足メッセージ。
    public var restartGuidanceMessage: String? {
        guard requiresRestartHint else { return nil }
        return "権限を許可しても再開しない場合は、macOS の仕様によりアプリの再起動が必要です"
    }

    private static func joinedNames(_ kinds: [AppPermissionKind]) -> String {
        let resolved = kinds.isEmpty ? [.accessibility] : kinds
        return resolved.map(\.displayName).joined(separator: "・")
    }
}

/// 権限状態機械の 1 ステップ遷移結果。
public struct PermissionTransition: Equatable, Sendable {
    public let previousState: PermissionOverallState
    public let state: PermissionOverallState
    public let didBecomeAllGranted: Bool
    public let didRecoverFromRevocation: Bool
    public let shouldStopActiveFeatures: Bool
    public let shouldAttemptRecovery: Bool
    public let newlyRevokedPermissions: [AppPermissionKind]

    public var stateChanged: Bool {
        previousState != state
    }

    public init(
        previousState: PermissionOverallState,
        state: PermissionOverallState,
        didBecomeAllGranted: Bool = false,
        didRecoverFromRevocation: Bool = false,
        shouldStopActiveFeatures: Bool = false,
        shouldAttemptRecovery: Bool = false,
        newlyRevokedPermissions: [AppPermissionKind] = []
    ) {
        self.previousState = previousState
        self.state = state
        self.didBecomeAllGranted = didBecomeAllGranted
        self.didRecoverFromRevocation = didRecoverFromRevocation
        self.shouldStopActiveFeatures = shouldStopActiveFeatures
        self.shouldAttemptRecovery = shouldAttemptRecovery
        self.newlyRevokedPermissions = newlyRevokedPermissions
    }
}

/// カメラ・アクセシビリティ（＋OS 要求時の入力監視）の権限遷移を管理する純粋な状態機械。
///
/// 未許可 → 片方許可 → 両方許可 → 実行中取り消し → 復帰 の遷移と、
/// 取り消し時の即座の停止指示・自動復帰判定を一元管理する。
public struct PermissionStateMachine: Sendable {
    public private(set) var state: PermissionOverallState
    public private(set) var lastSnapshot: PermissionSnapshot
    public private(set) var isInputMonitoringRequired: Bool
    private var hasEverBeenAllGranted: Bool
    private var hasConfirmedActiveEventTap: Bool
    private var isEventTapRevocationPendingRecovery: Bool
    private var didObserveUntrustedAfterTapRevocation: Bool
    private var accumulatedRevokedPermissions: [AppPermissionKind]
    private var requiresRestartHint: Bool

    public init(initialSnapshot: PermissionSnapshot) {
        self.isInputMonitoringRequired = initialSnapshot.isInputMonitoringRequired
        self.lastSnapshot = initialSnapshot
        self.hasConfirmedActiveEventTap = false
        self.isEventTapRevocationPendingRecovery = false
        self.didObserveUntrustedAfterTapRevocation = false
        self.accumulatedRevokedPermissions = []
        self.requiresRestartHint = initialSnapshot.isInputMonitoringRequired && !initialSnapshot.isInputMonitoringGranted

        let missing = initialSnapshot.missingPermissions
        if missing.isEmpty {
            self.state = .allGranted
            self.hasEverBeenAllGranted = true
        } else {
            let granted = initialSnapshot.grantedRequiredPermissions
            self.state = granted.isEmpty
                ? .noneGranted(missing: missing)
                : .partiallyGranted(granted: granted, missing: missing)
            self.hasEverBeenAllGranted = false
        }
    }

    /// 最新の OS 権限スナップショットを反映し、必要な停止・復帰アクションを含む遷移結果を返す。
    @discardableResult
    public mutating func update(snapshot rawSnapshot: PermissionSnapshot) -> PermissionTransition {
        let previousState = state
        let effectiveInputMonitoringRequired = isInputMonitoringRequired || rawSnapshot.isInputMonitoringRequired
        isInputMonitoringRequired = effectiveInputMonitoringRequired
        let snapshot = rawSnapshot.requiringInputMonitoring(effectiveInputMonitoringRequired)
        lastSnapshot = snapshot

        let missing = snapshot.missingPermissions
        let granted = snapshot.grantedRequiredPermissions

        // 1. すでに実行中取り消し状態にいる場合
        if case .revoked = previousState {
            if !missing.isEmpty {
                if !snapshot.isAccessibilityTrusted
                    || (effectiveInputMonitoringRequired && !snapshot.isInputMonitoringGranted)
                {
                    didObserveUntrustedAfterTapRevocation = true
                }
                let newlyRevoked = appendRevokedPermissions(missing)
                if missing.contains(where: \.mayRequireRestartAfterGrant) {
                    requiresRestartHint = true
                }
                state = .revoked(
                    revoked: accumulatedRevokedPermissions,
                    missing: missing,
                    requiresRestartHint: requiresRestartHint
                )
                return PermissionTransition(
                    previousState: previousState,
                    state: state,
                    newlyRevokedPermissions: newlyRevoked
                )
            }

            // OS チェック上は不足なしだが、イベントタップ取消直後に未信頼状態をまだ観測していない場合は
            // 上位にタップ再作成での復帰検証を依頼する。
            if isEventTapRevocationPendingRecovery && !didObserveUntrustedAfterTapRevocation {
                return PermissionTransition(
                    previousState: previousState,
                    state: state,
                    shouldAttemptRecovery: true
                )
            }

            // 全権限が復帰した。
            isEventTapRevocationPendingRecovery = false
            didObserveUntrustedAfterTapRevocation = false
            accumulatedRevokedPermissions = []
            requiresRestartHint = false
            hasEverBeenAllGranted = true
            state = .allGranted
            return PermissionTransition(
                previousState: previousState,
                state: state,
                didBecomeAllGranted: true,
                didRecoverFromRevocation: true
            )
        }

        // 2. 全権限が揃っていた状態から一部または全部を失った場合（実行中取り消し）
        if previousState.isAllGranted && !missing.isEmpty {
            accumulatedRevokedPermissions = missing
            requiresRestartHint = requiresRestartHint || missing.contains(where: \.mayRequireRestartAfterGrant)
            state = .revoked(
                revoked: accumulatedRevokedPermissions,
                missing: missing,
                requiresRestartHint: requiresRestartHint
            )
            return PermissionTransition(
                previousState: previousState,
                state: state,
                shouldStopActiveFeatures: true,
                newlyRevokedPermissions: missing
            )
        }

        // 3. 初回導入・部分許可フェーズの遷移
        if missing.isEmpty {
            hasEverBeenAllGranted = true
            requiresRestartHint = false
            state = .allGranted
            return PermissionTransition(
                previousState: previousState,
                state: state,
                didBecomeAllGranted: !previousState.isAllGranted
            )
        }

        state = granted.isEmpty
            ? .noneGranted(missing: missing)
            : .partiallyGranted(granted: granted, missing: missing)
        return PermissionTransition(
            previousState: previousState,
            state: state
        )
    }

    /// 実行中のイベントタップが取り消し・無効化されたことを即座に通知する。
    @discardableResult
    public mutating func reportEventTapRevoked(
        snapshot rawSnapshot: PermissionSnapshot
    ) -> PermissionTransition {
        let previousState = state
        let effectiveInputMonitoringRequired = isInputMonitoringRequired || rawSnapshot.isInputMonitoringRequired
        isInputMonitoringRequired = effectiveInputMonitoringRequired
        let snapshot = rawSnapshot.requiringInputMonitoring(effectiveInputMonitoringRequired)
        lastSnapshot = snapshot

        hasEverBeenAllGranted = true
        isEventTapRevocationPendingRecovery = true

        var missing = snapshot.missingPermissions
        if missing.isEmpty {
            if effectiveInputMonitoringRequired && !snapshot.isInputMonitoringGranted {
                missing = [.inputMonitoring]
            } else {
                missing = [.accessibility]
            }
            didObserveUntrustedAfterTapRevocation = false
        } else {
            didObserveUntrustedAfterTapRevocation = !snapshot.isAccessibilityTrusted
                || (effectiveInputMonitoringRequired && !snapshot.isInputMonitoringGranted)
        }

        let newlyRevoked = appendRevokedPermissions(missing)
        if missing.contains(where: \.mayRequireRestartAfterGrant) {
            requiresRestartHint = true
        }
        state = .revoked(
            revoked: accumulatedRevokedPermissions,
            missing: missing,
            requiresRestartHint: requiresRestartHint
        )

        return PermissionTransition(
            previousState: previousState,
            state: state,
            shouldStopActiveFeatures: !previousState.isRevoked,
            newlyRevokedPermissions: newlyRevoked
        )
    }

    /// `CGEventTap` の開始失敗を反映する。アクセシビリティ許可済みかつ入力監視未許可の場合のみ
    /// 入力監視権限を不足権限として有効化する。
    @discardableResult
    public mutating func reportEventTapStartFailed(
        _ error: EventTapStartError,
        snapshot rawSnapshot: PermissionSnapshot
    ) -> PermissionTransition {
        let previousState = state

        switch error {
        case .permissionDenied(let tapStatus):
            let discoveredInputMonitoringRequirement =
                tapStatus.isAccessibilityTrusted && !tapStatus.isListenEventAccessGranted
            if discoveredInputMonitoringRequirement {
                isInputMonitoringRequired = true
                requiresRestartHint = true
            }

            let mergedSnapshot = PermissionSnapshot(
                camera: rawSnapshot.camera,
                isAccessibilityTrusted: rawSnapshot.isAccessibilityTrusted && tapStatus.isAccessibilityTrusted,
                isInputMonitoringGranted: tapStatus.isListenEventAccessGranted,
                isInputMonitoringRequired: isInputMonitoringRequired
            )
            lastSnapshot = mergedSnapshot

            // 初回起動で初めて入力監視が必要と判明した場合は「取り消し」ではなく「権限不足」として案内する。
            if discoveredInputMonitoringRequirement && !hasConfirmedActiveEventTap && !previousState.isRevoked {
                let missing = mergedSnapshot.missingPermissions
                let granted = mergedSnapshot.grantedRequiredPermissions
                hasEverBeenAllGranted = false
                state = granted.isEmpty
                    ? .noneGranted(missing: missing)
                    : .partiallyGranted(granted: granted, missing: missing)
                return PermissionTransition(
                    previousState: previousState,
                    state: state,
                    shouldStopActiveFeatures: previousState.isAllGranted
                )
            }

            return update(snapshot: mergedSnapshot)

        case .failedToCreateTap:
            let snapshot = rawSnapshot.requiringInputMonitoring(isInputMonitoringRequired)
            lastSnapshot = snapshot
            if previousState.isRevoked {
                requiresRestartHint = true
                let missing = snapshot.missingPermissions.isEmpty
                    ? (accumulatedRevokedPermissions.isEmpty ? [.accessibility] : accumulatedRevokedPermissions)
                    : snapshot.missingPermissions
                state = .revoked(
                    revoked: accumulatedRevokedPermissions.isEmpty ? missing : accumulatedRevokedPermissions,
                    missing: missing,
                    requiresRestartHint: true
                )
                return PermissionTransition(previousState: previousState, state: state)
            }
            return update(snapshot: snapshot)
        }
    }

    /// イベントタップの開始（または復帰）が実際に成功したことを記録する。
    @discardableResult
    public mutating func markEventTapStarted(
        snapshot rawSnapshot: PermissionSnapshot
    ) -> PermissionTransition {
        let previousState = state
        hasConfirmedActiveEventTap = true
        isEventTapRevocationPendingRecovery = false
        didObserveUntrustedAfterTapRevocation = false

        // イベントタップが実際に開始できたなら、入力監視が未許可でもこの環境では不要と判断できる。
        if !rawSnapshot.isInputMonitoringGranted {
            isInputMonitoringRequired = false
        }

        let snapshot = rawSnapshot.requiringInputMonitoring(isInputMonitoringRequired)
        lastSnapshot = snapshot

        guard snapshot.missingPermissions.isEmpty else {
            return update(snapshot: snapshot)
        }

        accumulatedRevokedPermissions = []
        requiresRestartHint = false
        hasEverBeenAllGranted = true
        state = .allGranted
        return PermissionTransition(
            previousState: previousState,
            state: state,
            didBecomeAllGranted: !previousState.isAllGranted,
            didRecoverFromRevocation: previousState.isRevoked
        )
    }

    /// 復帰試行（イベントタップ再作成やカメラ再開）が失敗したときに再起動案内フラグを立てる。
    @discardableResult
    public mutating func reportRecoveryAttemptFailed(
        requiresRestart: Bool,
        failedPermission: AppPermissionKind? = nil
    ) -> PermissionTransition {
        let previousState = state
        requiresRestartHint = requiresRestartHint || requiresRestart

        switch previousState {
        case .revoked(let revoked, let missing, _):
            state = .revoked(
                revoked: revoked,
                missing: missing,
                requiresRestartHint: requiresRestartHint
            )
            return PermissionTransition(previousState: previousState, state: state)

        case .allGranted:
            let kind = failedPermission ?? (isInputMonitoringRequired ? .inputMonitoring : .accessibility)
            isEventTapRevocationPendingRecovery = (kind != .camera)
            didObserveUntrustedAfterTapRevocation = false
            accumulatedRevokedPermissions = [kind]
            state = .revoked(
                revoked: [kind],
                missing: [kind],
                requiresRestartHint: requiresRestartHint
            )
            return PermissionTransition(
                previousState: previousState,
                state: state,
                shouldStopActiveFeatures: true,
                newlyRevokedPermissions: [kind]
            )

        case .noneGranted, .partiallyGranted:
            return PermissionTransition(previousState: previousState, state: state)
        }
    }

    private mutating func appendRevokedPermissions(_ permissions: [AppPermissionKind]) -> [AppPermissionKind] {
        var newlyAdded: [AppPermissionKind] = []
        for kind in permissions where !accumulatedRevokedPermissions.contains(kind) {
            accumulatedRevokedPermissions.append(kind)
            newlyAdded.append(kind)
        }
        return newlyAdded
    }
}
