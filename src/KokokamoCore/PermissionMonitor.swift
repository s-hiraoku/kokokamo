import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// システム設定の該当プライバシーペインを開くインターフェース。テストでは差し替える。
@MainActor
public protocol SystemSettingsOpening: AnyObject {
    @discardableResult
    func openSystemSettings(for permission: AppPermissionKind) -> Bool
}

/// `NSWorkspace` を使ってシステム設定の該当プライバシーペインを開く実装。
@MainActor
public final class WorkspaceSystemSettingsOpener: SystemSettingsOpening {
    public init() {}

    @discardableResult
    public func openSystemSettings(for permission: AppPermissionKind) -> Bool {
        NSWorkspace.shared.open(permission.systemSettingsURL)
    }
}

/// OS 権限の現在値取得と許可リクエストを抽象化するインターフェース。テストでは差し替える。
public protocol PermissionProviding: Sendable {
    func currentSnapshot(isInputMonitoringRequired: Bool) -> PermissionSnapshot
    func requestCameraAccess() async -> Bool
    @discardableResult
    func requestAccessibilityPrompt() -> Bool
    @discardableResult
    func requestInputMonitoringPrompt() -> Bool
}

/// macOS の AVFoundation / Accessibility / CoreGraphics へ問い合わせる標準実装。
public struct SystemPermissionProvider: PermissionProviding {
    private let cameraChecker: any CameraAuthorizationChecking
    private let eventTapChecker: any EventTapPermissionChecking

    public init(
        cameraChecker: any CameraAuthorizationChecking = AVFoundationCameraAuthorizationChecker(),
        eventTapChecker: any EventTapPermissionChecking = SystemEventTapPermissionChecker()
    ) {
        self.cameraChecker = cameraChecker
        self.eventTapChecker = eventTapChecker
    }

    public func currentSnapshot(isInputMonitoringRequired: Bool) -> PermissionSnapshot {
        let cameraStatus = cameraChecker.currentStatus()
        let eventTapStatus = eventTapChecker.currentStatus()
        return PermissionSnapshot(
            camera: cameraStatus,
            isAccessibilityTrusted: eventTapStatus.isAccessibilityTrusted,
            isInputMonitoringGranted: eventTapStatus.isListenEventAccessGranted,
            isInputMonitoringRequired: isInputMonitoringRequired
        )
    }

    public func requestCameraAccess() async -> Bool {
        await cameraChecker.requestAccess()
    }

    @discardableResult
    public func requestAccessibilityPrompt() -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    public func requestInputMonitoringPrompt() -> Bool {
        CGRequestListenEventAccess()
    }
}

/// 権限の定期監視・即時チェック・許可リクエスト・システム設定ショートカットを統合管理するモニタ。
@MainActor
public final class PermissionMonitor {
    public typealias PeriodicScheduler = @MainActor (
        TimeInterval,
        @escaping @MainActor () -> Void
    ) -> Task<Void, Never>?

    public let activePollInterval: TimeInterval
    public let missingPollInterval: TimeInterval

    public private(set) var isMonitoring = false
    public var onTransition: ((PermissionTransition) -> Void)?

    public var state: PermissionOverallState {
        stateMachine.state
    }

    public var lastSnapshot: PermissionSnapshot {
        stateMachine.lastSnapshot
    }

    public var isInputMonitoringRequired: Bool {
        stateMachine.isInputMonitoringRequired
    }

    private let provider: any PermissionProviding
    private let settingsOpener: any SystemSettingsOpening
    private let scheduler: PeriodicScheduler
    private var stateMachine: PermissionStateMachine
    private var pollTask: Task<Void, Never>?
    private var pollGeneration: UInt64 = 0

    public init(
        provider: any PermissionProviding,
        settingsOpener: any SystemSettingsOpening,
        activePollInterval: TimeInterval = 2.0,
        missingPollInterval: TimeInterval = 1.0,
        scheduler: PeriodicScheduler? = nil
    ) {
        self.provider = provider
        self.settingsOpener = settingsOpener
        self.activePollInterval = max(0, activePollInterval)
        self.missingPollInterval = max(0, missingPollInterval)
        self.scheduler = scheduler ?? Self.defaultPeriodicScheduler
        let initial = provider.currentSnapshot(isInputMonitoringRequired: false)
        self.stateMachine = PermissionStateMachine(initialSnapshot: initial)
    }

    public static func makeSystemDefault(
        activePollInterval: TimeInterval = 2.0,
        missingPollInterval: TimeInterval = 1.0
    ) -> PermissionMonitor {
        PermissionMonitor(
            provider: SystemPermissionProvider(),
            settingsOpener: WorkspaceSystemSettingsOpener(),
            activePollInterval: activePollInterval,
            missingPollInterval: missingPollInterval
        )
    }

    deinit {
        pollTask?.cancel()
    }

    /// 権限変化の定期監視を開始する。
    public func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true
        scheduleNextPoll()
    }

    /// 権限変化の定期監視を停止する。
    public func stopMonitoring() {
        isMonitoring = false
        pollGeneration &+= 1
        pollTask?.cancel()
        pollTask = nil
    }

    /// 現在の OS 権限を再チェックして状態機械を更新する。
    @discardableResult
    public func refreshNow() -> PermissionTransition {
        let snapshot = provider.currentSnapshot(
            isInputMonitoringRequired: stateMachine.isInputMonitoringRequired
        )
        let transition = stateMachine.update(snapshot: snapshot)
        notifyIfMeaningful(transition)
        if isMonitoring {
            rescheduleIfIntervalChanged(previous: transition.previousState, next: transition.state)
        }
        return transition
    }

    /// 指定した権限の許可リクエスト（または拒否済みならシステム設定オープン）を行う。
    @discardableResult
    public func requestPermission(_ kind: AppPermissionKind) async -> PermissionTransition {
        let current = provider.currentSnapshot(
            isInputMonitoringRequired: stateMachine.isInputMonitoringRequired
        )
        switch kind {
        case .camera:
            if current.camera == .notDetermined {
                _ = await provider.requestCameraAccess()
            } else if !current.isCameraAuthorized {
                _ = settingsOpener.openSystemSettings(for: .camera)
            }
        case .accessibility:
            if !current.isAccessibilityTrusted {
                _ = provider.requestAccessibilityPrompt()
                _ = settingsOpener.openSystemSettings(for: .accessibility)
            }
        case .inputMonitoring:
            if !current.isInputMonitoringGranted {
                _ = provider.requestInputMonitoringPrompt()
                _ = settingsOpener.openSystemSettings(for: .inputMonitoring)
            }
        }
        return refreshNow()
    }

    /// システム設定の該当プライバシーペインを直接開く。
    @discardableResult
    public func openSystemSettings(for kind: AppPermissionKind) -> Bool {
        settingsOpener.openSystemSettings(for: kind)
    }

    /// 実行中のイベントタップが無効化／取り消しされたことを即時反映する。
    @discardableResult
    public func reportEventTapRevoked() -> PermissionTransition {
        let snapshot = provider.currentSnapshot(
            isInputMonitoringRequired: stateMachine.isInputMonitoringRequired
        )
        let transition = stateMachine.reportEventTapRevoked(snapshot: snapshot)
        notifyIfMeaningful(transition)
        if isMonitoring {
            rescheduleIfIntervalChanged(previous: transition.previousState, next: transition.state)
        }
        return transition
    }

    /// イベントタップ開始失敗（権限不足／入力監視追加要求／作成失敗）を反映する。
    @discardableResult
    public func reportEventTapStartFailed(_ error: EventTapStartError) -> PermissionTransition {
        let snapshot = provider.currentSnapshot(
            isInputMonitoringRequired: stateMachine.isInputMonitoringRequired
        )
        let transition = stateMachine.reportEventTapStartFailed(error, snapshot: snapshot)
        notifyIfMeaningful(transition)
        if isMonitoring {
            rescheduleIfIntervalChanged(previous: transition.previousState, next: transition.state)
        }
        return transition
    }

    /// イベントタップが正常に起動／復帰したことを記録する。
    @discardableResult
    public func markEventTapStarted() -> PermissionTransition {
        let snapshot = provider.currentSnapshot(
            isInputMonitoringRequired: stateMachine.isInputMonitoringRequired
        )
        let transition = stateMachine.markEventTapStarted(snapshot: snapshot)
        notifyIfMeaningful(transition)
        if isMonitoring {
            rescheduleIfIntervalChanged(previous: transition.previousState, next: transition.state)
        }
        return transition
    }

    /// 復帰試行が失敗したときに再起動案内フラグを更新する。
    @discardableResult
    public func reportRecoveryAttemptFailed(
        requiresRestart: Bool,
        failedPermission: AppPermissionKind? = nil
    ) -> PermissionTransition {
        let transition = stateMachine.reportRecoveryAttemptFailed(
            requiresRestart: requiresRestart,
            failedPermission: failedPermission
        )
        notifyIfMeaningful(transition)
        return transition
    }

    // MARK: - Private Polling

    private func notifyIfMeaningful(_ transition: PermissionTransition) {
        if transition.stateChanged
            || transition.shouldStopActiveFeatures
            || transition.shouldAttemptRecovery
            || transition.didBecomeAllGranted
        {
            onTransition?(transition)
        }
    }

    private func currentPollInterval(for state: PermissionOverallState) -> TimeInterval {
        state.isAllGranted ? activePollInterval : missingPollInterval
    }

    private func rescheduleIfIntervalChanged(
        previous: PermissionOverallState,
        next: PermissionOverallState
    ) {
        if currentPollInterval(for: previous) != currentPollInterval(for: next) {
            scheduleNextPoll()
        }
    }

    private func scheduleNextPoll() {
        pollGeneration &+= 1
        let generation = pollGeneration
        pollTask?.cancel()
        pollTask = nil

        guard isMonitoring else { return }
        let interval = currentPollInterval(for: stateMachine.state)
        guard interval > 0 else { return }

        pollTask = scheduler(interval) { [weak self] in
            guard let self, self.isMonitoring, self.pollGeneration == generation else { return }
            _ = self.refreshNow()
            if self.isMonitoring && self.pollGeneration == generation {
                self.scheduleNextPoll()
            }
        }
    }

    private static func defaultPeriodicScheduler(
        interval: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        Task { @MainActor in
            let nanoseconds = UInt64(max(0, interval) * 1_000_000_000.0)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            action()
        }
    }
}
