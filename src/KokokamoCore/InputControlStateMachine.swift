import Foundation

/// 入力制御ステートマシンへ渡すイベント種別。
public enum MouseInteractionKind: Equatable, Sendable {
    case leftDown
    case rightDown
    case otherDown
    case scrollWheel
}

/// `CGEventTap` や `NSWorkspace` から入力制御ステートマシンへ供給する正規化イベント。
public enum InputEvent: Equatable, Sendable {
    case keyDown(
        keyCode: PhysicalKeyCode,
        modifiers: ModifierFlags,
        isAutoRepeat: Bool = false,
        timestamp: TimeInterval
    )
    case keyUp(
        keyCode: PhysicalKeyCode,
        modifiers: ModifierFlags,
        timestamp: TimeInterval
    )
    case flagsChanged(
        keyCode: PhysicalKeyCode,
        modifiers: ModifierFlags,
        deviceFlags: UInt64 = 0,
        timestamp: TimeInterval
    )
    case mouseInteraction(
        kind: MouseInteractionKind,
        timestamp: TimeInterval
    )
    case frontmostApplicationChanged
    case tapDisabledByTimeout
    case tapDisabledByUserInput
}

/// `CGEventTap` コールバックでのイベント取り扱い結果。
public enum EventDisposition: Equatable, Sendable {
    /// 前面アプリへそのままイベントを通す。
    case passThrough
    /// イベントを消費し（`nil` を返し）、前面アプリへ渡さない。
    case consume
}

/// 候補ページ切替方向。
public enum PageSwitchDirection: Equatable, Sendable {
    case next
    case previous
}

/// 候補表示モードが閉じた理由。
public enum CandidateCloseReason: Equatable, Sendable {
    case hotkey
    case escapeKey
    case unassignedKey
    case mouseInteraction
    case frontmostApplicationChanged
    case eventTapDisabled
    case explicit
}

/// 入力制御ステートマシンが上位層へ通知するアクション。
public enum InputControlAction: Equatable, Sendable {
    /// 非アクティブ時にホットキーが発火し、候補表示の開始を要求する。
    case toggleOpenRequested
    /// 候補表示中に割り当て済みラベルキーが押され、候補が選択された（候補表示は自動で閉じる）。
    case selectCandidate(CandidateLabelBinding)
    /// 候補表示中に `Tab` / `Shift+Tab` でページ切替が要求された。
    case switchPage(PageSwitchDirection)
    /// 候補表示を閉じた。
    case closeCandidates(CandidateCloseReason)
    /// OS タイムアウト無効化（`tapDisabledByTimeout`）から自動復旧した。
    case tapRecoveredFromTimeout
    /// 権限取消またはユーザー操作（`tapDisabledByUserInput` 等）でイベントタップが無効化された。
    case tapPermissionRevoked
}

/// 1 イベント処理の結果。
public struct InputEventDecision: Equatable, Sendable {
    public let disposition: EventDisposition
    public let actions: [InputControlAction]

    public init(disposition: EventDisposition, actions: [InputControlAction] = []) {
        self.disposition = disposition
        self.actions = actions
    }

    public static let passThrough = InputEventDecision(disposition: .passThrough)
    public static let consume = InputEventDecision(disposition: .consume)
}

/// 入力制御エンジンの設定。
public struct InputControlConfiguration: Equatable, Sendable {
    public var hotkey: Hotkey
    /// 単押し修飾キーを有効なタップとみなす最大押下時間（秒）。デフォルト 400ms。
    public var singleModifierMaxTapDuration: TimeInterval

    public init(
        hotkey: Hotkey = .default,
        singleModifierMaxTapDuration: TimeInterval = 0.4
    ) {
        self.hotkey = hotkey
        self.singleModifierMaxTapDuration = max(0, singleModifierMaxTapDuration)
    }
}

/// ホットキー検知と候補表示中のキー入力制御を担う純粋ステートマシン。
public struct InputControlStateMachine: Sendable {
    private struct PendingSingleModifierTap: Equatable, Sendable {
        let modifier: ModifierKey
        let pressedAt: TimeInterval
        var invalidated: Bool
        var consumedPress: Bool
    }

    public var hotkey: Hotkey {
        didSet {
            if hotkey != oldValue {
                pendingSingleModifierTap = nil
                consumedModifierKeyCode = nil
            }
        }
    }

    public var singleModifierMaxTapDuration: TimeInterval

    public private(set) var isCandidateModeActive: Bool = false
    public private(set) var activeBindingsByKeyCode: [PhysicalKeyCode: CandidateLabelBinding] = [:]
    /// 候補の非同期検索中か。この間もキャンセル操作を検知し、古い候補が後から表示されるのを防ぐ。
    public private(set) var isSearchPending: Bool = false

    private var pressedModifierKeys: Set<ModifierKey> = []
    /// 押下中の通常キー。押下順によらず、通常キーと重なる単押し修飾キータップを不成立にする。
    private var heldKeyCodes: Set<PhysicalKeyCode> = []
    private var pendingSingleModifierTap: PendingSingleModifierTap?
    /// `keyDown` を消費した物理キー集合。対応するオートリピートや `keyUp` が前面アプリへ漏れるのを防ぐ。
    private var consumedKeyDownCodes: Set<PhysicalKeyCode> = []
    /// 候補表示中に `flagsChanged` 押下を消費した修飾キー。対になる離上イベントも消費して修飾キー固着を防ぐ。
    private var consumedModifierKeyCode: PhysicalKeyCode?

    public init(configuration: InputControlConfiguration = InputControlConfiguration()) {
        self.hotkey = configuration.hotkey
        self.singleModifierMaxTapDuration = configuration.singleModifierMaxTapDuration
    }

    /// 候補表示モードを開始し、現在のページに割り当てられたラベルキーを登録する。
    public mutating func activateCandidateMode(bindings: [CandidateLabelBinding]) {
        // 検索中に始まったホットキー再押しは、検索完了が押下と離上の間に入っても取消として成立させる。
        if !isSearchPending {
            pendingSingleModifierTap = nil
            consumedModifierKeyCode = nil
        }
        isSearchPending = false
        isCandidateModeActive = true
        activeBindingsByKeyCode = Self.indexBindings(bindings)
    }

    /// 候補表示モード中のページ切替等で、現在のラベルキー割り当てを更新する。
    public mutating func updateCandidateBindings(_ bindings: [CandidateLabelBinding]) {
        guard isCandidateModeActive else { return }
        activeBindingsByKeyCode = Self.indexBindings(bindings)
    }

    /// 候補検索の開始を記録する。
    public mutating func beginPendingSearch() {
        isSearchPending = true
    }

    /// 候補検索の待機状態を、通知せずに解除する。
    public mutating func endPendingSearch() {
        isSearchPending = false
    }

    /// 候補表示モード（検索中を含む）を明示的に閉じる。
    @discardableResult
    public mutating func closeCandidateMode(
        reason: CandidateCloseReason = .explicit
    ) -> InputControlAction? {
        guard isCandidateModeActive || isSearchPending else { return nil }
        isSearchPending = false
        isCandidateModeActive = false
        activeBindingsByKeyCode = [:]
        pendingSingleModifierTap = nil
        consumedModifierKeyCode = nil
        return .closeCandidates(reason)
    }

    /// 監視停止中は `keyUp` を受け取れないため、追跡中の通常キー押下状態を破棄する。
    mutating func resetHeldKeys() {
        heldKeyCodes = []
    }

    /// 設定画面でのホットキー記録中など、一時的なイベント処理停止時に進行中の修飾タップ状態をクリアする。
    mutating func resetPendingModifierState() {
        pendingSingleModifierTap = nil
        consumedModifierKeyCode = nil
        pressedModifierKeys = []
    }

    /// イベント処理の一時停止中も、通常キーの押下・離上だけは追跡する。
    mutating func trackHeldKey(_ event: InputEvent) {
        switch event {
        case let .keyDown(keyCode, _, _, _):
            heldKeyCodes.insert(keyCode)
        case let .keyUp(keyCode, _, _):
            heldKeyCodes.remove(keyCode)
        default:
            break
        }
    }

    /// 単一イベントを処理し、イベント消費有無と上位アクションを返す。
    public mutating func handle(_ event: InputEvent) -> InputEventDecision {
        switch event {
        case let .flagsChanged(keyCode, modifiers, deviceFlags, timestamp):
            return handleFlagsChanged(
                keyCode: keyCode,
                modifiers: modifiers,
                deviceFlags: deviceFlags,
                timestamp: timestamp
            )

        case let .keyDown(keyCode, modifiers, isAutoRepeat, _):
            return handleKeyDown(
                keyCode: keyCode,
                modifiers: modifiers,
                isAutoRepeat: isAutoRepeat
            )

        case let .keyUp(keyCode, _, _):
            return handleKeyUp(keyCode: keyCode)

        case .mouseInteraction:
            return handleMouseInteraction()

        case .frontmostApplicationChanged:
            return handleFrontmostApplicationChanged()

        case .tapDisabledByTimeout:
            return handleTapDisabledByTimeout()

        case .tapDisabledByUserInput:
            return handleTapDisabledByUserInput()
        }
    }

    // MARK: - Event Handlers

    private mutating func handleFlagsChanged(
        keyCode: PhysicalKeyCode,
        modifiers: ModifierFlags,
        deviceFlags: UInt64,
        timestamp: TimeInterval
    ) -> InputEventDecision {
        let maskedDeviceFlags = deviceFlags & ModifierKey.allDeviceFlagMasks
        let changedModifier = ModifierKey(keyCode: keyCode)

        let isKeyDown: Bool
        if let changedModifier {
            isKeyDown = resolveModifierKeyIsDown(
                changedModifier,
                modifiers: modifiers,
                deviceFlags: maskedDeviceFlags
            )
            updatePressedModifierKeys(
                changedModifier: changedModifier,
                isDown: isKeyDown,
                modifiers: modifiers,
                deviceFlags: maskedDeviceFlags
            )
        } else {
            isKeyDown = false
            syncPressedModifierKeysWithoutTarget(
                modifiers: modifiers,
                deviceFlags: maskedDeviceFlags
            )
        }

        guard case let .singleModifier(targetModifier) = hotkey else {
            // 単押し修飾キー以外が設定されている場合は修飾キーイベントをそのまま通す。
            return .passThrough
        }

        // 対象外の修飾キー（例: CapsLock / Fn / 別修飾キー）が変化した場合は保留中タップを無効化する。
        guard let changedModifier, changedModifier == targetModifier else {
            if pendingSingleModifierTap != nil {
                pendingSingleModifierTap?.invalidated = true
            }
            return .passThrough
        }

        if isKeyDown {
            // 他の修飾キーも通常キーも押されていない純粋な単押しのみ候補にする。
            let otherPrimaryModifiers = modifiers.primaryModifiers.subtracting(targetModifier.modifierFlag)
            let otherDeviceFlags = maskedDeviceFlags & ~targetModifier.deviceFlagMask
            let otherTrackedModifiers = pressedModifierKeys.subtracting([targetModifier])

            if otherPrimaryModifiers.isEmpty && otherDeviceFlags == 0 && otherTrackedModifiers.isEmpty && heldKeyCodes.isEmpty {
                let shouldConsume = isCandidateModeActive
                pendingSingleModifierTap = PendingSingleModifierTap(
                    modifier: targetModifier,
                    pressedAt: timestamp,
                    invalidated: false,
                    consumedPress: shouldConsume
                )
                if shouldConsume {
                    consumedModifierKeyCode = targetModifier.keyCode
                    return .consume
                }
            } else {
                pendingSingleModifierTap = nil
            }
            return .passThrough
        }

        // 対象修飾キーの離上（keyUp 相当）
        let pending = pendingSingleModifierTap
        pendingSingleModifierTap = nil

        let shouldConsumeRelease: Bool
        if consumedModifierKeyCode == targetModifier.keyCode {
            consumedModifierKeyCode = nil
            shouldConsumeRelease = true
        } else {
            shouldConsumeRelease = false
        }

        guard let pending,
              pending.modifier == targetModifier,
              !pending.invalidated else {
            return InputEventDecision(disposition: shouldConsumeRelease ? .consume : .passThrough)
        }

        let elapsed = timestamp - pending.pressedAt
        guard elapsed >= 0 && elapsed <= singleModifierMaxTapDuration else {
            return InputEventDecision(disposition: shouldConsumeRelease ? .consume : .passThrough)
        }

        // ホットキー発火
        if isCandidateModeActive {
            isCandidateModeActive = false
            activeBindingsByKeyCode = [:]
            // 押下を前面アプリへ通した場合は離上も通し、修飾キーの固着を防ぐ。
            return InputEventDecision(
                disposition: shouldConsumeRelease ? .consume : .passThrough,
                actions: [.closeCandidates(.hotkey)]
            )
        } else {
            return InputEventDecision(
                disposition: shouldConsumeRelease ? .consume : .passThrough,
                actions: [.toggleOpenRequested]
            )
        }
    }

    private mutating func handleKeyDown(
        keyCode: PhysicalKeyCode,
        modifiers: ModifierFlags,
        isAutoRepeat: Bool
    ) -> InputEventDecision {
        heldKeyCodes.insert(keyCode)

        // いかなる通常キーの押下でも、保留中の単押し修飾キータップはショートカット併用とみなし無効化する。
        if pendingSingleModifierTap != nil {
            pendingSingleModifierTap?.invalidated = true
        }

        // すでに keyDown を消費しているキーのオートリピートは前面アプリへ漏らさず消費する。
        if isAutoRepeat && consumedKeyDownCodes.contains(keyCode) {
            return .consume
        }

        if !isAutoRepeat {
            consumedKeyDownCodes.remove(keyCode)
        }

        let primaryModifiers = modifiers.primaryModifiers

        // 1. 組み合わせキー／単体ファンクションキーのホットキー判定（非アクティブ／アクティブ共通）
        if matchesKeyDownHotkey(keyCode: keyCode, primaryModifiers: primaryModifiers) {
            consumedKeyDownCodes.insert(keyCode)
            if isAutoRepeat {
                return .consume
            }
            if isCandidateModeActive {
                isCandidateModeActive = false
                activeBindingsByKeyCode = [:]
                return InputEventDecision(
                    disposition: .consume,
                    actions: [.closeCandidates(.hotkey)]
                )
            } else {
                return InputEventDecision(
                    disposition: .consume,
                    actions: [.toggleOpenRequested]
                )
            }
        }

        // 検索中の Esc は消費して取り消し、その他のキーは通常タイピングとして通しつつ取り消す。
        if isSearchPending {
            isSearchPending = false
            if keyCode == .escape && primaryModifiers.isEmpty {
                consumedKeyDownCodes.insert(keyCode)
                return InputEventDecision(
                    disposition: .consume,
                    actions: [.closeCandidates(.escapeKey)]
                )
            }
            return InputEventDecision(
                disposition: .passThrough,
                actions: [.closeCandidates(.unassignedKey)]
            )
        }

        // 非アクティブ時はホットキー以外の通常キーをすべて通す。
        guard isCandidateModeActive else {
            return .passThrough
        }

        // 2. Esc → 候補表示を閉じる（修飾キーなし）
        if keyCode == .escape && primaryModifiers.isEmpty {
            consumedKeyDownCodes.insert(keyCode)
            isCandidateModeActive = false
            activeBindingsByKeyCode = [:]
            return InputEventDecision(
                disposition: .consume,
                actions: [.closeCandidates(.escapeKey)]
            )
        }

        // 3. Tab / Shift+Tab → 次／前の候補グループへ切替
        if keyCode == .tab && primaryModifiers.isEmpty {
            consumedKeyDownCodes.insert(keyCode)
            return InputEventDecision(
                disposition: .consume,
                actions: isAutoRepeat ? [] : [.switchPage(.next)]
            )
        }

        if keyCode == .tab && primaryModifiers == [.shift] {
            consumedKeyDownCodes.insert(keyCode)
            return InputEventDecision(
                disposition: .consume,
                actions: isAutoRepeat ? [] : [.switchPage(.previous)]
            )
        }

        // 4. 現在のラベルに割り当てられている物理キー（修飾キーなし・IME 非依存）
        if primaryModifiers.isEmpty, let binding = activeBindingsByKeyCode[keyCode] {
            // 候補表示前から押し続けているキーのオートリピートは選択とみなさず、前面アプリへ通す。
            if isAutoRepeat {
                return .passThrough
            }
            consumedKeyDownCodes.insert(keyCode)
            isCandidateModeActive = false
            activeBindingsByKeyCode = [:]
            return InputEventDecision(
                disposition: .consume,
                actions: [.selectCandidate(binding)]
            )
        }

        // 5. ラベル未割当の通常キー（または Cmd+F 等の修飾併用ショートカット）
        //    通常タイピング開始とみなし、候補表示を閉じてイベントはそのまま前面アプリへ通す。
        isCandidateModeActive = false
        activeBindingsByKeyCode = [:]
        // 修飾キーを保持したまま通常キーへ抜けた場合は、その後の離上も前面アプリへ渡す。
        consumedModifierKeyCode = nil
        return InputEventDecision(
            disposition: .passThrough,
            actions: [.closeCandidates(.unassignedKey)]
        )
    }

    private mutating func handleKeyUp(keyCode: PhysicalKeyCode) -> InputEventDecision {
        heldKeyCodes.remove(keyCode)
        if consumedKeyDownCodes.remove(keyCode) != nil {
            return .consume
        }
        return .passThrough
    }

    private mutating func handleMouseInteraction() -> InputEventDecision {
        // Option+Click / Option+Scroll 等で単押し修飾キーが誤発火しないよう無効化する。
        if pendingSingleModifierTap != nil {
            pendingSingleModifierTap?.invalidated = true
        }
        guard isCandidateModeActive || isSearchPending else {
            return .passThrough
        }
        isSearchPending = false
        isCandidateModeActive = false
        activeBindingsByKeyCode = [:]
        consumedModifierKeyCode = nil
        return InputEventDecision(
            disposition: .passThrough,
            actions: [.closeCandidates(.mouseInteraction)]
        )
    }

    private mutating func handleFrontmostApplicationChanged() -> InputEventDecision {
        pendingSingleModifierTap = nil
        consumedModifierKeyCode = nil
        guard isCandidateModeActive || isSearchPending else {
            return .passThrough
        }
        isSearchPending = false
        isCandidateModeActive = false
        activeBindingsByKeyCode = [:]
        return InputEventDecision(
            disposition: .passThrough,
            actions: [.closeCandidates(.frontmostApplicationChanged)]
        )
    }

    private mutating func handleTapDisabledByTimeout() -> InputEventDecision {
        // タイムアウト中に取りこぼしたキー状態をクリアして固着を防ぐ。
        pendingSingleModifierTap = nil
        consumedKeyDownCodes = []
        heldKeyCodes = []
        consumedModifierKeyCode = nil
        pressedModifierKeys = []
        return InputEventDecision(
            disposition: .passThrough,
            actions: [.tapRecoveredFromTimeout]
        )
    }

    private mutating func handleTapDisabledByUserInput() -> InputEventDecision {
        pendingSingleModifierTap = nil
        consumedKeyDownCodes = []
        heldKeyCodes = []
        consumedModifierKeyCode = nil
        pressedModifierKeys = []
        var actions: [InputControlAction] = []
        if isCandidateModeActive || isSearchPending {
            isSearchPending = false
            isCandidateModeActive = false
            activeBindingsByKeyCode = [:]
            actions.append(.closeCandidates(.eventTapDisabled))
        }
        actions.append(.tapPermissionRevoked)
        return InputEventDecision(disposition: .passThrough, actions: actions)
    }

    // MARK: - Helpers

    private func matchesKeyDownHotkey(
        keyCode: PhysicalKeyCode,
        primaryModifiers: ModifierFlags
    ) -> Bool {
        switch hotkey {
        case .singleModifier:
            return false
        case let .keyCombination(combination):
            guard combination.isValid else { return false }
            return keyCode == combination.keyCode && primaryModifiers == combination.modifiers
        case let .functionKey(functionKey):
            return keyCode == functionKey.keyCode && primaryModifiers.isEmpty
        }
    }

    private func resolveModifierKeyIsDown(
        _ modifier: ModifierKey,
        modifiers: ModifierFlags,
        deviceFlags: UInt64
    ) -> Bool {
        if (deviceFlags & modifier.familyDeviceFlagMask) != 0 {
            return (deviceFlags & modifier.deviceFlagMask) != 0
        }
        guard modifiers.contains(modifier.modifierFlag) else {
            return false
        }
        // デバイス依存ビットがない環境で左右両方が押下中だった場合は、今回変化した側の離上とみなす。
        if pressedModifierKeys.contains(modifier) && pressedModifierKeys.contains(modifier.oppositeSide) {
            return false
        }
        return true
    }

    private mutating func updatePressedModifierKeys(
        changedModifier: ModifierKey,
        isDown: Bool,
        modifiers: ModifierFlags,
        deviceFlags: UInt64
    ) {
        if isDown {
            pressedModifierKeys.insert(changedModifier)
        } else {
            pressedModifierKeys.remove(changedModifier)
        }
        syncPressedModifierKeysWithoutTarget(modifiers: modifiers, deviceFlags: deviceFlags)
    }

    private mutating func syncPressedModifierKeysWithoutTarget(
        modifiers: ModifierFlags,
        deviceFlags: UInt64
    ) {
        let families: [(ModifierFlags, ModifierKey, ModifierKey)] = [
            (.option, .leftOption, .rightOption),
            (.command, .leftCommand, .rightCommand),
            (.control, .leftControl, .rightControl),
            (.shift, .leftShift, .rightShift),
        ]

        for (flag, left, right) in families {
            if !modifiers.contains(flag) {
                pressedModifierKeys.remove(left)
                pressedModifierKeys.remove(right)
            } else if (deviceFlags & (left.deviceFlagMask | right.deviceFlagMask)) != 0 {
                if (deviceFlags & left.deviceFlagMask) != 0 {
                    pressedModifierKeys.insert(left)
                } else {
                    pressedModifierKeys.remove(left)
                }
                if (deviceFlags & right.deviceFlagMask) != 0 {
                    pressedModifierKeys.insert(right)
                } else {
                    pressedModifierKeys.remove(right)
                }
            }
        }
    }

    private static func indexBindings(
        _ bindings: [CandidateLabelBinding]
    ) -> [PhysicalKeyCode: CandidateLabelBinding] {
        var indexed: [PhysicalKeyCode: CandidateLabelBinding] = [:]
        indexed.reserveCapacity(bindings.count)
        for binding in bindings where !binding.keyCode.isReservedLabelKey {
            if indexed[binding.keyCode] == nil {
                indexed[binding.keyCode] = binding
            }
        }
        return indexed
    }
}
