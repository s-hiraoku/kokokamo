import ApplicationServices
import CoreGraphics
import Foundation

/// アクセシビリティ権限の確認ヘルパー。
public enum AccessibilityPermissionChecker {
    /// 現在のプロセスがアクセシビリティ権限を付与されているかを返す（プロンプトは表示しない）。
    public static func isProcessTrusted() -> Bool {
        AXIsProcessTrusted()
    }
}

/// `CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)` で
/// 画面上の可視ウィンドウを前面順（Zオーダー昇順）に取得するプロバイダ。
public struct CGWindowListProvider: WindowListProviding {
    public typealias RawWindowListQuery = @Sendable () -> [[String: Any]]

    private let query: RawWindowListQuery

    public init(query: @escaping RawWindowListQuery = { CGWindowListProvider.defaultSystemQuery() }) {
        self.query = query
    }

    public func visibleWindows() -> [WindowInfo] {
        query().compactMap(Self.parseWindowInfo(from:))
    }

    public static func defaultSystemQuery() -> [[String: Any]] {
        guard let rawList = CGWindowListCopyWindowInfo(
            .optionOnScreenOnly,
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }
        return rawList
    }

    static func parseWindowInfo(from dict: [String: Any]) -> WindowInfo? {
        guard let windowNumber = (dict[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              let ownerPID = (dict[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
              let cgRect = CGRect(dictionaryRepresentation: boundsDict) else {
            return nil
        }

        let bounds = QuartzRect(
            x: Double(cgRect.origin.x),
            y: Double(cgRect.origin.y),
            width: Double(cgRect.width),
            height: Double(cgRect.height)
        )
        let ownerName = dict[kCGWindowOwnerName as String] as? String
        let title = dict[kCGWindowName as String] as? String
        let layer = (dict[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
        let alpha = (dict[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
        let isOnscreen = (dict[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true

        return WindowInfo(
            windowID: windowNumber,
            ownerPID: ownerPID,
            ownerName: ownerName,
            title: title,
            bounds: bounds,
            layer: layer,
            alpha: alpha,
            isOnscreen: isOnscreen
        )
    }
}

/// 実機の `AXUIElement` をラップする遅延評価ノード。
public final class AXUIElementNode: AccessibilityNode, @unchecked Sendable {
    public let element: AXUIElement

    private static let batchAttributeNames: [String] = [
        kAXRoleAttribute,
        kAXSubroleAttribute,
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXPositionAttribute,
        kAXSizeAttribute,
        kAXEnabledAttribute,
        kAXHiddenAttribute,
    ]

    private let messagingTimeout: TimeInterval

    /// `AXUIElementSetMessagingTimeout` は設定した参照にしか効かないため、ノードごとに適用する。
    public init(element: AXUIElement, messagingTimeout: TimeInterval = 0.05) {
        self.element = element
        self.messagingTimeout = messagingTimeout
        AXUIElementSetMessagingTimeout(element, Float(max(messagingTimeout, 0.01)))
    }

    public func readAttributes() -> AccessibilityNodeSnapshot {
        readAttributes(shouldStop: { false })
    }

    /// `shouldStop` が真になった後は個別属性の問い合わせを行わず、未取得の属性は欠落扱いにする。
    func readAttributes(shouldStop: () -> Bool) -> AccessibilityNodeSnapshot {
        var valuesRef: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(
            element,
            Self.batchAttributeNames as CFArray,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &valuesRef
        )

        if status == .success, let values = valuesRef as? [AnyObject], values.count == Self.batchAttributeNames.count {
            let role = Self.extractString(values[0]) ?? ""
            let subrole = Self.extractString(values[1])
            let title = Self.extractString(values[2])
            let label = Self.extractString(values[3])
            let position = Self.extractPoint(values[4])
            let size = Self.extractSize(values[5])
            let isEnabled = Self.extractBool(values[6])
            let isHidden = Self.extractBool(values[7])
            let frame = Self.makeQuartzRect(position: position, size: size)

            return AccessibilityNodeSnapshot(
                role: role,
                subrole: subrole,
                title: title,
                label: label,
                frame: frame,
                isEnabled: isEnabled,
                isHidden: isHidden
            )
        }

        // 一括取得に非対応なアプリ向けフォールバック。
        func copyUnlessStopped(_ attribute: String) -> AnyObject? {
            shouldStop() ? nil : copyAttribute(attribute)
        }
        let role = copyUnlessStopped(kAXRoleAttribute).flatMap(Self.extractString) ?? ""
        let subrole = copyUnlessStopped(kAXSubroleAttribute).flatMap(Self.extractString)
        let title = copyUnlessStopped(kAXTitleAttribute).flatMap(Self.extractString)
        let label = copyUnlessStopped(kAXDescriptionAttribute).flatMap(Self.extractString)
        let position = copyUnlessStopped(kAXPositionAttribute).flatMap(Self.extractPoint)
        let size = copyUnlessStopped(kAXSizeAttribute).flatMap(Self.extractSize)
        let isEnabled = copyUnlessStopped(kAXEnabledAttribute).flatMap(Self.extractBool)
        let isHidden = copyUnlessStopped(kAXHiddenAttribute).flatMap(Self.extractBool)
        let frame = Self.makeQuartzRect(position: position, size: size)

        return AccessibilityNodeSnapshot(
            role: role,
            subrole: subrole,
            title: title,
            label: label,
            frame: frame,
            isEnabled: isEnabled,
            isHidden: isHidden
        )
    }

    public func readActions() -> Set<String> {
        var actionsRef: CFArray?
        let status = AXUIElementCopyActionNames(element, &actionsRef)
        guard status == .success, let names = actionsRef as? [String] else {
            return []
        }
        return Set(names)
    }

    public func children() -> [any AccessibilityNode] {
        // テーブルやリスト等では画面内要素だけ返す AXVisibleChildren を優先して IPC コストを抑える。
        if let visible = copyElementsAttribute(kAXVisibleChildrenAttribute), !visible.isEmpty {
            return visible.map(makeChild)
        }
        if let allChildren = copyElementsAttribute(kAXChildrenAttribute) {
            return allChildren.map(makeChild)
        }
        return []
    }

    private func makeChild(_ child: AXUIElement) -> AXUIElementNode {
        AXUIElementNode(element: child, messagingTimeout: messagingTimeout)
    }

    private func copyAttribute(_ attribute: String) -> AnyObject? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success else { return nil }
        return value
    }

    private func copyElementsAttribute(_ attribute: String) -> [AXUIElement]? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let elements = value as? [AXUIElement] else {
            return nil
        }
        return elements
    }

    private static func isAXErrorValue(_ object: AnyObject) -> Bool {
        guard CFGetTypeID(object) == AXValueGetTypeID() else { return false }
        let axValue = object as! AXValue
        return AXValueGetType(axValue) == .axError
    }

    private static func extractString(_ object: AnyObject) -> String? {
        guard !isAXErrorValue(object) else { return nil }
        return object as? String
    }

    private static func extractBool(_ object: AnyObject) -> Bool? {
        guard !isAXErrorValue(object) else { return nil }
        guard CFGetTypeID(object) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue((object as! CFBoolean))
    }

    private static func extractPoint(_ object: AnyObject) -> CGPoint? {
        guard CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
        let axValue = object as! AXValue
        guard AXValueGetType(axValue) == .cgPoint else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
        return point
    }

    private static func extractSize(_ object: AnyObject) -> CGSize? {
        guard CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
        let axValue = object as! AXValue
        guard AXValueGetType(axValue) == .cgSize else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else { return nil }
        return size
    }

    private static func makeQuartzRect(position: CGPoint?, size: CGSize?) -> QuartzRect? {
        guard let position, let size else { return nil }
        return QuartzRect(
            x: Double(position.x),
            y: Double(position.y),
            width: Double(size.width),
            height: Double(size.height)
        )
    }
}

/// 実機の `AXUIElement` を使って PID 単位でウィンドウ要素を取得し、
/// `CGWindowList` のウィンドウ ID に対応づけるプロバイダ。
public struct AXUIElementTreeProvider: AccessibilityTreeProviding {
    public let messagingTimeout: TimeInterval

    /// メニューバー／ステータスバー／ポップアップメニューとみなすウィンドウレイヤーの下限。
    private static let menuBarLayerThreshold = Int(CGWindowLevelForKey(.mainMenuWindow))

    public init(messagingTimeout: TimeInterval = 0.05) {
        self.messagingTimeout = messagingTimeout
    }

    public func rootNodesByWindowID(
        ownerPID: Int32,
        targetWindows: [WindowInfo],
        ownerWindows: [WindowInfo],
        searchBounds: QuartzRect,
        shouldStop: () -> Bool
    ) -> [UInt32: [any AccessibilityNode]] {
        guard !targetWindows.isEmpty else { return [:] }

        let appElement = AXUIElementCreateApplication(ownerPID)
        AXUIElementSetMessagingTimeout(appElement, Float(max(messagingTimeout, 0.01)))

        var result: [UInt32: [any AccessibilityNode]] = [:]

        let targetIDs = Set(targetWindows.map(\.windowID))
        let hasNormalTarget = targetWindows.contains { $0.layer < Self.menuBarLayerThreshold }
        let menuTargets = targetWindows.filter { $0.layer >= Self.menuBarLayerThreshold }

        if hasNormalTarget, !shouldStop() {
            let axWindowNodes = fetchWindowNodes(for: appElement, shouldStop: shouldStop)
            var descriptors: [AXWindowDescriptor] = []
            for (index, node) in axWindowNodes.enumerated() {
                // 途中で打ち切った対応付けは誤割り当てになり得るため、ルートを返さない。
                if shouldStop() { return [:] }
                let attrs = node.readAttributes(shouldStop: shouldStop)
                descriptors.append(AXWindowDescriptor(
                    index: index,
                    frame: attrs.frame,
                    title: attrs.title,
                    subrole: attrs.subrole
                ))
            }
            // 探索対象外（遮蔽・範囲外）のウィンドウも対応付けに含め、
            // その AXWindow が探索対象のウィンドウへ再割り当てされないようにする。
            let mapping = AXWindowMatcher.match(
                axWindows: descriptors,
                to: ownerWindows.filter { $0.layer < Self.menuBarLayerThreshold },
                searchBounds: searchBounds
            )
            for (windowID, axIndices) in mapping where targetIDs.contains(windowID) {
                result[windowID] = axIndices.map { axWindowNodes[$0] }
            }
        }

        if !menuTargets.isEmpty {
            let menuRoots = fetchMenuRootNodes(for: appElement, shouldStop: shouldStop)
            if !menuRoots.isEmpty, let primaryMenuWindow = menuTargets.first {
                result[primaryMenuWindow.windowID, default: []].append(contentsOf: menuRoots)
            }
        }

        return result
    }

    private func fetchWindowNodes(
        for appElement: AXUIElement,
        shouldStop: () -> Bool
    ) -> [AXUIElementNode] {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value)
        if status == .success, let elements = value as? [AXUIElement], !elements.isEmpty {
            return elements.map { AXUIElementNode(element: $0, messagingTimeout: messagingTimeout) }
        }

        if shouldStop() { return [] }

        var focused: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focused) == .success,
           let focusedElement = focused,
           CFGetTypeID(focusedElement) == AXUIElementGetTypeID() {
            return [AXUIElementNode(
                element: focusedElement as! AXUIElement,
                messagingTimeout: messagingTimeout
            )]
        }

        return []
    }

    private func fetchMenuRootNodes(
        for appElement: AXUIElement,
        shouldStop: () -> Bool
    ) -> [AXUIElementNode] {
        var roots: [AXUIElementNode] = []
        for attribute in [kAXMenuBarAttribute, kAXExtrasMenuBarAttribute] {
            if shouldStop() { break }
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, attribute as CFString, &value) == .success,
               let element = value,
               CFGetTypeID(element) == AXUIElementGetTypeID() {
                roots.append(AXUIElementNode(
                    element: element as! AXUIElement,
                    messagingTimeout: messagingTimeout
                ))
            }
        }
        return roots
    }
}

/// `AXWindow` の属性要約（`CGWindow` との対応付けロジックを単体テスト可能にするための構造体）。
struct AXWindowDescriptor: Equatable, Sendable {
    let index: Int
    let frame: QuartzRect?
    let title: String?
    var subrole: String? = nil
}

/// 同一 PID の `AXWindow` 群と `CGWindowList` の `WindowInfo` 群を、
/// 位置・サイズ・タイトルの一致度で対応付ける純粋ロジック。
enum AXWindowMatcher {
    static let exactFrameTolerance: Double = 4.0
    /// 通常ウィンドウを矩形のずれ込みで対応付ける際に必要な重なりの下限。
    static let standardWindowMinimumIoU: Double = 0.9

    static func match(
        axWindows: [AXWindowDescriptor],
        to cgWindows: [WindowInfo],
        searchBounds: QuartzRect
    ) -> [UInt32: [Int]] {
        guard !axWindows.isEmpty, !cgWindows.isEmpty else { return [:] }

        var mapping: [UInt32: [Int]] = [:]
        var claimedAXIndices: Set<Int> = []

        // 1. 矩形がほぼ一致する AXWindow を優先的に割り当てる（タイトル一致で同点解消）。
        for cgWindow in cgWindows {
            var bestAXIndex: Int?
            var bestScore = -Double.infinity

            for ax in axWindows where !claimedAXIndices.contains(ax.index) {
                guard let axFrame = ax.frame, !axFrame.isEmpty else { continue }
                guard isSameFrame(axFrame, cgWindow.bounds) else { continue }
                let delta = frameDelta(axFrame, cgWindow.bounds)

                var score = 100.0 - delta
                if let cgTitle = cgWindow.title, !cgTitle.isEmpty, ax.title == cgTitle {
                    score += 10.0
                }
                if score > bestScore {
                    bestScore = score
                    bestAXIndex = ax.index
                }
            }

            if let matched = bestAXIndex {
                claimedAXIndices.insert(matched)
                mapping[cgWindow.windowID, default: []].append(matched)
            }
        }

        // 2. 厳密一致しなかった残りの AXWindow は、検索範囲と交差する場合のみ重なりで割り当てる。
        //    シート・ポップオーバー等は最も重なりが大きい CGWindow へ追加する。
        //    通常ウィンドウは別の通常ウィンドウが割り当て済みの CGWindow へは追加せず、
        //    矩形が少しずれた未割当の CGWindow にのみ対応付ける。
        var occupiedWindowIDs = Set(mapping.keys)
        for ax in axWindows where !claimedAXIndices.contains(ax.index) {
            guard let axFrame = ax.frame, !axFrame.isEmpty, axFrame.intersects(searchBounds) else {
                continue
            }
            // CGWindow と同じ矩形で余った AXWindow は、シート等ではなく画面に出ていない別の通常ウィンドウ。
            if cgWindows.contains(where: { isSameFrame(axFrame, $0.bounds) }) {
                continue
            }
            var bestWindowID: UInt32?
            var bestIoU = 0.0
            let isStandardWindow = ax.subrole == kAXStandardWindowSubrole
            for cgWindow in cgWindows {
                if isStandardWindow, occupiedWindowIDs.contains(cgWindow.windowID) { continue }
                let iou = axFrame.intersectionOverUnion(with: cgWindow.bounds)
                if iou > bestIoU {
                    bestIoU = iou
                    bestWindowID = cgWindow.windowID
                }
            }
            let minimumIoU = isStandardWindow ? Self.standardWindowMinimumIoU : 0.1
            if let bestWindowID, bestIoU > minimumIoU {
                if isStandardWindow {
                    occupiedWindowIDs.insert(bestWindowID)
                }
                claimedAXIndices.insert(ax.index)
                mapping[bestWindowID, default: []].append(ax.index)
            }
        }

        return mapping
    }

    private static func frameDelta(_ lhs: QuartzRect, _ rhs: QuartzRect) -> Double {
        max(
            abs(lhs.x - rhs.x),
            abs(lhs.y - rhs.y),
            abs(lhs.width - rhs.width),
            abs(lhs.height - rhs.height)
        )
    }

    private static func isSameFrame(_ lhs: QuartzRect, _ rhs: QuartzRect) -> Bool {
        frameDelta(lhs, rhs) <= exactFrameTolerance
    }
}

public extension UIElementSearchEngine {
    /// 実環境向けの `CGWindowList` + `AXUIElement` 構成でエンジンを生成する。
    static func makeSystemDefault(
        configuration: UIElementSearchConfiguration = UIElementSearchConfiguration()
    ) -> UIElementSearchEngine {
        UIElementSearchEngine(
            configuration: configuration,
            windowListProvider: CGWindowListProvider(),
            accessibilityProvider: AXUIElementTreeProvider(
                messagingTimeout: configuration.axMessagingTimeout
            )
        )
    }
}
