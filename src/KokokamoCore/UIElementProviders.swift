import Foundation

/// 遅延評価可能なアクセシビリティツリーのノード。テストではモックへ差し替える。
public protocol AccessibilityNode: Sendable {
    /// 探索・枝刈り・フィルタに必要な基本属性を取得する。
    func readAttributes() -> AccessibilityNodeSnapshot
    /// 候補として残った要素のアクション一覧を取得する（不要な IPC を避けるため遅延取得）。
    func readActions() -> Set<String>
    /// 子ノード一覧を取得する（枝刈りや深さ制限を通過した場合のみ呼ばれる）。
    func children() -> [any AccessibilityNode]
}

/// 画面上の可視ウィンドウ一覧の取得元。テストでは合成ウィンドウ一覧へ差し替える。
public protocol WindowListProviding: Sendable {
    /// 画面上の可視ウィンドウを前面順（Zオーダー昇順：インデックス 0 が最前面）で返す。
    func visibleWindows() -> [WindowInfo]
}

/// 指定プロセスのウィンドウに対するアクセシビリティツリー取得元。テストでは差し替える。
public protocol AccessibilityTreeProviding: Sendable {
    /// 指定 PID に属する対象ウィンドウ群の探索ルートノードをウィンドウ ID ごとに返す。
    /// - Parameters:
    ///   - targetWindows: ルートを返す対象ウィンドウ。
    ///   - ownerWindows: 同一 PID の全可視ウィンドウ（対象外を含む、前面順）。対応付けに使う。
    ///   - shouldStop: 時間・ノード数の上限到達やキャンセルで真になる。IPC の前に確認する。
    func rootNodesByWindowID(
        ownerPID: Int32,
        targetWindows: [WindowInfo],
        ownerWindows: [WindowInfo],
        searchBounds: QuartzRect,
        shouldStop: () -> Bool
    ) -> [UInt32: [any AccessibilityNode]]
}

/// 経過時間計測用の単調増加クロック。テストでは決定論的なクロックへ差し替える。
public protocol MonotonicClock: Sendable {
    func now() -> TimeInterval
}

/// システム稼働時間を使う標準の単調増加クロック。
public struct SystemMonotonicClock: MonotonicClock {
    public init() {}

    public func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}
