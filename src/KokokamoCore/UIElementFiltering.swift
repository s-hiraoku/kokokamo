import Foundation

/// 上位ウィンドウによる遮蔽およびディスプレイ可視範囲の厳密判定。
public enum OcclusionEvaluator {
    public struct VisibilityAssessment: Equatable, Sendable {
        public let isCenterVisible: Bool
        public let visibleAreaRatio: Double

        public init(isCenterVisible: Bool, visibleAreaRatio: Double) {
            self.isCenterVisible = isCenterVisible
            self.visibleAreaRatio = visibleAreaRatio
        }
    }

    /// 矩形 `rect` がディスプレイ群内に収まり、上位ウィンドウ群 `higherWindows` に隠れていない割合を計算する。
    ///
    /// - `displays` が空でない場合、いずれかのディスプレイに含まれる領域だけを可視とみなす。
    /// - `higherWindows` のいずれかに覆われた領域は不可視とみなす。
    /// - 複数の上位ウィンドウが重なり合って大部分を隠すケースも、2 次元座標圧縮で厳密に評価する。
    public static func assessVisibility(
        of rect: QuartzRect,
        displays: [DisplayInfo],
        occludedBy higherWindows: [QuartzRect]
    ) -> VisibilityAssessment {
        guard !rect.isEmpty else {
            return VisibilityAssessment(isCenterVisible: false, visibleAreaRatio: 0)
        }

        let displayRects = displays.map(\.frame).filter { !$0.isEmpty }
        let center = rect.center

        let centerOnDisplay: Bool
        if displayRects.isEmpty {
            centerOnDisplay = true
        } else {
            centerOnDisplay = displayRects.contains { $0.contains(center) }
        }

        let intersectingOccluders = higherWindows.compactMap { $0.intersection(rect) }
        let centerOccluded = intersectingOccluders.contains { $0.contains(center) }
        let isCenterVisible = centerOnDisplay && !centerOccluded

        // 遮蔽ウィンドウが1つでも要素全体を覆っていれば即座に不可視。
        if intersectingOccluders.contains(where: { covers($0, target: rect) }) {
            return VisibilityAssessment(isCenterVisible: false, visibleAreaRatio: 0)
        }

        let intersectingDisplays = displayRects.compactMap { $0.intersection(rect) }
        if !displayRects.isEmpty && intersectingDisplays.isEmpty {
            return VisibilityAssessment(isCenterVisible: false, visibleAreaRatio: 0)
        }

        // 高速パス: 遮蔽がなく、ディスプレイ制約もない（または単一ディスプレイに完全に収まる）場合。
        if intersectingOccluders.isEmpty {
            if displayRects.isEmpty || intersectingDisplays.contains(where: { covers($0, target: rect) }) {
                return VisibilityAssessment(isCenterVisible: isCenterVisible, visibleAreaRatio: 1.0)
            }
        }

        let visibleArea = computeVisibleArea(
            of: rect,
            displayClips: displayRects.isEmpty ? nil : intersectingDisplays,
            occluders: intersectingOccluders
        )
        let ratio = min(max(visibleArea / rect.area, 0), 1)
        return VisibilityAssessment(isCenterVisible: isCenterVisible, visibleAreaRatio: ratio)
    }

    /// 矩形 `rect` が `occluders` の和集合によって完全に覆われているかを判定する。
    public static func isCompletelyCovered(
        _ rect: QuartzRect,
        by occluders: [QuartzRect]
    ) -> Bool {
        guard !rect.isEmpty else { return true }
        let clipped = occluders.compactMap { $0.intersection(rect) }
        guard !clipped.isEmpty else { return false }
        if clipped.contains(where: { covers($0, target: rect) }) {
            return true
        }
        let visibleArea = computeVisibleArea(of: rect, displayClips: nil, occluders: clipped)
        return visibleArea <= 1e-6
    }

    private static func covers(_ outer: QuartzRect, target: QuartzRect) -> Bool {
        outer.minX <= target.minX + 1e-6
            && outer.maxX >= target.maxX - 1e-6
            && outer.minY <= target.minY + 1e-6
            && outer.maxY >= target.maxY - 1e-6
    }

    private static func computeVisibleArea(
        of rect: QuartzRect,
        displayClips: [QuartzRect]?,
        occluders: [QuartzRect]
    ) -> Double {
        var xs: [Double] = [rect.minX, rect.maxX]
        var ys: [Double] = [rect.minY, rect.maxY]

        if let displayClips {
            for clip in displayClips {
                xs.append(clip.minX)
                xs.append(clip.maxX)
                ys.append(clip.minY)
                ys.append(clip.maxY)
            }
        }
        for occ in occluders {
            xs.append(occ.minX)
            xs.append(occ.maxX)
            ys.append(occ.minY)
            ys.append(occ.maxY)
        }

        xs = uniqueSorted(xs)
        ys = uniqueSorted(ys)
        guard xs.count >= 2, ys.count >= 2 else { return 0 }

        var visibleArea = 0.0
        for xi in 0..<(xs.count - 1) {
            let x0 = xs[xi]
            let x1 = xs[xi + 1]
            let dx = x1 - x0
            if dx <= 0 { continue }
            let midX = (x0 + x1) * 0.5

            for yi in 0..<(ys.count - 1) {
                let y0 = ys[yi]
                let y1 = ys[yi + 1]
                let dy = y1 - y0
                if dy <= 0 { continue }
                let midY = (y0 + y1) * 0.5
                let mid = QuartzPoint(x: midX, y: midY)

                if let displayClips, !displayClips.contains(where: { $0.contains(mid) }) {
                    continue
                }
                if occluders.contains(where: { $0.contains(mid) }) {
                    continue
                }
                visibleArea += dx * dy
            }
        }
        return visibleArea
    }

    private static func uniqueSorted(_ values: [Double]) -> [Double] {
        let sorted = values.sorted()
        var result: [Double] = []
        result.reserveCapacity(sorted.count)
        for value in sorted {
            if let last = result.last, abs(value - last) <= 1e-6 {
                continue
            }
            result.append(value)
        }
        return result
    }
}

/// ウィンドウ・要素のフィルタリングおよびサイズ／ロール判定。
public enum UIElementFilter {
    /// 探索および遮蔽判定の対象とする可視ウィンドウのみを前面順のまま抽出する。
    public static func filterVisibleWindows(
        _ windows: [WindowInfo],
        request: UIElementSearchRequest,
        configuration: UIElementSearchConfiguration
    ) -> [WindowInfo] {
        windows.filter { window in
            guard window.isOnscreen else { return false }
            guard !window.bounds.isEmpty else { return false }
            guard window.alpha >= configuration.minOccludingAlpha else { return false }
            guard window.layer >= configuration.minWindowLayer,
                  window.layer <= configuration.maxWindowLayer else {
                return false
            }
            if request.excludedWindowIDs.contains(window.windowID) {
                return false
            }
            if request.excludedOwnerPIDs.contains(window.ownerPID) {
                return false
            }
            return true
        }
    }

    public static func isTargetRole(
        _ role: String,
        configuration: UIElementSearchConfiguration
    ) -> Bool {
        configuration.targetRoles.contains(role)
    }

    public static func isExcludedSubtreeRole(
        _ role: String,
        configuration: UIElementSearchConfiguration
    ) -> Bool {
        configuration.excludedSubtreeRoles.contains(role)
    }

    public static func isEligibleSize(
        _ frame: QuartzRect,
        windowBounds: QuartzRect?,
        limits: ElementSizeLimits
    ) -> Bool {
        guard !frame.isEmpty else { return false }
        guard frame.width >= limits.minWidth, frame.height >= limits.minHeight else {
            return false
        }
        guard frame.width <= limits.maxWidth, frame.height <= limits.maxHeight else {
            return false
        }
        guard frame.area <= limits.maxArea else {
            return false
        }
        if let windowBounds, !windowBounds.isEmpty, limits.maxWindowCoverageRatio > 0,
           windowBounds.area >= 10_000 {
            let coverageRatio = frame.area / windowBounds.area
            if coverageRatio >= limits.maxWindowCoverageRatio {
                return false
            }
        }
        return true
    }

    public static func hasPressableAction(_ actions: Set<String>) -> Bool {
        !actions.isDisjoint(with: UIElementRolePolicy.pressableActionNames)
    }

    public static func isPressableRole(_ role: String) -> Bool {
        UIElementRolePolicy.pressableRoles.contains(role)
    }

    public static func areAtSamePosition(
        _ lhs: QuartzRect,
        _ rhs: QuartzRect,
        configuration: UIElementSearchConfiguration
    ) -> Bool {
        guard lhs.intersects(rhs) else { return false }
        if lhs.intersectionOverUnion(with: rhs) >= configuration.samePositionIoUThreshold {
            return true
        }
        return lhs.center.distance(to: rhs.center) <= configuration.samePositionCenterDistanceThreshold
    }
}

/// ツリー探索で収集された生候補（親子重複排除のための系譜情報を含む）。
struct RawUIElementCandidate: Sendable {
    let candidate: UIElementCandidate
    let nodeID: UInt64
    let ancestorNodeIDs: Set<UInt64>
    let depth: Int
    let discoveryOrder: Int
}

/// 親子重複排除（押せる方を 1 つ残す）と同一位置の前面優先重複排除を行う。
enum UIElementDeduplicator {
    static func deduplicate(
        _ rawCandidates: [RawUIElementCandidate],
        configuration: UIElementSearchConfiguration
    ) -> [UIElementCandidate] {
        guard !rawCandidates.isEmpty else { return [] }

        // 1. 親子関係にある重複要素は「押せる方」を 1 つだけ残す。
        let afterParentChild = deduplicateParentChild(rawCandidates, configuration: configuration)

        // 2. 同一位置に別要素が重なる場合は前面（Z オーダー上位）を優先する。
        let zSorted = afterParentChild.sorted { lhs, rhs in
            if lhs.candidate.windowZIndex != rhs.candidate.windowZIndex {
                return lhs.candidate.windowZIndex < rhs.candidate.windowZIndex
            }
            let lhsPressable = UIElementFilter.hasPressableAction(lhs.candidate.actions)
            let rhsPressable = UIElementFilter.hasPressableAction(rhs.candidate.actions)
            if lhsPressable != rhsPressable {
                return lhsPressable
            }
            return lhs.discoveryOrder < rhs.discoveryOrder
        }

        var kept: [RawUIElementCandidate] = []
        kept.reserveCapacity(zSorted.count)
        for item in zSorted {
            let overlapsHigher = kept.contains { existing in
                UIElementFilter.areAtSamePosition(
                    existing.candidate.frame,
                    item.candidate.frame,
                    configuration: configuration
                )
            }
            if !overlapsHigher {
                kept.append(item)
            }
        }

        return kept.map(\.candidate)
    }

    private static func deduplicateParentChild(
        _ rawCandidates: [RawUIElementCandidate],
        configuration: UIElementSearchConfiguration
    ) -> [RawUIElementCandidate] {
        // 優先度順: 押下アクションあり > 押下系ロール > より深い（具体的な）要素 > 発見順。
        let ranked = rawCandidates.sorted { lhs, rhs in
            let lhsAction = UIElementFilter.hasPressableAction(lhs.candidate.actions)
            let rhsAction = UIElementFilter.hasPressableAction(rhs.candidate.actions)
            if lhsAction != rhsAction {
                return lhsAction
            }
            let lhsRole = UIElementFilter.isPressableRole(lhs.candidate.role)
            let rhsRole = UIElementFilter.isPressableRole(rhs.candidate.role)
            if lhsRole != rhsRole {
                return lhsRole
            }
            if lhs.depth != rhs.depth {
                return lhs.depth > rhs.depth
            }
            return lhs.discoveryOrder < rhs.discoveryOrder
        }

        var kept: [RawUIElementCandidate] = []
        kept.reserveCapacity(ranked.count)
        for item in ranked {
            let overlapsKeptRelative = kept.contains { existing in
                guard existing.candidate.windowID == item.candidate.windowID else { return false }
                let isRelative = existing.ancestorNodeIDs.contains(item.nodeID)
                    || item.ancestorNodeIDs.contains(existing.nodeID)
                guard isRelative else { return false }
                return UIElementFilter.areAtSamePosition(
                    existing.candidate.frame,
                    item.candidate.frame,
                    configuration: configuration
                )
            }
            if !overlapsKeptRelative {
                kept.append(item)
            }
        }
        return kept
    }
}

/// 推定視線位置とディスプレイ構成から、初期検索半径と段階的拡張半径リストを算出する。
public enum SearchRadiusSchedule {
    public struct Plan: Equatable, Sendable {
        public let initialRadius: Double
        public let stageRadii: [Double]

        public init(initialRadius: Double, stageRadii: [Double]) {
            self.initialRadius = initialRadius
            self.stageRadii = stageRadii
        }
    }

    public static func makePlan(
        for request: UIElementSearchRequest,
        configuration: UIElementSearchConfiguration
    ) -> Plan {
        let targetDisplay = primaryDisplay(for: request.gazePoint, in: request.displays)

        let scale = (request.searchRadiusScale.isFinite && request.searchRadiusScale > 0)
            ? request.searchRadiusScale
            : AppSettings.defaultSearchRadiusScale

        let baseRadius: Double
        if let override = request.overrideInitialRadius, override > 0, override.isFinite {
            baseRadius = override
        } else if let targetDisplay, !targetDisplay.frame.isEmpty {
            let shortSide = min(targetDisplay.frame.width, targetDisplay.frame.height)
            baseRadius = shortSide * configuration.initialRadiusShortSideRatio * scale
        } else {
            baseRadius = configuration.fallbackInitialRadius * scale
        }

        let initialRadius: Double
        if let margin = request.validationErrorMargin, margin > 0, margin.isFinite {
            initialRadius = max(baseRadius, margin)
        } else {
            initialRadius = baseRadius
        }

        let fullDisplayRadius: Double?
        if configuration.expandToFullDisplay, let targetDisplay, !targetDisplay.frame.isEmpty {
            fullDisplayRadius = targetDisplay.frame.maxDistanceToCorner(from: request.gazePoint)
        } else {
            fullDisplayRadius = nil
        }

        var stages: [Double] = [initialRadius]
        for multiplier in configuration.expansionMultipliers where multiplier > 1.0 && multiplier.isFinite {
            var next = initialRadius * multiplier
            if let cap = fullDisplayRadius {
                next = min(next, cap)
            }
            if let last = stages.last, next > last + 1e-6 {
                stages.append(next)
            }
        }
        if let cap = fullDisplayRadius, let last = stages.last, cap > last + 1e-6 {
            stages.append(cap)
        }

        return Plan(initialRadius: initialRadius, stageRadii: stages)
    }

    /// 推定視線位置を含むディスプレイ、画面外なら最も近いディスプレイを返す。
    public static func primaryDisplay(
        for point: QuartzPoint,
        in displays: [DisplayInfo]
    ) -> DisplayInfo? {
        if let containing = displays.first(where: { $0.frame.contains(point) }) {
            return containing
        }
        return displays.min { lhs, rhs in
            lhs.frame.distance(to: point) < rhs.frame.distance(to: point)
        }
    }
}
