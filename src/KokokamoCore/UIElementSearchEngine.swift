import Foundation

/// マルチディスプレイ・非前面ウィンドウに対応した可視 UI 要素取得エンジン。
///
/// - `WindowListProviding`（Zオーダー順の可視ウィンドウ）と
///   `AccessibilityTreeProviding`（AXUIElement ツリー）を組み合わせる。
/// - メインスレッドをブロックしないよう専用バックグラウンドキューで探索する。
/// - フレーム交差枝刈り、深さ・訪問ノード数・時間上限、段階的範囲拡張を備える。
public final class UIElementSearchEngine: Sendable {
    public let configuration: UIElementSearchConfiguration

    private let windowListProvider: any WindowListProviding
    private let accessibilityProvider: any AccessibilityTreeProviding
    private let clock: any MonotonicClock
    private let workerQueue: DispatchQueue

    public init(
        configuration: UIElementSearchConfiguration = UIElementSearchConfiguration(),
        windowListProvider: any WindowListProviding,
        accessibilityProvider: any AccessibilityTreeProviding,
        clock: any MonotonicClock = SystemMonotonicClock(),
        workerQueue: DispatchQueue = DispatchQueue(
            label: "com.kokokamo.ui-element-search",
            qos: .userInteractive
        )
    ) {
        self.configuration = configuration
        self.windowListProvider = windowListProvider
        self.accessibilityProvider = accessibilityProvider
        self.clock = clock
        self.workerQueue = workerQueue
    }

    /// バックグラウンドで UI 要素を探索し、推定視線位置から近い順に返す。
    public func search(_ request: UIElementSearchRequest) async -> UIElementSearchResult {
        let cancelFlag = AtomicFlag()
        if Task.isCancelled {
            cancelFlag.set()
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                workerQueue.async { [self] in
                    let result = self.performSearch(request: request, cancelFlag: cancelFlag)
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            cancelFlag.set()
        }
    }

    // MARK: - Core Search Execution

    private func performSearch(
        request: UIElementSearchRequest,
        cancelFlag: AtomicFlag
    ) -> UIElementSearchResult {
        let startTime = clock.now()
        let deadline = startTime + max(configuration.timeBudget, 0)
        let schedule = SearchRadiusSchedule.makePlan(for: request, configuration: configuration)

        if cancelFlag.isSet {
            return UIElementSearchResult(
                candidates: [],
                gazePoint: request.gazePoint,
                initialSearchRadius: schedule.initialRadius,
                usedSearchRadius: schedule.initialRadius,
                didExpandSearchRange: false,
                expansionStage: 0,
                visitedNodeCount: 0,
                inspectedWindowCount: 0,
                elapsedTime: max(clock.now() - startTime, 0),
                truncationReasons: [.cancelled]
            )
        }

        let listedWindows = windowListProvider.visibleWindows()
        let visibleWindows = UIElementFilter.filterVisibleWindows(
            listedWindows,
            request: request,
            configuration: configuration
        )
        // AXWindow の対応付けには、除外指定されたウィンドウも必要。
        var unexcludedRequest = request
        unexcludedRequest.excludedWindowIDs = []
        unexcludedRequest.excludedOwnerPIDs = []
        let windowsByOwnerPID = Dictionary(
            grouping: UIElementFilter.filterVisibleWindows(
                listedWindows,
                request: unexcludedRequest,
                configuration: configuration
            ),
            by: \.ownerPID
        )

        var state = TraversalState(
            deadline: deadline,
            maxDepth: max(configuration.maxDepth, 0),
            maxVisitedNodes: max(configuration.maxVisitedNodes, 0),
            cancelFlag: cancelFlag,
            clock: clock
        )

        var bestCandidates: [UIElementCandidate] = []
        var usedRadius = schedule.initialRadius
        var usedStage = 0
        var didExpand = false
        var inspectedWindowIDs: Set<UInt32> = []

        for (stageIndex, radius) in schedule.stageRadii.enumerated() {
            if stageIndex > 0 {
                guard !state.hasGlobalStop else { break }
                didExpand = true
            }
            usedRadius = radius
            usedStage = stageIndex

            let stageResult = searchAtRadius(
                radius: radius,
                visibleWindows: visibleWindows,
                windowsByOwnerPID: windowsByOwnerPID,
                request: request,
                state: &state,
                inspectedWindowIDs: &inspectedWindowIDs
            )

            if stageIndex == 0 {
                bestCandidates = stageResult
            } else {
                bestCandidates = mergeCandidates(
                    existing: bestCandidates,
                    newer: stageResult
                )
            }

            if bestCandidates.count >= configuration.minimumCandidateCount {
                break
            }
            if state.hasGlobalStop {
                break
            }
        }

        let sortedCandidates = sortByDistance(bestCandidates)
        let elapsed = max(clock.now() - startTime, 0)

        return UIElementSearchResult(
            candidates: sortedCandidates,
            gazePoint: request.gazePoint,
            initialSearchRadius: schedule.initialRadius,
            usedSearchRadius: usedRadius,
            didExpandSearchRange: didExpand,
            expansionStage: usedStage,
            visitedNodeCount: state.visitedNodeCount,
            inspectedWindowCount: inspectedWindowIDs.count,
            elapsedTime: elapsed,
            truncationReasons: state.truncationReasons
        )
    }

    private func searchAtRadius(
        radius: Double,
        visibleWindows: [WindowInfo],
        windowsByOwnerPID: [Int32: [WindowInfo]],
        request: UIElementSearchRequest,
        state: inout TraversalState,
        inspectedWindowIDs: inout Set<UInt32>
    ) -> [UIElementCandidate] {
        let searchBounds = QuartzRect(
            x: request.gazePoint.x - radius,
            y: request.gazePoint.y - radius,
            width: radius * 2.0,
            height: radius * 2.0
        )

        // 検索範囲と交差する上位ウィンドウを前面順に絞り込む。
        var targetEntries: [(zIndex: Int, window: WindowInfo, higherBounds: [QuartzRect])] = []
        for (zIndex, window) in visibleWindows.enumerated() {
            guard window.bounds.intersects(searchBounds) else { continue }
            let higherBounds = visibleWindows[0..<zIndex]
                .filter { $0.windowID != window.windowID }
                .map(\.bounds)

            // ウィンドウ全体（通常ウィンドウなら検索範囲との交差領域）が上位ウィンドウで完全に隠れている場合は探索不要。
            if OcclusionEvaluator.isCompletelyCovered(window.bounds, by: higherBounds) {
                continue
            }
            if window.layer == 0,
               let clippedToSearch = window.bounds.intersection(searchBounds),
               OcclusionEvaluator.isCompletelyCovered(clippedToSearch, by: higherBounds) {
                continue
            }

            targetEntries.append((zIndex: zIndex, window: window, higherBounds: higherBounds))
        }

        // PID ごとのルートノード取得を 1 ステージ内 1 回にまとめるキャッシュ。
        var rootsCacheByPID: [Int32: [UInt32: [any AccessibilityNode]]] = [:]
        var windowsByPID: [Int32: [WindowInfo]] = [:]
        for entry in targetEntries {
            windowsByPID[entry.window.ownerPID, default: []].append(entry.window)
        }

        var rawCandidates: [RawUIElementCandidate] = []
        var nextNodeID: UInt64 = 1
        var discoveryOrder = 0

        for entry in targetEntries {
            if state.checkGlobalStop() {
                break
            }

            let pid = entry.window.ownerPID
            let rootsByWindowID: [UInt32: [any AccessibilityNode]]
            if let cached = rootsCacheByPID[pid] {
                rootsByWindowID = cached
            } else {
                let fetched = accessibilityProvider.rootNodesByWindowID(
                    ownerPID: pid,
                    targetWindows: windowsByPID[pid] ?? [entry.window],
                    ownerWindows: windowsByOwnerPID[pid] ?? [entry.window],
                    searchBounds: searchBounds,
                    shouldStop: { state.checkGlobalStop() }
                )
                rootsCacheByPID[pid] = fetched
                rootsByWindowID = fetched
            }

            guard let rootNodes = rootsByWindowID[entry.window.windowID], !rootNodes.isEmpty else {
                continue
            }
            inspectedWindowIDs.insert(entry.window.windowID)

            traverseWindow(
                rootNodes: rootNodes,
                window: entry.window,
                windowZIndex: entry.zIndex,
                higherWindowBounds: entry.higherBounds,
                radius: radius,
                searchBounds: searchBounds,
                request: request,
                state: &state,
                nextNodeID: &nextNodeID,
                discoveryOrder: &discoveryOrder,
                rawCandidates: &rawCandidates
            )

            if state.hasGlobalStop {
                break
            }
        }

        return UIElementDeduplicator.deduplicate(rawCandidates, configuration: configuration)
    }

    private func traverseWindow(
        rootNodes: [any AccessibilityNode],
        window: WindowInfo,
        windowZIndex: Int,
        higherWindowBounds: [QuartzRect],
        radius: Double,
        searchBounds: QuartzRect,
        request: UIElementSearchRequest,
        state: inout TraversalState,
        nextNodeID: inout UInt64,
        discoveryOrder: inout Int,
        rawCandidates: inout [RawUIElementCandidate]
    ) {
        struct QueueEntry {
            let node: any AccessibilityNode
            let nodeID: UInt64
            let depth: Int
            let ancestorNodeIDs: Set<UInt64>
            let scrollClipRect: QuartzRect?
        }

        var queue: [QueueEntry] = []
        queue.reserveCapacity(64)
        for root in rootNodes {
            let id = nextNodeID
            nextNodeID &+= 1
            queue.append(QueueEntry(
                node: root,
                nodeID: id,
                depth: 0,
                ancestorNodeIDs: [],
                scrollClipRect: nil
            ))
        }

        var head = 0
        while head < queue.count {
            if state.checkGlobalStop() {
                break
            }

            let current = queue[head]
            head += 1

            state.visitedNodeCount += 1
            let attrs = current.node.readAttributes()

            if attrs.isHidden == true {
                continue
            }

            if UIElementFilter.isExcludedSubtreeRole(attrs.role, configuration: configuration) {
                continue
            }

            // 親要素のフレームが有効で検索範囲と全く交差しない場合はサブツリーを枝刈りする。
            // AXApplication / AXMenuBar / AXMenuBarItem は配下のポップアップメニューが親矩形外へ伸びるため除外する。
            let isContainerWithUnreliableFrame = attrs.role == "AXApplication"
                || attrs.role == "AXMenuBar"
                || attrs.role == "AXMenuBarItem"
            if !isContainerWithUnreliableFrame,
               let nodeFrame = attrs.frame,
               !nodeFrame.isEmpty,
               !nodeFrame.intersects(searchBounds) {
                continue
            }

            // AXScrollArea 内ではスクロール領域の可視クリッピングを引き継ぐ。
            var nextScrollClip = current.scrollClipRect
            if attrs.role == "AXScrollArea", let areaFrame = attrs.frame, !areaFrame.isEmpty {
                if let existing = nextScrollClip {
                    guard let intersected = existing.intersection(areaFrame) else {
                        continue
                    }
                    nextScrollClip = intersected
                } else {
                    nextScrollClip = areaFrame
                }
                if let clip = nextScrollClip, !clip.intersects(searchBounds) {
                    continue
                }
            }

            // 対象ロールかつ有効（AXEnabled != false）かつサイズ・距離・可視条件を満たせば候補へ追加。
            if UIElementFilter.isTargetRole(attrs.role, configuration: configuration),
               attrs.isEnabled != false,
               let frame = attrs.frame,
               UIElementFilter.isEligibleSize(
                   frame,
                   windowBounds: window.bounds,
                   limits: configuration.sizeLimits
               ) {
                let distance = request.gazePoint.distance(to: frame.center)
                let withinScrollClip = current.scrollClipRect?.contains(frame.center) ?? true
                if distance <= radius, withinScrollClip {
                    let visibility = OcclusionEvaluator.assessVisibility(
                        of: frame,
                        displays: request.displays,
                        occludedBy: higherWindowBounds
                    )
                    if visibility.isCenterVisible,
                       visibility.visibleAreaRatio >= configuration.minVisibleAreaRatio {
                        let actions = current.node.readActions()
                        let candidate = UIElementCandidate(
                            role: attrs.role,
                            subrole: attrs.subrole,
                            title: attrs.title,
                            label: attrs.label,
                            frame: frame,
                            windowID: window.windowID,
                            ownerPID: window.ownerPID,
                            windowZIndex: windowZIndex,
                            actions: actions,
                            distanceFromGaze: distance
                        )
                        rawCandidates.append(RawUIElementCandidate(
                            candidate: candidate,
                            nodeID: current.nodeID,
                            ancestorNodeIDs: current.ancestorNodeIDs,
                            depth: current.depth,
                            discoveryOrder: discoveryOrder
                        ))
                        discoveryOrder += 1
                    }
                }
            }

            if state.checkGlobalStop() {
                break
            }

            let children = current.node.children()
            guard !children.isEmpty else { continue }

            // 深さ上限では子要素を辿らない（他ブランチの探索は継続する）。
            if current.depth >= state.maxDepth {
                state.truncationReasons.insert(.depthLimit)
                continue
            }

            var childAncestors = current.ancestorNodeIDs
            childAncestors.insert(current.nodeID)

            for child in children {
                let id = nextNodeID
                nextNodeID &+= 1
                queue.append(QueueEntry(
                    node: child,
                    nodeID: id,
                    depth: current.depth + 1,
                    ancestorNodeIDs: childAncestors,
                    scrollClipRect: nextScrollClip
                ))
            }
        }
    }

    private func mergeCandidates(
        existing: [UIElementCandidate],
        newer: [UIElementCandidate]
    ) -> [UIElementCandidate] {
        // 前面（Z オーダー上位）を優先しつつ、途中打ち切りで取りこぼした前ステージ候補も保持する。
        let combined = (newer + existing).sorted { lhs, rhs in
            if lhs.windowZIndex != rhs.windowZIndex {
                return lhs.windowZIndex < rhs.windowZIndex
            }
            let lhsPressable = UIElementFilter.hasPressableAction(lhs.actions)
            let rhsPressable = UIElementFilter.hasPressableAction(rhs.actions)
            if lhsPressable != rhsPressable {
                return lhsPressable
            }
            let lhsRole = UIElementFilter.isPressableRole(lhs.role)
            let rhsRole = UIElementFilter.isPressableRole(rhs.role)
            if lhsRole != rhsRole {
                return lhsRole
            }
            return lhs.distanceFromGaze < rhs.distanceFromGaze
        }

        var merged: [UIElementCandidate] = []
        merged.reserveCapacity(combined.count)
        for candidate in combined {
            let duplicate = merged.contains { current in
                UIElementFilter.areAtSamePosition(
                    current.frame,
                    candidate.frame,
                    configuration: configuration
                )
            }
            if !duplicate {
                merged.append(candidate)
            }
        }
        return merged
    }

    private func sortByDistance(_ candidates: [UIElementCandidate]) -> [UIElementCandidate] {
        candidates.sorted { lhs, rhs in
            if abs(lhs.distanceFromGaze - rhs.distanceFromGaze) > 1e-9 {
                return lhs.distanceFromGaze < rhs.distanceFromGaze
            }
            if lhs.windowZIndex != rhs.windowZIndex {
                return lhs.windowZIndex < rhs.windowZIndex
            }
            if lhs.frame.y != rhs.frame.y {
                return lhs.frame.y < rhs.frame.y
            }
            return lhs.frame.x < rhs.frame.x
        }
    }
}

// MARK: - Internal Helpers

private struct TraversalState {
    let deadline: TimeInterval
    let maxDepth: Int
    let maxVisitedNodes: Int
    let cancelFlag: AtomicFlag
    let clock: any MonotonicClock

    var visitedNodeCount: Int = 0
    var truncationReasons: SearchTruncationReasons = []

    var hasGlobalStop: Bool {
        truncationReasons.contains(.nodeLimit)
            || truncationReasons.contains(.timeLimit)
            || truncationReasons.contains(.cancelled)
    }

    mutating func checkGlobalStop() -> Bool {
        if cancelFlag.isSet {
            truncationReasons.insert(.cancelled)
            return true
        }
        if visitedNodeCount >= maxVisitedNodes {
            truncationReasons.insert(.nodeLimit)
            return true
        }
        if clock.now() >= deadline {
            truncationReasons.insert(.timeLimit)
            return true
        }
        return false
    }
}

private final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}
