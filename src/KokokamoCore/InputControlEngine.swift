import Foundation

/// `CGEventTap`・前面アプリ監視・`InputControlStateMachine` を統合する入力制御エンジン。
///
/// イベントタップのコールバック内で同期的に状態遷移と消費判定を行い、
/// ロック解放後に `onAction` へ通知するため、コールバック内からの再入呼び出しにも対応する。
public final class InputControlEngine: @unchecked Sendable {
    private let eventTap: any EventTapManaging
    private let frontmostAppObserver: any FrontmostApplicationObserving
    private let lock = NSLock()
    private var stateMachine: InputControlStateMachine
    private var actionHandler: (@Sendable (InputControlAction) -> Void)?
    private var suspended: Bool = false

    public var onAction: (@Sendable (InputControlAction) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return actionHandler
        }
        set {
            lock.lock()
            actionHandler = newValue
            lock.unlock()
        }
    }

    public var hotkey: Hotkey {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stateMachine.hotkey
        }
        set {
            lock.lock()
            stateMachine.hotkey = newValue
            lock.unlock()
        }
    }

    public var singleModifierMaxTapDuration: TimeInterval {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stateMachine.singleModifierMaxTapDuration
        }
        set {
            lock.lock()
            stateMachine.singleModifierMaxTapDuration = max(0, newValue)
            lock.unlock()
        }
    }

    public var isCandidateModeActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stateMachine.isCandidateModeActive
    }

    public var isSearchPending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stateMachine.isSearchPending
    }

    public var isRunning: Bool {
        eventTap.isRunning
    }

    /// 設定画面でホットキーを記録中など、グローバルホットキーの発火・消費を一時抑止するフラグ。
    public var isSuspended: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return suspended
        }
        set {
            lock.lock()
            suspended = newValue
            stateMachine.resetPendingModifierState()
            lock.unlock()
        }
    }

    public init(
        configuration: InputControlConfiguration = InputControlConfiguration(),
        eventTap: any EventTapManaging,
        frontmostAppObserver: any FrontmostApplicationObserving
    ) {
        self.stateMachine = InputControlStateMachine(configuration: configuration)
        self.eventTap = eventTap
        self.frontmostAppObserver = frontmostAppObserver
    }

    public static func makeSystemDefault(
        configuration: InputControlConfiguration = InputControlConfiguration()
    ) -> InputControlEngine {
        InputControlEngine(
            configuration: configuration,
            eventTap: CGEventTapManager(),
            frontmostAppObserver: WorkspaceFrontmostApplicationObserver()
        )
    }

    deinit {
        eventTap.stop()
        frontmostAppObserver.stopObserving()
    }

    /// `CGEventTap` と前面アプリ切り替え監視を開始する。
    public func start() throws {
        frontmostAppObserver.startObserving { [weak self] in
            self?.processInputEvent(.frontmostApplicationChanged)
        }
        do {
            try eventTap.start { [weak self] event in
                guard let self else { return .passThrough }
                return self.processInputEvent(event)
            }
        } catch {
            frontmostAppObserver.stopObserving()
            throw error
        }
    }

    /// 監視を停止する。候補表示中であれば自動で閉じ、`.closeCandidates(.explicit)` を通知する。
    public func stop() {
        eventTap.stop()
        frontmostAppObserver.stopObserving()

        let closeAction: InputControlAction?
        let handler: (@Sendable (InputControlAction) -> Void)?
        lock.lock()
        closeAction = stateMachine.closeCandidateMode(reason: .explicit)
        stateMachine.resetHeldKeys()
        handler = actionHandler
        lock.unlock()

        if let closeAction {
            handler?(closeAction)
        }
    }

    /// 候補検索の開始を記録し、検索中のキャンセル操作を `onAction` へ通知できるようにする。
    public func beginPendingSearch() {
        lock.lock()
        stateMachine.beginPendingSearch()
        lock.unlock()
    }

    /// 候補検索の待機状態を、通知せずに解除する。
    public func endPendingSearch() {
        lock.lock()
        stateMachine.endPendingSearch()
        lock.unlock()
    }

    /// 候補表示モードを有効化し、現在ページに表示中のラベルキー割り当てを登録する。
    public func activateCandidateMode(bindings: [CandidateLabelBinding]) {
        lock.lock()
        stateMachine.activateCandidateMode(bindings: bindings)
        lock.unlock()
    }

    /// 候補表示モード中のページ切替に伴い、現在のラベルキー割り当てを更新する。
    public func updateCandidateBindings(_ bindings: [CandidateLabelBinding]) {
        lock.lock()
        stateMachine.updateCandidateBindings(bindings)
        lock.unlock()
    }

    /// 候補表示モードを明示的に閉じる。
    public func closeCandidateMode() {
        let closeAction: InputControlAction?
        let handler: (@Sendable (InputControlAction) -> Void)?
        lock.lock()
        closeAction = stateMachine.closeCandidateMode(reason: .explicit)
        handler = actionHandler
        lock.unlock()

        if let closeAction {
            handler?(closeAction)
        }
    }

    @discardableResult
    private func processInputEvent(_ event: InputEvent) -> EventDisposition {
        let decision: InputEventDecision
        let handler: (@Sendable (InputControlAction) -> Void)?
        lock.lock()
        if suspended {
            switch event {
            case .tapDisabledByTimeout, .tapDisabledByUserInput:
                decision = stateMachine.handle(event)
            default:
                stateMachine.trackHeldKey(event)
                decision = .passThrough
            }
        } else {
            decision = stateMachine.handle(event)
        }
        handler = actionHandler
        lock.unlock()

        if let handler {
            for action in decision.actions {
                handler(action)
            }
        }
        return decision.disposition
    }
}
