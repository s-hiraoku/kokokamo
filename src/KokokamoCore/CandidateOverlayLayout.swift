import AppKit
import Foundation

/// 候補ラベルの配置サイズ・余白・重なり回避設定。
public struct CandidateOverlayLayoutConfiguration: Equatable, Sendable {
    public var minLabelWidth: Double
    public var labelHeight: Double
    public var extraWidthPerCharacter: Double
    /// 要素の左上基準からラベルを配置する相対オフセット（負値で要素本体を隠しにくくする）。
    public var anchorOffsetX: Double
    public var anchorOffsetY: Double
    /// ディスプレイ端からの最小余白（ポイント）。
    public var edgeInset: Double
    /// 隣接ラベル同士の最小間隔（ポイント）。
    public var minSpacing: Double

    public init(
        minLabelWidth: Double = 24.0,
        labelHeight: Double = 20.0,
        extraWidthPerCharacter: Double = 8.0,
        anchorOffsetX: Double = -4.0,
        anchorOffsetY: Double = -4.0,
        edgeInset: Double = 2.0,
        minSpacing: Double = 2.0
    ) {
        self.minLabelWidth = max(12.0, minLabelWidth)
        self.labelHeight = max(12.0, labelHeight)
        self.extraWidthPerCharacter = max(0.0, extraWidthPerCharacter)
        self.anchorOffsetX = anchorOffsetX
        self.anchorOffsetY = anchorOffsetY
        self.edgeInset = max(0.0, edgeInset)
        self.minSpacing = max(0.0, minSpacing)
    }

    public func labelSize(for label: String) -> (width: Double, height: Double) {
        let extraChars = max(0, label.count - 1)
        let width = minLabelWidth + Double(extraChars) * extraWidthPerCharacter
        return (width: width, height: labelHeight)
    }
}

/// 配置・重なり回避・画面端クランプ解決済みの候補ラベル 1 件。
public struct PlacedCandidateLabel: Hashable, Sendable {
    public let binding: CandidateLabelBinding
    public let candidate: UIElementCandidate
    public let displayUUID: String
    /// 最終配置矩形（Quartz グローバル座標）。
    public let frame: QuartzRect
    /// 調整前の理想配置矩形（Quartz グローバル座標）。
    public let preferredFrame: QuartzRect
    /// 他ラベルとの重なり回避のため位置を調整したか。
    public let wasAdjustedForOverlap: Bool
    /// ディスプレイ境界内に収めるためクランプしたか。
    public let wasClampedToDisplay: Bool

    public var displayText: String {
        binding.label.uppercased()
    }

    public init(
        binding: CandidateLabelBinding,
        candidate: UIElementCandidate,
        displayUUID: String,
        frame: QuartzRect,
        preferredFrame: QuartzRect,
        wasAdjustedForOverlap: Bool,
        wasClampedToDisplay: Bool
    ) {
        self.binding = binding
        self.candidate = candidate
        self.displayUUID = displayUUID
        self.frame = frame
        self.preferredFrame = preferredFrame
        self.wasAdjustedForOverlap = wasAdjustedForOverlap
        self.wasClampedToDisplay = wasClampedToDisplay
    }
}

/// 1 台のディスプレイに対する候補オーバーレイ描画プラン。
public struct CandidateDisplayPlan: Hashable, Sendable {
    public let display: DisplayInfo
    public let labels: [PlacedCandidateLabel]
    public let showsPagingHUD: Bool
    public let pagingHUDText: String?
    public let feedbackMessage: String?

    public var hasVisibleContent: Bool {
        !labels.isEmpty || showsPagingHUD || feedbackMessage != nil
    }

    public init(
        display: DisplayInfo,
        labels: [PlacedCandidateLabel],
        showsPagingHUD: Bool,
        pagingHUDText: String?,
        feedbackMessage: String?
    ) {
        self.display = display
        self.labels = labels
        self.showsPagingHUD = showsPagingHUD
        self.pagingHUDText = pagingHUDText
        self.feedbackMessage = feedbackMessage
    }
}

/// マルチディスプレイ候補ラベル配置・重なり回避・画面端クランプの純粋レイアウト計算。
public enum CandidateOverlayLayout {
    /// リアルタイム視線オーバーレイより前面に表示するためのウィンドウレベル。
    public static let panelWindowLevel: NSWindow.Level = NSWindow.Level(
        rawValue: GazeOverlayLayout.panelWindowLevel.rawValue + 1
    )

    /// Quartz グローバル矩形をディスプレイの左上原点ローカル矩形（flipped NSView 座標）へ変換する。
    public static func localRect(
        for rect: QuartzRect,
        in display: DisplayInfo
    ) -> CGRect {
        CGRect(
            x: rect.x - display.frame.x,
            y: rect.y - display.frame.y,
            width: rect.width,
            height: rect.height
        )
    }

    /// 候補要素が属するディスプレイを決定する。
    /// 要素中心を含むディスプレイを優先し、見つからなければ交差面積最大、最後に中心から最近傍を選ぶ。
    public static func assignDisplay(
        for candidate: UIElementCandidate,
        in displays: [DisplayInfo]
    ) -> DisplayInfo? {
        let valid = displays.filter { !$0.frame.isEmpty }
        guard !valid.isEmpty else { return nil }

        if let containingCenter = valid.first(where: { $0.frame.contains(candidate.center) }) {
            return containingCenter
        }

        var bestOverlapDisplay: DisplayInfo?
        var bestOverlapArea = 0.0
        for display in valid {
            if let inter = display.frame.intersection(candidate.frame), inter.area > bestOverlapArea {
                bestOverlapArea = inter.area
                bestOverlapDisplay = display
            }
        }
        if let bestOverlapDisplay {
            return bestOverlapDisplay
        }

        return SearchRadiusSchedule.primaryDisplay(for: candidate.center, in: valid)
    }

    /// ページング HUD の表示文言を生成する。
    public static func pagingHUDText(for page: CandidatePage) -> String {
        if page.totalPages > 1 {
            return "ページ \(page.pageNumber) / \(page.totalPages)（全\(page.totalCandidateCount)件）  Tab: 次  Shift+Tab: 前  Esc: 閉じる"
        }
        return "候補 \(page.items.count)件  Esc: 閉じる"
    }

    /// ラベルと重ならないページング HUD の位置（ディスプレイ左上原点のローカル座標）を決める。
    /// 下端、上端の順に試し、両方塞がっていれば下端に最も近い空き高さを使う。
    /// 空きがまったくない場合は、重なり面積が最小の位置を返す。
    public static func pagingHUDRect(
        size: CGSize,
        boundsSize: CGSize,
        avoiding labelRects: [CGRect]
    ) -> CGRect {
        let x = max(16, (boundsSize.width - size.width) / 2.0)
        let bottomY = max(40, boundsSize.height - size.height - 28)
        let topY: CGFloat = 36
        // バッジ外枠（1pt）と見た目の余白を含めて避ける。
        let obstacles = labelRects.map { $0.insetBy(dx: -2, dy: -2) }

        let gapYs = obstacles
            .flatMap { [$0.minY - size.height, $0.maxY] }
            .filter { $0 >= 0 && $0 + size.height <= boundsSize.height }
            .sorted(by: >)
        let rects = ([bottomY, topY] + gapYs).map {
            CGRect(x: x, y: $0, width: size.width, height: size.height)
        }

        func overlapArea(_ rect: CGRect) -> CGFloat {
            obstacles.reduce(0) { total, obstacle in
                let overlap = rect.intersection(obstacle)
                return overlap.isNull ? total : total + overlap.width * overlap.height
            }
        }

        return rects.first { overlapArea($0) == 0 }
            ?? rects.min { overlapArea($0) < overlapArea($1) }
            ?? rects[0]
    }

    /// 現在のオーバーレイ状態から、描画が必要なディスプレイ別の描画プランを生成する。
    public static func makeDisplayPlans(
        for state: CandidateOverlayState,
        in displays: [DisplayInfo],
        configuration: CandidateOverlayLayoutConfiguration = CandidateOverlayLayoutConfiguration()
    ) -> [CandidateDisplayPlan] {
        let orderedDisplays = CalibrationPointGenerator.orderedDisplays(from: displays)
        guard !orderedDisplays.isEmpty else { return [] }

        switch state {
        case .hidden:
            return []

        case let .active(page, gazeSnapshot, _):
            let placedByUUID = layoutLabels(
                for: page.items,
                in: orderedDisplays,
                configuration: configuration
            )
            let hudDisplay = SearchRadiusSchedule.primaryDisplay(
                for: gazeSnapshot.point,
                in: orderedDisplays
            ) ?? orderedDisplays.first(where: { !(placedByUUID[$0.uuid.uppercased()] ?? []).isEmpty })
                ?? orderedDisplays.first
            let hudDisplayKey = hudDisplay?.uuid.uppercased()
            let hudText = pagingHUDText(for: page)

            var plans: [CandidateDisplayPlan] = []
            for display in orderedDisplays {
                let key = display.uuid.uppercased()
                let labels = placedByUUID[key] ?? []
                let showHUD = key == hudDisplayKey
                guard !labels.isEmpty || showHUD else { continue }
                plans.append(CandidateDisplayPlan(
                    display: display,
                    labels: labels,
                    showsPagingHUD: showHUD,
                    pagingHUDText: showHUD ? hudText : nil,
                    feedbackMessage: nil
                ))
            }
            return plans

        case let .feedback(kind, anchorPoint):
            let targetDisplay: DisplayInfo?
            if let anchorPoint {
                targetDisplay = SearchRadiusSchedule.primaryDisplay(for: anchorPoint, in: orderedDisplays)
            } else {
                targetDisplay = orderedDisplays.first(where: \.isMain) ?? orderedDisplays.first
            }
            guard let display = targetDisplay else { return [] }
            return [
                CandidateDisplayPlan(
                    display: display,
                    labels: [],
                    showsPagingHUD: false,
                    pagingHUDText: nil,
                    feedbackMessage: kind.message
                ),
            ]
        }
    }

    /// 候補一覧をディスプレイ単位に振り分け、要素左上配置・重なり回避・ディスプレイ境界クランプを行う。
    public static func layoutLabels(
        for items: [LabeledCandidate],
        in displays: [DisplayInfo],
        configuration: CandidateOverlayLayoutConfiguration = CandidateOverlayLayoutConfiguration()
    ) -> [String: [PlacedCandidateLabel]] {
        let validDisplays = CalibrationPointGenerator.orderedDisplays(from: displays)
        guard !items.isEmpty, !validDisplays.isEmpty else { return [:] }

        var groupedItems: [String: [LabeledCandidate]] = [:]
        var displayByKey: [String: DisplayInfo] = [:]
        for display in validDisplays {
            displayByKey[display.uuid.uppercased()] = display
        }

        for item in items {
            guard let owner = assignDisplay(for: item.candidate, in: validDisplays) else { continue }
            let key = owner.uuid.uppercased()
            groupedItems[key, default: []].append(item)
        }

        var placedByDisplay: [String: [PlacedCandidateLabel]] = [:]
        for (key, displayItems) in groupedItems {
            guard let display = displayByKey[key] else { continue }
            placedByDisplay[key] = layoutLabelsOnSingleDisplay(
                displayItems,
                display: display,
                configuration: configuration
            )
        }
        return placedByDisplay
    }

    // MARK: - Single-Display Placement & Overlap Avoidance

    private static func layoutLabelsOnSingleDisplay(
        _ items: [LabeledCandidate],
        display: DisplayInfo,
        configuration: CandidateOverlayLayoutConfiguration
    ) -> [PlacedCandidateLabel] {
        var placed: [PlacedCandidateLabel] = []
        placed.reserveCapacity(items.count)
        var occupiedRects: [QuartzRect] = []
        occupiedRects.reserveCapacity(items.count)

        let bounds = display.frame
        let spacing = configuration.minSpacing

        for item in items {
            let size = configuration.labelSize(for: item.binding.label)
            let preferredRect = QuartzRect(
                x: item.candidate.frame.minX + configuration.anchorOffsetX,
                y: item.candidate.frame.minY + configuration.anchorOffsetY,
                width: size.width,
                height: size.height
            )
            guard preferredRect.x.isFinite, preferredRect.y.isFinite else {
                continue
            }

            let clampedPreferred = clampRect(
                preferredRect,
                inside: bounds,
                edgeInset: configuration.edgeInset
            )
            let preferredWasClamped = !approximatelyEqual(preferredRect, clampedPreferred)

            if !overlapsAny(clampedPreferred, existing: occupiedRects, minSpacing: spacing) {
                occupiedRects.append(clampedPreferred)
                placed.append(PlacedCandidateLabel(
                    binding: item.binding,
                    candidate: item.candidate,
                    displayUUID: display.uuid,
                    frame: clampedPreferred,
                    preferredFrame: preferredRect,
                    wasAdjustedForOverlap: false,
                    wasClampedToDisplay: preferredWasClamped
                ))
                continue
            }

            let resolved = resolveOverlap(
                preferred: preferredRect,
                clampedBase: clampedPreferred,
                existing: occupiedRects,
                displayBounds: bounds,
                edgeInset: configuration.edgeInset,
                minSpacing: spacing
            )
            let wasClamped = preferredWasClamped
                || (!approximatelyEqual(preferredRect, resolved)
                    && isTouchingClampedEdge(resolved, inside: bounds, edgeInset: configuration.edgeInset))

            occupiedRects.append(resolved)
            placed.append(PlacedCandidateLabel(
                binding: item.binding,
                candidate: item.candidate,
                displayUUID: display.uuid,
                frame: resolved,
                preferredFrame: preferredRect,
                wasAdjustedForOverlap: true,
                wasClampedToDisplay: wasClamped
            ))
        }

        return placed
    }

    private static func resolveOverlap(
        preferred: QuartzRect,
        clampedBase: QuartzRect,
        existing: [QuartzRect],
        displayBounds: QuartzRect,
        edgeInset: Double,
        minSpacing: Double
    ) -> QuartzRect {
        let width = clampedBase.width
        let height = clampedBase.height
        let stepX = width + minSpacing
        let stepY = height + minSpacing

        var candidateOrigins: [(x: Double, y: Double)] = []
        candidateOrigins.reserveCapacity(existing.count * 8 + 128)

        // 1. 衝突相手の辺にぴったり接するオフセット候補（ツールバー密集時に最小移動量で収まりやすい）。
        for other in existing {
            let rightX = other.maxX + minSpacing
            let leftX = other.minX - minSpacing - width
            let belowY = other.maxY + minSpacing
            let aboveY = other.minY - minSpacing - height

            candidateOrigins.append((rightX, clampedBase.y))
            candidateOrigins.append((clampedBase.x, belowY))
            candidateOrigins.append((clampedBase.x, aboveY))
            candidateOrigins.append((leftX, clampedBase.y))
            candidateOrigins.append((rightX, belowY))
            candidateOrigins.append((rightX, aboveY))
            candidateOrigins.append((leftX, belowY))
            candidateOrigins.append((leftX, aboveY))
        }

        // 2. 基準位置の周囲をステップ探索（8 方向・複数リング）。画面端で片側が詰まっても反対側へ逃がせる。
        let maxRing = max(4, existing.count + 1)
        for ring in 1...maxRing {
            for dx in -ring...ring {
                for dy in -ring...ring {
                    guard abs(dx) == ring || abs(dy) == ring else { continue }
                    candidateOrigins.append((
                        clampedBase.x + Double(dx) * stepX,
                        clampedBase.y + Double(dy) * stepY
                    ))
                }
            }
        }

        var bestNonOverlapping: QuartzRect?
        var bestNonOverlappingDistSq = Double.infinity

        var bestFallback = clampedBase
        var bestFallbackOverlap = totalOverlapArea(clampedBase, existing: existing, minSpacing: minSpacing)
        var bestFallbackDistSq = distanceSquared(clampedBase, to: preferred)

        for origin in candidateOrigins {
            let raw = QuartzRect(x: origin.x, y: origin.y, width: width, height: height)
            let clamped = clampRect(raw, inside: displayBounds, edgeInset: edgeInset)
            let distSq = distanceSquared(clamped, to: preferred)

            if !overlapsAny(clamped, existing: existing, minSpacing: minSpacing) {
                if isBetterCandidate(
                    distSq: distSq,
                    rect: clamped,
                    thanDistSq: bestNonOverlappingDistSq,
                    thanRect: bestNonOverlapping
                ) {
                    bestNonOverlapping = clamped
                    bestNonOverlappingDistSq = distSq
                }
            } else if bestNonOverlapping == nil {
                let overlap = totalOverlapArea(clamped, existing: existing, minSpacing: minSpacing)
                if overlap + 1e-6 < bestFallbackOverlap
                    || (abs(overlap - bestFallbackOverlap) <= 1e-6
                        && isBetterCandidate(
                            distSq: distSq,
                            rect: clamped,
                            thanDistSq: bestFallbackDistSq,
                            thanRect: bestFallback
                        )) {
                    bestFallback = clamped
                    bestFallbackOverlap = overlap
                    bestFallbackDistSq = distSq
                }
            }
        }

        return bestNonOverlapping ?? bestFallback
    }

    private static func clampRect(
        _ rect: QuartzRect,
        inside bounds: QuartzRect,
        edgeInset: Double
    ) -> QuartzRect {
        let insetX = min(edgeInset, max(0, (bounds.width - rect.width) * 0.5))
        let insetY = min(edgeInset, max(0, (bounds.height - rect.height) * 0.5))

        let minX = bounds.minX + insetX
        let maxX = max(minX, bounds.maxX - insetX - rect.width)
        let minY = bounds.minY + insetY
        let maxY = max(minY, bounds.maxY - insetY - rect.height)

        let clampedX = min(max(rect.x, minX), maxX)
        let clampedY = min(max(rect.y, minY), maxY)
        return QuartzRect(x: clampedX, y: clampedY, width: rect.width, height: rect.height)
    }

    private static func overlapsAny(
        _ rect: QuartzRect,
        existing: [QuartzRect],
        minSpacing: Double
    ) -> Bool {
        let expanded = QuartzRect(
            x: rect.x - minSpacing,
            y: rect.y - minSpacing,
            width: rect.width + minSpacing * 2.0,
            height: rect.height + minSpacing * 2.0
        )
        return existing.contains { expanded.intersects($0) }
    }

    private static func totalOverlapArea(
        _ rect: QuartzRect,
        existing: [QuartzRect],
        minSpacing: Double
    ) -> Double {
        let expanded = QuartzRect(
            x: rect.x - minSpacing,
            y: rect.y - minSpacing,
            width: rect.width + minSpacing * 2.0,
            height: rect.height + minSpacing * 2.0
        )
        return existing.reduce(0.0) { partial, other in
            partial + (expanded.intersection(other)?.area ?? 0.0)
        }
    }

    private static func distanceSquared(_ lhs: QuartzRect, to rhs: QuartzRect) -> Double {
        let dx = lhs.x - rhs.x
        let dy = lhs.y - rhs.y
        return dx * dx + dy * dy
    }

    private static func isBetterCandidate(
        distSq: Double,
        rect: QuartzRect,
        thanDistSq bestDistSq: Double,
        thanRect bestRect: QuartzRect?
    ) -> Bool {
        if distSq + 1e-6 < bestDistSq {
            return true
        }
        guard abs(distSq - bestDistSq) <= 1e-6, let bestRect else {
            return bestRect == nil
        }
        if abs(rect.y - bestRect.y) > 1e-6 {
            return rect.y < bestRect.y
        }
        return rect.x < bestRect.x
    }

    private static func approximatelyEqual(_ lhs: QuartzRect, _ rhs: QuartzRect) -> Bool {
        abs(lhs.x - rhs.x) <= 1e-6
            && abs(lhs.y - rhs.y) <= 1e-6
            && abs(lhs.width - rhs.width) <= 1e-6
            && abs(lhs.height - rhs.height) <= 1e-6
    }

    private static func isTouchingClampedEdge(
        _ rect: QuartzRect,
        inside bounds: QuartzRect,
        edgeInset: Double
    ) -> Bool {
        let insetX = min(edgeInset, max(0, (bounds.width - rect.width) * 0.5))
        let insetY = min(edgeInset, max(0, (bounds.height - rect.height) * 0.5))
        return abs(rect.minX - (bounds.minX + insetX)) <= 1e-6
            || abs(rect.maxX - (bounds.maxX - insetX)) <= 1e-6
            || abs(rect.minY - (bounds.minY + insetY)) <= 1e-6
            || abs(rect.maxY - (bounds.maxY - insetY)) <= 1e-6
    }
}
