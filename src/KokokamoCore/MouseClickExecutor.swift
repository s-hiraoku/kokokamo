import CoreGraphics
import Foundation

/// クリックに使用するマウスボタン種別。
public enum ClickButton: String, Hashable, Codable, Sendable {
    case left
    case right

    public var cgMouseButton: CGMouseButton {
        switch self {
        case .left: return .left
        case .right: return .right
        }
    }

    public var mouseDownEventType: CGEventType {
        switch self {
        case .left: return .leftMouseDown
        case .right: return .rightMouseDown
        }
    }

    public var mouseUpEventType: CGEventType {
        switch self {
        case .left: return .leftMouseUp
        case .right: return .rightMouseUp
        }
    }
}

/// クリック操作の抽象アクション。
///
/// 試作2では左クリック（`.leftClick`）を実行し、将来の修飾キー併用による
/// 右クリック・ダブルクリック・Cmd+クリック等も同じ型で拡張できる。
public struct ClickAction: Hashable, Codable, Sendable {
    public let button: ClickButton
    public let clickCount: Int
    public let modifiers: ModifierFlags

    public init(
        button: ClickButton = .left,
        clickCount: Int = 1,
        modifiers: ModifierFlags = []
    ) {
        self.button = button
        self.clickCount = max(1, clickCount)
        self.modifiers = modifiers.primaryModifiers
    }

    public static let leftClick = ClickAction(button: .left, clickCount: 1)
    public static let doubleLeftClick = ClickAction(button: .left, clickCount: 2)
    public static let rightClick = ClickAction(button: .right, clickCount: 1)
}

/// クリック実行後のマウスカーソル位置ポリシー。
public enum PostClickCursorPolicy: String, Hashable, Codable, Sendable {
    /// クリックした対象要素の位置へカーソルを残す（既定）。
    /// ポップオーバー・ホバー状態・直後のスクロールや微調整が自然に継続できる。
    case stayAtTarget
    /// クリック完了後にクリック前のカーソル位置へ戻す。
    case restorePreviousPosition
}

/// クリック実行リクエスト。
public struct ClickExecutionRequest: Equatable, Sendable {
    public let point: QuartzPoint
    public let action: ClickAction
    public let cursorPolicy: PostClickCursorPolicy

    public init(
        point: QuartzPoint,
        action: ClickAction = .leftClick,
        cursorPolicy: PostClickCursorPolicy = .stayAtTarget
    ) {
        self.point = point
        self.action = action
        self.cursorPolicy = cursorPolicy
    }
}

/// `CGEvent` クリック送信時の失敗理由。
public enum ClickExecutionError: Error, Equatable, Sendable {
    case invalidPoint
    case failedToCreateEvent
}

/// マウスクリック実行の抽象インターフェース。テストではモックに差し替える。
public protocol MouseClickExecuting: Sendable {
    func execute(_ request: ClickExecutionRequest) throws
}

/// CoreGraphics のマウスイベント送出を差し替え可能にする内部ドライバ。
protocol CGMouseEventPosting: Sendable {
    func currentCursorPosition() -> QuartzPoint?
    /// イベントを生成し、送出する処理を返す。生成に失敗した場合は何も送出せず例外を投げる。
    func makeMouseEvent(
        type: CGEventType,
        location: QuartzPoint,
        button: CGMouseButton,
        clickState: Int64,
        modifiers: ModifierFlags
    ) throws -> () -> Void
}

/// 実環境の `CGEvent` 送出実装。
struct CoreGraphicsMouseEventPoster: CGMouseEventPosting {
    /// 自アプリが送出した合成クリックを識別するためのユーザーデータタグ。
    static let syntheticEventUserData: Int64 = 0x4B4F_4B4F

    func currentCursorPosition() -> QuartzPoint? {
        guard let location = CGEvent(source: nil)?.location else { return nil }
        return QuartzPoint(x: Double(location.x), y: Double(location.y))
    }

    func makeMouseEvent(
        type: CGEventType,
        location: QuartzPoint,
        button: CGMouseButton,
        clickState: Int64,
        modifiers: ModifierFlags
    ) throws -> () -> Void {
        let source = CGEventSource(stateID: .hidSystemState)
        let cgPoint = CGPoint(x: location.x, y: location.y)
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: cgPoint,
            mouseButton: button
        ) else {
            throw ClickExecutionError.failedToCreateEvent
        }

        event.setIntegerValueField(.mouseEventClickState, value: clickState)
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
        if !modifiers.isEmpty {
            event.flags = Self.cgEventFlags(from: modifiers)
        }
        return { event.post(tap: .cghidEventTap) }
    }

    static func cgEventFlags(from modifiers: ModifierFlags) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        return flags
    }
}

/// `CGEvent` を用いて指定の Quartz 座標へクリックイベントを送信するエグゼキュータ。
public final class CGEventMouseClickExecutor: MouseClickExecuting, @unchecked Sendable {
    private let poster: any CGMouseEventPosting

    public convenience init() {
        self.init(poster: CoreGraphicsMouseEventPoster())
    }

    init(poster: any CGMouseEventPosting) {
        self.poster = poster
    }

    public func execute(_ request: ClickExecutionRequest) throws {
        guard request.point.x.isFinite, request.point.y.isFinite else {
            throw ClickExecutionError.invalidPoint
        }

        let previousCursor: QuartzPoint?
        switch request.cursorPolicy {
        case .stayAtTarget:
            previousCursor = nil
        case .restorePreviousPosition:
            previousCursor = poster.currentCursorPosition()
        }

        let action = request.action
        let button = action.button.cgMouseButton
        let downType = action.button.mouseDownEventType
        let upType = action.button.mouseUpEventType

        // ボタンが押されたまま残らないよう、全イベントの生成に成功してから送出する。
        var posts: [() -> Void] = []
        for clickIndex in 1...action.clickCount {
            let clickState = Int64(clickIndex)
            for type in [downType, upType] {
                posts.append(try poster.makeMouseEvent(
                    type: type,
                    location: request.point,
                    button: button,
                    clickState: clickState,
                    modifiers: action.modifiers
                ))
            }
        }

        if request.cursorPolicy == .restorePreviousPosition,
           let previousCursor,
           previousCursor.x.isFinite,
           previousCursor.y.isFinite {
            posts.append(try poster.makeMouseEvent(
                type: .mouseMoved,
                location: previousCursor,
                button: .left,
                clickState: 0,
                modifiers: []
            ))
        }

        for post in posts {
            post()
        }
    }
}
