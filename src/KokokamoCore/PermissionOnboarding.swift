import Foundation

/// 初回オンボーディング表示済みフラグの永続化インターフェース。テストでは差し替える。
public protocol OnboardingPreferencesStoring: AnyObject {
    var hasCompletedInitialOnboarding: Bool { get set }
}

/// `UserDefaults` に初回オンボーディング完了状態を保存する標準実装。
public final class UserDefaultsOnboardingPreferencesStore: OnboardingPreferencesStoring {
    public static let defaultKey = "kokokamo.onboarding.completed"

    private let userDefaults: UserDefaults
    private let key: String

    public init(
        userDefaults: UserDefaults = .standard,
        key: String = UserDefaultsOnboardingPreferencesStore.defaultKey
    ) {
        self.userDefaults = userDefaults
        self.key = key
    }

    public var hasCompletedInitialOnboarding: Bool {
        get { userDefaults.bool(forKey: key) }
        set { userDefaults.set(newValue, forKey: key) }
    }
}

/// オンボーディング画面の現在ステップ。
public enum OnboardingStep: Equatable, Sendable {
    case permission(AppPermissionKind)
    case completed
}

/// オンボーディング画面の主ボタンが実行するアクション。
public enum OnboardingPrimaryAction: Equatable, Sendable {
    case requestPermission(AppPermissionKind)
    case openSystemSettings(AppPermissionKind)
    case advance
    case finish
}

/// オンボーディング UI の 1 ステップ分の表示データ。
public struct OnboardingStepPresentation: Equatable, Sendable {
    public let step: OnboardingStep
    public let stepNumber: Int
    public let totalSteps: Int
    public let title: String
    public let explanation: String
    public let statusText: String
    public let isCurrentPermissionGranted: Bool
    public let primaryAction: OnboardingPrimaryAction
    public let primaryButtonTitle: String
    public let systemSettingsPermission: AppPermissionKind?
    public let restartHint: String?
    public let canGoBack: Bool

    public init(
        step: OnboardingStep,
        stepNumber: Int,
        totalSteps: Int,
        title: String,
        explanation: String,
        statusText: String,
        isCurrentPermissionGranted: Bool,
        primaryAction: OnboardingPrimaryAction,
        primaryButtonTitle: String,
        systemSettingsPermission: AppPermissionKind?,
        restartHint: String?,
        canGoBack: Bool
    ) {
        self.step = step
        self.stepNumber = stepNumber
        self.totalSteps = totalSteps
        self.title = title
        self.explanation = explanation
        self.statusText = statusText
        self.isCurrentPermissionGranted = isCurrentPermissionGranted
        self.primaryAction = primaryAction
        self.primaryButtonTitle = primaryButtonTitle
        self.systemSettingsPermission = systemSettingsPermission
        self.restartHint = restartHint
        self.canGoBack = canGoBack
    }
}

/// 必要な権限を 1 つずつ説明しながら案内するオンボーディング進行モデル。
public struct PermissionOnboardingFlow: Equatable, Sendable {
    public private(set) var snapshot: PermissionSnapshot
    public private(set) var requiresRestartHint: Bool
    public private(set) var currentStep: OnboardingStep

    public var orderedPermissions: [AppPermissionKind] {
        snapshot.requiredPermissions
    }

    public init(
        snapshot: PermissionSnapshot,
        requiresRestartHint: Bool = false
    ) {
        self.snapshot = snapshot
        self.requiresRestartHint = requiresRestartHint
        if let firstMissing = snapshot.missingPermissions.first {
            self.currentStep = .permission(firstMissing)
        } else {
            self.currentStep = .completed
        }
    }

    /// 初回起動時にオンボーディングを自動表示すべきかを判定する。
    public static func shouldPresentAutomaticallyOnLaunch(
        snapshot: PermissionSnapshot,
        hasCompletedOnboarding: Bool
    ) -> Bool {
        !snapshot.areAllRequiredPermissionsGranted && !hasCompletedOnboarding
    }

    /// 最新の権限スナップショットを反映し、現在のステップが許可済みになったら次へ進める。
    public mutating func update(
        snapshot: PermissionSnapshot,
        requiresRestartHint: Bool = false
    ) {
        self.snapshot = snapshot
        self.requiresRestartHint = requiresRestartHint

        if snapshot.areAllRequiredPermissionsGranted {
            currentStep = .completed
            return
        }

        switch currentStep {
        case .completed:
            if let firstMissing = snapshot.missingPermissions.first {
                currentStep = .permission(firstMissing)
            }
        case .permission(let kind):
            if !orderedPermissions.contains(kind) {
                if let firstMissing = snapshot.missingPermissions.first {
                    currentStep = .permission(firstMissing)
                } else {
                    currentStep = .completed
                }
                return
            }
            if snapshot.isGranted(kind) {
                if let nextMissing = nextMissingPermission(after: kind) ?? snapshot.missingPermissions.first {
                    currentStep = .permission(nextMissing)
                } else {
                    currentStep = .completed
                }
            }
        }
    }

    /// 最初の不足権限ステップ（すべて許可済みなら完了）へ移動する。
    public mutating func focusFirstMissing() {
        if let firstMissing = snapshot.missingPermissions.first {
            currentStep = .permission(firstMissing)
        } else {
            currentStep = .completed
        }
    }

    /// 次のステップへ進める。
    public mutating func advance() {
        switch currentStep {
        case .completed:
            return
        case .permission(let kind):
            let steps = orderedPermissions
            guard let index = steps.firstIndex(of: kind) else {
                focusFirstMissing()
                return
            }
            if index + 1 < steps.count {
                currentStep = .permission(steps[index + 1])
            } else if snapshot.areAllRequiredPermissionsGranted {
                currentStep = .completed
            } else if let firstMissing = snapshot.missingPermissions.first {
                currentStep = .permission(firstMissing)
            }
        }
    }

    /// 前のステップへ戻る。
    public mutating func goBack() {
        let steps = orderedPermissions
        switch currentStep {
        case .completed:
            if let last = steps.last {
                currentStep = .permission(last)
            }
        case .permission(let kind):
            guard let index = steps.firstIndex(of: kind), index > 0 else { return }
            currentStep = .permission(steps[index - 1])
        }
    }

    /// 現在ステップの画面表示データを作成する。
    public var presentation: OnboardingStepPresentation {
        let steps = orderedPermissions
        let total = steps.count

        switch currentStep {
        case .completed:
            return OnboardingStepPresentation(
                step: .completed,
                stepNumber: total,
                totalSteps: total,
                title: requiresRestartHint ? "アプリの再起動が必要な場合があります" : "権限の準備が完了しました",
                explanation: requiresRestartHint
                    ? "必要な権限は許可されていますが、機能はまだ復帰していません。"
                    : "必要な権限がすべて許可されました。メニューバーの「ここかも」から合わせ直しや一時停止、設定をいつでも操作できます。",
                statusText: "すべての必須権限が許可済みです",
                isCurrentPermissionGranted: true,
                primaryAction: .finish,
                primaryButtonTitle: "始める",
                systemSettingsPermission: nil,
                restartHint: requiresRestartHint ? Self.restartHintText : nil,
                canGoBack: false
            )

        case .permission(let kind):
            let index = (steps.firstIndex(of: kind) ?? 0) + 1
            let granted = snapshot.isGranted(kind)
            let (primaryAction, primaryTitle) = Self.primaryButton(for: kind, snapshot: snapshot)
            let statusText = Self.statusText(for: kind, snapshot: snapshot)
            let restartHint: String? = (requiresRestartHint || kind == .inputMonitoring)
                ? Self.restartHintText
                : nil

            return OnboardingStepPresentation(
                step: .permission(kind),
                stepNumber: index,
                totalSteps: total,
                title: "\(kind.displayName)の許可",
                explanation: kind.onboardingExplanation,
                statusText: statusText,
                isCurrentPermissionGranted: granted,
                primaryAction: primaryAction,
                primaryButtonTitle: primaryTitle,
                systemSettingsPermission: kind,
                restartHint: restartHint,
                canGoBack: index > 1
            )
        }
    }

    private static let restartHintText =
        "システム設定で許可しても反映されない場合は、macOS の仕様によりアプリの再起動が必要です。"

    private func nextMissingPermission(after kind: AppPermissionKind) -> AppPermissionKind? {
        let steps = orderedPermissions
        guard let currentIndex = steps.firstIndex(of: kind) else { return nil }
        for nextIndex in (currentIndex + 1)..<steps.count {
            let candidate = steps[nextIndex]
            if !snapshot.isGranted(candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func primaryButton(
        for kind: AppPermissionKind,
        snapshot: PermissionSnapshot
    ) -> (OnboardingPrimaryAction, String) {
        if snapshot.isGranted(kind) {
            return (.advance, "次へ")
        }

        switch kind {
        case .camera:
            if snapshot.camera == .notDetermined {
                return (.requestPermission(.camera), "カメラの許可をリクエスト")
            }
            return (.openSystemSettings(.camera), "システム設定でカメラを開く")

        case .accessibility:
            return (.requestPermission(.accessibility), "アクセシビリティの許可をリクエスト")

        case .inputMonitoring:
            return (.requestPermission(.inputMonitoring), "入力監視の許可をリクエスト")
        }
    }

    private static func statusText(
        for kind: AppPermissionKind,
        snapshot: PermissionSnapshot
    ) -> String {
        switch kind {
        case .camera:
            switch snapshot.camera {
            case .authorized:
                return "状態: 許可済み ✓"
            case .notDetermined:
                return "状態: 未設定（許可リクエストを行えます）"
            case .denied:
                return "状態: 未許可（システム設定でオンにしてください）"
            case .restricted:
                return "状態: 機能制限により利用できません"
            }

        case .accessibility:
            return snapshot.isAccessibilityTrusted
                ? "状態: 許可済み ✓"
                : "状態: 未許可（システム設定 ＞ プライバシーとセキュリティ ＞ アクセシビリティ で許可してください）"

        case .inputMonitoring:
            return snapshot.isInputMonitoringGranted
                ? "状態: 許可済み ✓"
                : "状態: 未許可（システム設定 ＞ プライバシーとセキュリティ ＞ 入力監視 で許可してください）"
        }
    }
}

/// 権限オンボーディング UI の表示インターフェース。テストでは差し替える。
@MainActor
public protocol PermissionOnboardingPresenting: AnyObject {
    var isPresented: Bool { get }
    func present(flow: PermissionOnboardingFlow)
    func update(flow: PermissionOnboardingFlow)
    func dismiss()
}

/// 設定画面 UI の表示インターフェース。テストでは差し替える。
@MainActor
public protocol SettingsWindowPresenting: AnyObject {
    var isPresented: Bool { get }
    func present(snapshot: PrototypeStatusSnapshot)
    func update(snapshot: PrototypeStatusSnapshot)
    func dismiss()
}

/// 起動時のオンボーディング自動表示・メニューバーからの権限案内・設定画面オープンを
/// 統一管理する軽量コーディネータ。
@MainActor
public final class AppPermissionShellCoordinator {
    public let controller: GazePrototypeController
    public private(set) var onboardingFlow: PermissionOnboardingFlow

    private let onboardingPreferences: any OnboardingPreferencesStoring
    private let onboardingPresenter: any PermissionOnboardingPresenting
    private let settingsPresenter: any SettingsWindowPresenting
    private var isLaunching = false

    public init(
        controller: GazePrototypeController,
        onboardingPreferences: any OnboardingPreferencesStoring,
        onboardingPresenter: any PermissionOnboardingPresenting,
        settingsPresenter: any SettingsWindowPresenting
    ) {
        self.controller = controller
        self.onboardingPreferences = onboardingPreferences
        self.onboardingPresenter = onboardingPresenter
        self.settingsPresenter = settingsPresenter
        let initialSnapshot = controller.snapshot
        self.onboardingFlow = PermissionOnboardingFlow(
            snapshot: initialSnapshot.permissionSnapshot,
            requiresRestartHint: initialSnapshot.permissionState.requiresRestartHint
        )
    }

    /// アプリ起動処理。権限が揃っていなくてもクラッシュせず常駐し、初回のみオンボーディングを自動表示する。
    public func handleApplicationDidFinishLaunching() {
        isLaunching = true
        controller.start()
        isLaunching = false

        let snapshot = controller.snapshot
        onboardingFlow = PermissionOnboardingFlow(
            snapshot: snapshot.permissionSnapshot,
            requiresRestartHint: snapshot.permissionState.requiresRestartHint
        )

        if snapshot.permissionState.isAllGranted && snapshot.permissionSnapshot.areAllRequiredPermissionsGranted {
            onboardingPreferences.hasCompletedInitialOnboarding = true
        } else if PermissionOnboardingFlow.shouldPresentAutomaticallyOnLaunch(
            snapshot: snapshot.permissionSnapshot,
            hasCompletedOnboarding: onboardingPreferences.hasCompletedInitialOnboarding
        ) {
            onboardingPresenter.present(flow: onboardingFlow)
        }
    }

    /// `controller.onSnapshotChange` から呼び出し、表示中のオンボーディング／設定画面を最新状態へ同期する。
    public func handleSnapshotUpdate(_ snapshot: PrototypeStatusSnapshot) {
        onboardingFlow.update(
            snapshot: snapshot.permissionSnapshot,
            requiresRestartHint: snapshot.permissionState.requiresRestartHint
        )
        if !isLaunching,
           snapshot.permissionState.isAllGranted,
           snapshot.permissionSnapshot.areAllRequiredPermissionsGranted
        {
            onboardingPreferences.hasCompletedInitialOnboarding = true
        }
        if onboardingPresenter.isPresented {
            onboardingPresenter.update(flow: onboardingFlow)
        }
        if settingsPresenter.isPresented {
            settingsPresenter.update(snapshot: snapshot)
        }
    }

    /// アプリが前面復帰したとき（システム設定から戻った直後など）に権限を再チェックする。
    public func handleApplicationDidBecomeActive() {
        controller.refreshPermissions()
    }

    /// メニューバーまたは設定画面からオンボーディング案内を開く。
    public func openOnboarding() {
        let snapshot = controller.snapshot
        onboardingFlow.update(
            snapshot: snapshot.permissionSnapshot,
            requiresRestartHint: snapshot.permissionState.requiresRestartHint
        )
        onboardingFlow.focusFirstMissing()
        onboardingPresenter.present(flow: onboardingFlow)
    }

    /// メニューバーから設定画面を開く（権限未許可時でも常に開ける）。
    public func openSettings() {
        settingsPresenter.present(snapshot: controller.snapshot)
    }

    /// オンボーディング画面の主ボタンアクションを実行する。
    public func performOnboardingPrimaryAction() async {
        let presentation = onboardingFlow.presentation
        switch presentation.primaryAction {
        case .requestPermission(let kind):
            await controller.requestPermission(kind)
            syncFlowAfterInteraction()
        case .openSystemSettings(let kind):
            _ = controller.openSystemSettings(for: kind)
        case .advance:
            onboardingFlow.advance()
            if onboardingPresenter.isPresented {
                onboardingPresenter.update(flow: onboardingFlow)
            }
        case .finish:
            onboardingPreferences.hasCompletedInitialOnboarding = true
            onboardingPresenter.dismiss()
        }
    }

    /// オンボーディング画面から前のステップへ戻る。
    public func goBackOnboardingStep() {
        onboardingFlow.goBack()
        if onboardingPresenter.isPresented {
            onboardingPresenter.update(flow: onboardingFlow)
        }
    }

    /// オンボーディング画面を「あとで設定する」で閉じる（アプリはメニューバーに常駐したまま）。
    public func dismissOnboardingForLater() {
        onboardingPreferences.hasCompletedInitialOnboarding = true
        onboardingPresenter.dismiss()
    }

    /// メニューバー・オンボーディング・設定画面からシステム設定の該当ペインを開く。
    @discardableResult
    public func openSystemSettings(for permission: AppPermissionKind) -> Bool {
        controller.openSystemSettings(for: permission)
    }

    private func syncFlowAfterInteraction() {
        let snapshot = controller.snapshot
        onboardingFlow.update(
            snapshot: snapshot.permissionSnapshot,
            requiresRestartHint: snapshot.permissionState.requiresRestartHint
        )
        if onboardingPresenter.isPresented {
            onboardingPresenter.update(flow: onboardingFlow)
        }
    }
}

