import Foundation

/// 画面上に表示されているウィンドウ1件の情報（CGWindowList 由来）。
public struct WindowInfo: Hashable, Sendable {
    public let windowID: UInt32
    public let ownerPID: Int32
    public let ownerName: String?
    public let title: String?
    public let bounds: QuartzRect
    public let layer: Int
    public let alpha: Double
    public let isOnscreen: Bool

    public init(
        windowID: UInt32,
        ownerPID: Int32,
        ownerName: String? = nil,
        title: String? = nil,
        bounds: QuartzRect,
        layer: Int = 0,
        alpha: Double = 1.0,
        isOnscreen: Bool = true
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.title = title
        self.bounds = bounds
        self.layer = layer
        self.alpha = alpha
        self.isOnscreen = isOnscreen
    }
}

/// アクセシビリティノード1件の属性スナップショット。
public struct AccessibilityNodeSnapshot: Hashable, Sendable {
    public let role: String
    public let subrole: String?
    public let title: String?
    public let label: String?
    public let frame: QuartzRect?
    /// `nil` は `AXEnabled` 属性を持たない要素（有効扱い）。`false` のみ無効とみなす。
    public let isEnabled: Bool?
    public let isHidden: Bool?

    public init(
        role: String,
        subrole: String? = nil,
        title: String? = nil,
        label: String? = nil,
        frame: QuartzRect? = nil,
        isEnabled: Bool? = nil,
        isHidden: Bool? = nil
    ) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.frame = frame
        self.isEnabled = isEnabled
        self.isHidden = isHidden
    }
}

/// 探索結果として返される押下・フォーカス可能な UI 要素候補。
public struct UIElementCandidate: Hashable, Sendable {
    public let role: String
    public let subrole: String?
    public let title: String?
    public let label: String?
    public let frame: QuartzRect
    public let windowID: UInt32
    public let ownerPID: Int32
    /// 可視ウィンドウ一覧での Z オーダー（0 が最前面）。
    public let windowZIndex: Int
    public let actions: Set<String>
    /// 推定視線位置から要素中心までの距離（ポイント）。
    public let distanceFromGaze: Double

    public var center: QuartzPoint { frame.center }

    public init(
        role: String,
        subrole: String? = nil,
        title: String? = nil,
        label: String? = nil,
        frame: QuartzRect,
        windowID: UInt32,
        ownerPID: Int32,
        windowZIndex: Int,
        actions: Set<String> = [],
        distanceFromGaze: Double
    ) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.frame = frame
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.windowZIndex = windowZIndex
        self.actions = actions
        self.distanceFromGaze = distanceFromGaze
    }
}

/// 対象ロール・除外ロール・押下系アクションの標準定義。
public enum UIElementRolePolicy {
    /// 押下・フォーカス対象として拾う主要ロール。
    public static let defaultTargetRoles: Set<String> = [
        "AXButton",
        "AXLink",
        "AXCheckBox",
        "AXRadioButton",
        "AXTab",
        "AXMenuItem",
        "AXMenuBarItem",
        "AXPopUpButton",
        "AXMenuButton",
        "AXTextField",
        "AXTextArea",
        "AXSearchField",
        "AXComboBox",
        "AXDisclosureTriangle",
    ]

    /// スライダーやスクロールバーなど、子要素も含めて探索対象外にするロール。
    public static let defaultExcludedSubtreeRoles: Set<String> = [
        "AXSlider",
        "AXScrollBar",
        "AXSplitter",
        "AXValueIndicator",
        "AXGrowArea",
    ]

    /// 親子重複時に優先する「押せる」ロール群。
    public static let pressableRoles: Set<String> = [
        "AXButton",
        "AXLink",
        "AXCheckBox",
        "AXRadioButton",
        "AXTab",
        "AXMenuItem",
        "AXMenuBarItem",
        "AXPopUpButton",
        "AXMenuButton",
        "AXDisclosureTriangle",
    ]

    /// 要素が押下・実行アクションを持つとみなす AXAction 名。
    public static let pressableActionNames: Set<String> = [
        "AXPress",
        "AXConfirm",
        "AXShowMenu",
        "AXOpen",
        "AXPick",
    ]
}

/// 要素サイズの上下限フィルタ設定。
public struct ElementSizeLimits: Equatable, Sendable {
    public var minWidth: Double
    public var minHeight: Double
    public var maxWidth: Double
    public var maxHeight: Double
    public var maxArea: Double
    /// 所属ウィンドウ面積に対する許容上限比率（ウィンドウ全体の背景コンテナ等を除外する）。
    public var maxWindowCoverageRatio: Double

    public init(
        minWidth: Double = 8.0,
        minHeight: Double = 8.0,
        maxWidth: Double = 1600.0,
        maxHeight: Double = 800.0,
        maxArea: Double = 300_000.0,
        maxWindowCoverageRatio: Double = 0.7
    ) {
        self.minWidth = minWidth
        self.minHeight = minHeight
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.maxArea = maxArea
        self.maxWindowCoverageRatio = maxWindowCoverageRatio
    }
}

/// UI 要素探索エンジンの設定。
public struct UIElementSearchConfiguration: Equatable, Sendable {
    public var targetRoles: Set<String>
    public var excludedSubtreeRoles: Set<String>
    public var sizeLimits: ElementSizeLimits
    /// 上位ウィンドウに隠されずに見えている必要がある最小面積比（0.5 = 大部分が隠れていない）。
    public var minVisibleAreaRatio: Double
    /// 同一位置の重なりとみなす IoU しきい値。
    public var samePositionIoUThreshold: Double
    /// 同一位置の重なりとみなす中心間距離しきい値（ポイント）。
    public var samePositionCenterDistanceThreshold: Double
    /// 初期検索半径を決めるディスプレイ短辺比率（目安: 1/3）。
    public var initialRadiusShortSideRatio: Double
    /// ディスプレイ一覧が空の場合に使うフォールバック初期半径。
    public var fallbackInitialRadius: Double
    /// この件数未満しか候補が取れない場合、段階的に検索範囲を広げる。
    public var minimumCandidateCount: Int
    /// 初期半径に対する段階的拡張倍率（先頭は 1.0 を想定）。
    public var expansionMultipliers: [Double]
    /// 段階拡張しても候補が少ないとき、対象ディスプレイ全体まで広げるか。
    public var expandToFullDisplay: Bool
    /// ツリー探索の深さ上限。
    public var maxDepth: Int
    /// 1 回の探索で訪問する最大ノード数。
    public var maxVisitedNodes: Int
    /// 1 回の探索の時間上限（秒）。超過時は取得済み候補のみ返す。
    public var timeBudget: TimeInterval
    /// 実 AXUIElement 問い合わせの個別 IPC タイムアウト（秒）。
    public var axMessagingTimeout: TimeInterval
    /// 可視・遮蔽ウィンドウとみなす最小 alpha。
    public var minOccludingAlpha: Double
    /// 探索・遮蔽対象とする最小ウィンドウレイヤー（壁紙など負レイヤーを除外）。
    public var minWindowLayer: Int
    /// 探索・遮蔽対象とする最大ウィンドウレイヤー（ポップアップメニューまでを含める）。
    public var maxWindowLayer: Int

    public init(
        targetRoles: Set<String> = UIElementRolePolicy.defaultTargetRoles,
        excludedSubtreeRoles: Set<String> = UIElementRolePolicy.defaultExcludedSubtreeRoles,
        sizeLimits: ElementSizeLimits = ElementSizeLimits(),
        minVisibleAreaRatio: Double = 0.5,
        samePositionIoUThreshold: Double = 0.7,
        samePositionCenterDistanceThreshold: Double = 6.0,
        initialRadiusShortSideRatio: Double = 1.0 / 3.0,
        fallbackInitialRadius: Double = 300.0,
        minimumCandidateCount: Int = 3,
        expansionMultipliers: [Double] = [1.0, 1.5, 2.25],
        expandToFullDisplay: Bool = true,
        maxDepth: Int = 12,
        maxVisitedNodes: Int = 1_500,
        timeBudget: TimeInterval = 0.10,
        axMessagingTimeout: TimeInterval = 0.05,
        minOccludingAlpha: Double = 0.01,
        minWindowLayer: Int = 0,
        maxWindowLayer: Int = 101
    ) {
        self.targetRoles = targetRoles
        self.excludedSubtreeRoles = excludedSubtreeRoles
        self.sizeLimits = sizeLimits
        self.minVisibleAreaRatio = minVisibleAreaRatio
        self.samePositionIoUThreshold = samePositionIoUThreshold
        self.samePositionCenterDistanceThreshold = samePositionCenterDistanceThreshold
        self.initialRadiusShortSideRatio = initialRadiusShortSideRatio
        self.fallbackInitialRadius = fallbackInitialRadius
        self.minimumCandidateCount = minimumCandidateCount
        self.expansionMultipliers = expansionMultipliers
        self.expandToFullDisplay = expandToFullDisplay
        self.maxDepth = maxDepth
        self.maxVisitedNodes = maxVisitedNodes
        self.timeBudget = timeBudget
        self.axMessagingTimeout = axMessagingTimeout
        self.minOccludingAlpha = minOccludingAlpha
        self.minWindowLayer = minWindowLayer
        self.maxWindowLayer = maxWindowLayer
    }
}

/// UI 要素探索のリクエスト。
public struct UIElementSearchRequest: Equatable, Sendable {
    public var gazePoint: QuartzPoint
    public var displays: [DisplayInfo]
    /// 明示指定の初期検索半径（設定値）。未指定時は画面短辺の 1/3 × `searchRadiusScale` を使用。
    public var overrideInitialRadius: Double?
    /// 画面短辺 1/3 相当の基準半径に対する倍率（デフォルト: 1.0）。
    public var searchRadiusScale: Double
    /// キャリブレーション検証誤差に基づく安全側の半径下限。
    public var validationErrorMargin: Double?
    /// 除外するウィンドウ ID（自身のオーバーレイウィンドウ等）。
    public var excludedWindowIDs: Set<UInt32>
    /// 除外するプロセス ID（必要に応じて自身プロセス全体を除外）。
    public var excludedOwnerPIDs: Set<Int32>

    public init(
        gazePoint: QuartzPoint,
        displays: [DisplayInfo],
        overrideInitialRadius: Double? = nil,
        searchRadiusScale: Double = AppSettings.defaultSearchRadiusScale,
        validationErrorMargin: Double? = nil,
        excludedWindowIDs: Set<UInt32> = [],
        excludedOwnerPIDs: Set<Int32> = []
    ) {
        self.gazePoint = gazePoint
        self.displays = displays
        self.overrideInitialRadius = overrideInitialRadius
        self.searchRadiusScale = searchRadiusScale
        self.validationErrorMargin = validationErrorMargin
        self.excludedWindowIDs = excludedWindowIDs
        self.excludedOwnerPIDs = excludedOwnerPIDs
    }
}

/// 探索が上限により途中打ち切りされた理由。
public struct SearchTruncationReasons: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let depthLimit = SearchTruncationReasons(rawValue: 1 << 0)
    public static let nodeLimit = SearchTruncationReasons(rawValue: 1 << 1)
    public static let timeLimit = SearchTruncationReasons(rawValue: 1 << 2)
    public static let cancelled = SearchTruncationReasons(rawValue: 1 << 3)
}

/// UI 要素探索の結果。
public struct UIElementSearchResult: Equatable, Sendable {
    public let candidates: [UIElementCandidate]
    public let gazePoint: QuartzPoint
    public let initialSearchRadius: Double
    public let usedSearchRadius: Double
    /// 初期検索範囲で候補が不足し、検索範囲を段階的に広げたかどうか（オンライン補正の除外判定に使用）。
    public let didExpandSearchRange: Bool
    /// 採用された拡張段階（0 が初期範囲、1 以上が拡張後）。
    public let expansionStage: Int
    public let visitedNodeCount: Int
    public let inspectedWindowCount: Int
    public let elapsedTime: TimeInterval
    public let truncationReasons: SearchTruncationReasons

    public var wasTruncated: Bool {
        !truncationReasons.isEmpty
    }

    public init(
        candidates: [UIElementCandidate],
        gazePoint: QuartzPoint,
        initialSearchRadius: Double,
        usedSearchRadius: Double,
        didExpandSearchRange: Bool,
        expansionStage: Int,
        visitedNodeCount: Int,
        inspectedWindowCount: Int,
        elapsedTime: TimeInterval,
        truncationReasons: SearchTruncationReasons
    ) {
        self.candidates = candidates
        self.gazePoint = gazePoint
        self.initialSearchRadius = initialSearchRadius
        self.usedSearchRadius = usedSearchRadius
        self.didExpandSearchRange = didExpandSearchRange
        self.expansionStage = expansionStage
        self.visitedNodeCount = visitedNodeCount
        self.inspectedWindowCount = inspectedWindowCount
        self.elapsedTime = elapsedTime
        self.truncationReasons = truncationReasons
    }
}
