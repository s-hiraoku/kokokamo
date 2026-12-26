import Foundation
import XCTest
@testable import KokokamoCore

// MARK: - Test Doubles

private final class MockAXNode: AccessibilityNode, @unchecked Sendable {
    let snapshot: AccessibilityNodeSnapshot
    let actions: Set<String>
    private let childNodes: [MockAXNode]
    private let onReadAttributes: (@Sendable () -> Void)?
    private let onChildrenCalled: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var _readAttributesCount = 0
    private var _childrenCallCount = 0

    var readAttributesCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _readAttributesCount
    }

    var childrenCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _childrenCallCount
    }

    init(
        role: String,
        subrole: String? = nil,
        title: String? = nil,
        label: String? = nil,
        frame: QuartzRect? = nil,
        isEnabled: Bool? = true,
        isHidden: Bool? = nil,
        actions: Set<String> = [],
        children: [MockAXNode] = [],
        onReadAttributes: (@Sendable () -> Void)? = nil,
        onChildrenCalled: (@Sendable () -> Void)? = nil
    ) {
        self.snapshot = AccessibilityNodeSnapshot(
            role: role,
            subrole: subrole,
            title: title,
            label: label,
            frame: frame,
            isEnabled: isEnabled,
            isHidden: isHidden
        )
        self.actions = actions
        self.childNodes = children
        self.onReadAttributes = onReadAttributes
        self.onChildrenCalled = onChildrenCalled
    }

    func readAttributes() -> AccessibilityNodeSnapshot {
        lock.lock()
        _readAttributesCount += 1
        lock.unlock()
        onReadAttributes?()
        return snapshot
    }

    func readActions() -> Set<String> {
        actions
    }

    func children() -> [any AccessibilityNode] {
        lock.lock()
        _childrenCallCount += 1
        lock.unlock()
        onChildrenCalled?()
        return childNodes
    }
}

private struct MockWindowListProvider: WindowListProviding {
    let windows: [WindowInfo]
    let onQuery: (@Sendable () -> Void)?

    init(windows: [WindowInfo], onQuery: (@Sendable () -> Void)? = nil) {
        self.windows = windows
        self.onQuery = onQuery
    }

    func visibleWindows() -> [WindowInfo] {
        onQuery?()
        return windows
    }
}

private struct MockAccessibilityTreeProvider: AccessibilityTreeProviding {
    let rootsByWindowID: [UInt32: [MockAXNode]]
    let onQuery: (@Sendable (Int32) -> Void)?

    init(
        rootsByWindowID: [UInt32: [MockAXNode]],
        onQuery: (@Sendable (Int32) -> Void)? = nil
    ) {
        self.rootsByWindowID = rootsByWindowID
        self.onQuery = onQuery
    }

    func rootNodesByWindowID(
        ownerPID: Int32,
        targetWindows: [WindowInfo],
        ownerWindows: [WindowInfo],
        searchBounds: QuartzRect,
        shouldStop: () -> Bool
    ) -> [UInt32: [any AccessibilityNode]] {
        onQuery?(ownerPID)
        var result: [UInt32: [any AccessibilityNode]] = [:]
        for window in targetWindows {
            if let nodes = rootsByWindowID[window.windowID] {
                result[window.windowID] = nodes
            }
        }
        return result
    }
}

private struct ProbingTreeProvider: AccessibilityTreeProviding {
    let probe: @Sendable ([WindowInfo], [WindowInfo], () -> Bool) -> Void

    func rootNodesByWindowID(
        ownerPID: Int32,
        targetWindows: [WindowInfo],
        ownerWindows: [WindowInfo],
        searchBounds: QuartzRect,
        shouldStop: () -> Bool
    ) -> [UInt32: [any AccessibilityNode]] {
        probe(targetWindows, ownerWindows, shouldStop)
        return [:]
    }
}

private final class StepClock:MonotonicClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval
    private let autoAdvancePerNowCall: TimeInterval

    init(start: TimeInterval = 0, autoAdvancePerNowCall: TimeInterval = 0) {
        self.current = start
        self.autoAdvancePerNowCall = autoAdvancePerNowCall
    }

    func advance(by delta: TimeInterval) {
        lock.lock()
        current += delta
        lock.unlock()
    }

    func now() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        let value = current
        current += autoAdvancePerNowCall
        return value
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ initial: Bool = false) {
        self.value = initial
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

// MARK: - UIElementSearchEngineTests

final class UIElementSearchEngineTests: XCTestCase {
    private let mainDisplay = DisplayInfo(
        uuid: "MAIN",
        frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
        backingScaleFactor: 2.0,
        isMain: true
    )

    private let rightDisplay = DisplayInfo(
        uuid: "RIGHT",
        frame: QuartzRect(x: 1440, y: 0, width: 1920, height: 1080),
        backingScaleFactor: 1.0,
        isMain: false
    )

    private let leftDisplay = DisplayInfo(
        uuid: "LEFT",
        frame: QuartzRect(x: -1920, y: 0, width: 1920, height: 1080),
        backingScaleFactor: 1.0,
        isMain: false
    )

    // MARK: - Role Filtering & Excluded Subtrees

    func testRoleFilterIncludesTargetRolesAndExcludesSlidersScrollbarsAndStaticElements() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 100,
            bounds: QuartzRect(x: 0, y: 0, width: 1200, height: 800)
        )

        let targetRoles = [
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

        var children: [MockAXNode] = targetRoles.enumerated().map { idx, role in
            let row = idx / 5
            let col = idx % 5
            return MockAXNode(
                role: role,
                title: role,
                frame: QuartzRect(x: Double(100 + col * 100), y: Double(100 + row * 60), width: 80, height: 30),
                isEnabled: role == "AXLink" ? nil : true, // AXEnabled が nil でも有効扱い
                actions: ["AXPress"]
            )
        }

        // 対象外ロール（およびその内部ボタンが巻き込まれないことも検証）
        children.append(contentsOf: [
            MockAXNode(
                role: "AXSlider",
                title: "Volume",
                frame: QuartzRect(x: 100, y: 300, width: 150, height: 24),
                children: [
                    MockAXNode(
                        role: "AXButton",
                        title: "SliderInternalThumb",
                        frame: QuartzRect(x: 140, y: 300, width: 20, height: 24),
                        actions: ["AXPress"]
                    ),
                ]
            ),
            MockAXNode(
                role: "AXScrollBar",
                title: "VScroll",
                frame: QuartzRect(x: 260, y: 300, width: 16, height: 120),
                children: [
                    MockAXNode(
                        role: "AXButton",
                        title: "ScrollArrow",
                        frame: QuartzRect(x: 260, y: 300, width: 16, height: 16),
                        actions: ["AXPress"]
                    ),
                ]
            ),
            MockAXNode(
                role: "AXSplitter",
                title: "Divider",
                frame: QuartzRect(x: 290, y: 300, width: 10, height: 120)
            ),
            MockAXNode(
                role: "AXStaticText",
                title: "Label",
                frame: QuartzRect(x: 320, y: 300, width: 80, height: 24)
            ),
            MockAXNode(
                role: "AXButton",
                title: "DisabledButton",
                frame: QuartzRect(x: 420, y: 300, width: 80, height: 30),
                isEnabled: false,
                actions: ["AXPress"]
            ),
            MockAXNode(
                role: "AXButton",
                title: "HiddenButton",
                frame: QuartzRect(x: 520, y: 300, width: 80, height: 30),
                isEnabled: true,
                isHidden: true,
                actions: ["AXPress"]
            ),
        ])

        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: children)
        let engine = UIElementSearchEngine(
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 350, y: 200),
            displays: [mainDisplay],
            overrideInitialRadius: 500
        ))

        let foundTitles = Set(result.candidates.compactMap(\.title))
        XCTAssertEqual(foundTitles, Set(targetRoles))
        XCTAssertFalse(foundTitles.contains("Volume"))
        XCTAssertFalse(foundTitles.contains("SliderInternalThumb"))
        XCTAssertFalse(foundTitles.contains("ScrollArrow"))
        XCTAssertFalse(foundTitles.contains("DisabledButton"))
        XCTAssertFalse(foundTitles.contains("HiddenButton"))
    }

    // MARK: - Size Lower & Upper Limits

    func testSizeFilterExcludesTooSmallAndTooLargeElements() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 100,
            bounds: QuartzRect(x: 0, y: 0, width: 1000, height: 700)
        )

        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [
            // 小さすぎ（幅不足）
            MockAXNode(role: "AXButton", title: "TooNarrow", frame: QuartzRect(x: 400, y: 300, width: 4, height: 24)),
            // 小さすぎ（高さ不足）
            MockAXNode(role: "AXButton", title: "TooShort", frame: QuartzRect(x: 420, y: 300, width: 40, height: 5)),
            // 大きすぎ（ウィンドウ全体カバー）
            MockAXNode(role: "AXButton", title: "WholeWindow", frame: QuartzRect(x: 10, y: 10, width: 960, height: 660)),
            // 大きすぎ（面積上限超過: 650 x 500 = 325,000 > 300,000）
            MockAXNode(role: "AXTextArea", title: "HugeArea", frame: QuartzRect(x: 100, y: 100, width: 650, height: 500)),
            // 許容: 細長い検索バー（800 x 32 = 25,600）
            MockAXNode(role: "AXSearchField", title: "AddressBar", frame: QuartzRect(x: 100, y: 320, width: 800, height: 32)),
            // 許容: 小さめトグル（12 x 12）
            MockAXNode(role: "AXDisclosureTriangle", title: "Triangle", frame: QuartzRect(x: 500, y: 370, width: 12, height: 12)),
            // 許容: 通常ボタン
            MockAXNode(role: "AXButton", title: "NormalOK", frame: QuartzRect(x: 500, y: 400, width: 80, height: 30)),
        ])

        let engine = UIElementSearchEngine(
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 500, y: 350),
            displays: [mainDisplay],
            overrideInitialRadius: 300
        ))

        let titles = Set(result.candidates.compactMap(\.title))
        XCTAssertEqual(titles, ["AddressBar", "Triangle", "NormalOK"])
    }

    // MARK: - Multi-Display, Non-Frontmost Windows, Overlay Exclusion & Occlusion

    func testMultiDisplayNonFrontmostWindowsBoundaryAndOcclusion() async {
        // Zオーダー 0: 自身のオーバーレイウィンドウ（除外対象：探索も遮蔽もしない）
        let ownOverlay = WindowInfo(
            windowID: 999,
            ownerPID: 999,
            title: "KokokamoOverlay",
            bounds: QuartzRect(x: 0, y: 0, width: 3360, height: 1080),
            layer: 25
        )
        // Zオーダー 1: メイン画面右寄りの前面ウィンドウ（PID 10）
        let frontWindow = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 1000, y: 100, width: 400, height: 500)
        )
        // Zオーダー 2: メイン画面の背面ウィンドウ（PID 20、一部が前面ウィンドウに隠れている）
        let backWindow = WindowInfo(
            windowID: 2,
            ownerPID: 20,
            bounds: QuartzRect(x: 900, y: 100, width: 500, height: 500)
        )
        // Zオーダー 3: 右ディスプレイ上の非前面ウィンドウ（PID 30）
        let rightDisplayWindow = WindowInfo(
            windowID: 3,
            ownerPID: 30,
            bounds: QuartzRect(x: 1460, y: 150, width: 600, height: 500)
        )

        let frontRoot = MockAXNode(role: "AXWindow", frame: frontWindow.bounds, children: [
            MockAXNode(
                role: "AXButton",
                title: "FrontBtn",
                frame: QuartzRect(x: 1300, y: 280, width: 80, height: 30),
                actions: ["AXPress"]
            ),
        ])
        let backRoot = MockAXNode(role: "AXWindow", frame: backWindow.bounds, children: [
            // frontWindow (x: 1000..1400) に完全に隠れている
            MockAXNode(
                role: "AXButton",
                title: "OccludedBackBtn",
                frame: QuartzRect(x: 1100, y: 280, width: 80, height: 30),
                actions: ["AXPress"]
            ),
            // 左にはみ出していて中心も面積 70% も見えている（x: 910..1010, center 960 < 1000）
            MockAXNode(
                role: "AXButton",
                title: "VisibleBackBtn",
                frame: QuartzRect(x: 910, y: 280, width: 100, height: 30),
                actions: ["AXPress"]
            ),
        ])
        let rightRoot = MockAXNode(role: "AXWindow", frame: rightDisplayWindow.bounds, children: [
            // 画面境界（x=1440）を越えた隣ディスプレイ上のリンク
            MockAXNode(
                role: "AXLink",
                title: "AdjacentDisplayLink",
                frame: QuartzRect(x: 1480, y: 280, width: 100, height: 30),
                isEnabled: nil,
                actions: ["AXPress"]
            ),
        ])

        let engine = UIElementSearchEngine(
            windowListProvider: MockWindowListProvider(windows: [
                ownOverlay, frontWindow, backWindow, rightDisplayWindow,
            ]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [
                1: [frontRoot],
                2: [backRoot],
                3: [rightRoot],
            ])
        )

        // メイン画面右端（境界付近）を見ているケース
        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 1400, y: 295),
            displays: [mainDisplay, rightDisplay],
            overrideInitialRadius: 500,
            excludedWindowIDs: [999]
        ))

        let titles = result.candidates.compactMap(\.title)
        XCTAssertEqual(titles, ["FrontBtn", "AdjacentDisplayLink", "VisibleBackBtn"])
        XCTAssertFalse(titles.contains("OccludedBackBtn"))
    }

    func testScrollAreaClipsScrolledOutElements() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 800, height: 600)
        )
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [
            MockAXNode(
                role: "AXScrollArea",
                frame: QuartzRect(x: 50, y: 50, width: 400, height: 200),
                children: [
                    MockAXNode(
                        role: "AXButton",
                        title: "InsideViewport",
                        frame: QuartzRect(x: 100, y: 120, width: 80, height: 30),
                        actions: ["AXPress"]
                    ),
                    // スクロール領域（y: 50..250）の外にはみ出している要素
                    MockAXNode(
                        role: "AXButton",
                        title: "ScrolledBelowViewport",
                        frame: QuartzRect(x: 100, y: 280, width: 80, height: 30),
                        actions: ["AXPress"]
                    ),
                ]
            ),
        ])

        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(minimumCandidateCount: 1),
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 140, y: 200),
            displays: [mainDisplay],
            overrideInitialRadius: 300
        ))

        XCTAssertEqual(result.candidates.compactMap(\.title), ["InsideViewport"])
    }

    // MARK: - Parent-Child Deduplication

    func testParentChildOverlapKeepsPressableOneOnly() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 1000, height: 800)
        )

        // ケース 1: 親が AXLink（アクションなし）、子が AXButton（AXPress あり）で同一位置 -> 子だけ残す
        let parentLinkChildButton = MockAXNode(
            role: "AXLink",
            title: "WrapperLink",
            frame: QuartzRect(x: 100, y: 100, width: 100, height: 32),
            actions: [],
            children: [
                MockAXNode(
                    role: "AXButton",
                    title: "InnerPressableButton",
                    frame: QuartzRect(x: 102, y: 101, width: 96, height: 30),
                    actions: ["AXPress"]
                ),
            ]
        )

        // ケース 2: 親が AXButton（AXPress あり）、子が AXTextField（アクションなし）で同一位置 -> 親だけ残す
        let parentButtonChildField = MockAXNode(
            role: "AXButton",
            title: "OuterPressableButton",
            frame: QuartzRect(x: 300, y: 100, width: 120, height: 32),
            actions: ["AXPress"],
            children: [
                MockAXNode(
                    role: "AXTextField",
                    title: "InnerNonPressableField",
                    frame: QuartzRect(x: 300, y: 100, width: 120, height: 32),
                    actions: []
                ),
            ]
        )

        // ケース 3: 親が広い AXComboBox、右端に小さいドロップダウン AXButton（位置が重ならない）-> 両方残す
        let comboWithEdgeButton = MockAXNode(
            role: "AXComboBox",
            title: "SearchCombo",
            frame: QuartzRect(x: 100, y: 220, width: 220, height: 30),
            actions: [],
            children: [
                MockAXNode(
                    role: "AXButton",
                    title: "ComboDropdown",
                    frame: QuartzRect(x: 296, y: 220, width: 24, height: 30),
                    actions: ["AXPress"]
                ),
            ]
        )

        let root = MockAXNode(
            role: "AXWindow",
            frame: window.bounds,
            children: [parentLinkChildButton, parentButtonChildField, comboWithEdgeButton]
        )

        let engine = UIElementSearchEngine(
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 220, y: 160),
            displays: [mainDisplay],
            overrideInitialRadius: 400
        ))

        let titles = Set(result.candidates.compactMap(\.title))
        XCTAssertEqual(titles, ["InnerPressableButton", "OuterPressableButton", "SearchCombo", "ComboDropdown"])
    }

    // MARK: - Frontmost Z-Order Priority

    func testOverlappingElementsAcrossWindowsPreferFrontmostZOrder() async {
        // 前面ウィンドウ（z=0, x: 100..240）が背面要素の半分未満しか覆わず遮蔽判定を通過する場合でも、
        // 同一位置に重なる別要素同士（IoU = 70/100 = 0.70）では前面（z=0）が優先されることを検証する。
        let frontWindow = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 100, y: 100, width: 140, height: 200)
        )
        let backWindow = WindowInfo(
            windowID: 2,
            ownerPID: 20,
            bounds: QuartzRect(x: 100, y: 100, width: 600, height: 400)
        )

        let frontRoot = MockAXNode(role: "AXWindow", frame: frontWindow.bounds, children: [
            MockAXNode(
                role: "AXButton",
                title: "FrontZ0Button",
                frame: QuartzRect(x: 190, y: 200, width: 80, height: 40), // x: 190..270, center (230, 220)
                actions: ["AXPress"]
            ),
        ])
        let backRoot = MockAXNode(role: "AXWindow", frame: backWindow.bounds, children: [
            MockAXNode(
                role: "AXButton",
                title: "BackZ1Button",
                // x: 200..290, center (245, 220) は frontWindow (100..240) の外、遮蔽率は 40/90 = 44.4% < 50%
                // FrontZ0Button との IoU = 70 / 100 = 0.70 -> 同一位置重複として前面優先が働く
                frame: QuartzRect(x: 200, y: 200, width: 90, height: 40),
                actions: ["AXPress"]
            ),
        ])

        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(minimumCandidateCount: 1),
            windowListProvider: MockWindowListProvider(windows: [frontWindow, backWindow]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [
                1: [frontRoot],
                2: [backRoot],
            ])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 240, y: 220),
            displays: [mainDisplay],
            overrideInitialRadius: 200
        ))

        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.title, "FrontZ0Button")
        XCTAssertEqual(result.candidates.first?.windowZIndex, 0)
    }

    // MARK: - Distance Sorting

    func testCandidatesAreSortedByDistanceFromGazeCenter() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 1200, height: 800)
        )
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [
            MockAXNode(role: "AXButton", title: "Far", frame: QuartzRect(x: 700, y: 400, width: 40, height: 20)),     // center (720, 410), dist 220
            MockAXNode(role: "AXButton", title: "Nearest", frame: QuartzRect(x: 490, y: 400, width: 20, height: 20)), // center (500, 410), dist 10
            MockAXNode(role: "AXButton", title: "Middle", frame: QuartzRect(x: 580, y: 400, width: 40, height: 20)),  // center (600, 410), dist 100.5
        ])

        let engine = UIElementSearchEngine(
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 500, y: 400),
            displays: [mainDisplay],
            overrideInitialRadius: 300
        ))

        XCTAssertEqual(result.candidates.compactMap(\.title), ["Nearest", "Middle", "Far"])
        XCTAssertFalse(result.didExpandSearchRange)
        XCTAssertEqual(result.expansionStage, 0)
        XCTAssertTrue(zip(result.candidates, result.candidates.dropFirst()).allSatisfy {
            $0.distanceFromGaze <= $1.distanceFromGaze
        })
    }

    // MARK: - Progressive Search Range Expansion

    func testProgressiveExpansionTriggersWhenInitialRadiusHasNoOrFewCandidates() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 1440, height: 900)
        )
        // 推定視線 (200, 200)、初期半径 150 -> 初期範囲内は 0 件
        // 距離 200 (1.5x=225内) に 1 件、距離 320 (2.25x=337.5内) に 2 件、距離 700 (画面全体) に 2 件
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [
            MockAXNode(role: "AXButton", title: "Stage1Btn", frame: QuartzRect(x: 380, y: 185, width: 40, height: 30)),    // center (400, 200), dist 200
            MockAXNode(role: "AXButton", title: "Stage2BtnA", frame: QuartzRect(x: 500, y: 185, width: 40, height: 30)),   // center (520, 200), dist 320
            MockAXNode(role: "AXButton", title: "Stage2BtnB", frame: QuartzRect(x: 180, y: 505, width: 40, height: 30)),   // center (200, 520), dist 320
            MockAXNode(role: "AXButton", title: "FarCornerBtn", frame: QuartzRect(x: 1200, y: 700, width: 40, height: 30)),
        ])

        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(
                minimumCandidateCount: 3,
                expansionMultipliers: [1.0, 1.5, 2.25]
            ),
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 200, y: 200),
            displays: [mainDisplay],
            overrideInitialRadius: 150
        ))

        XCTAssertTrue(result.didExpandSearchRange)
        XCTAssertEqual(result.initialSearchRadius, 150, accuracy: 1e-6)
        XCTAssertEqual(result.expansionStage, 2)
        XCTAssertEqual(result.usedSearchRadius, 337.5, accuracy: 1e-6)
        XCTAssertEqual(result.candidates.compactMap(\.title), ["Stage1Btn", "Stage2BtnA", "Stage2BtnB"])
    }

    func testProgressiveExpansionReachesFullDisplayWhenFewCandidatesExist() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 1440, height: 900)
        )
        // 右下隅にだけ 1 件あるケース（初期半径 200、1.5x=300、2.25x=450 でも届かず画面全体拡張で拾う）
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [
            MockAXNode(role: "AXButton", title: "BottomRightOnly", frame: QuartzRect(x: 1300, y: 800, width: 80, height: 30)),
        ])

        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(
                minimumCandidateCount: 3,
                expansionMultipliers: [1.0, 1.5, 2.25],
                expandToFullDisplay: true
            ),
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 100, y: 100),
            displays: [mainDisplay],
            overrideInitialRadius: 200
        ))

        XCTAssertTrue(result.didExpandSearchRange)
        XCTAssertEqual(result.expansionStage, 3)
        XCTAssertEqual(result.candidates.compactMap(\.title), ["BottomRightOnly"])
    }

    // MARK: - Spatial Pruning

    func testSpatialPruningSkipsOutOfRangeContainerChildren() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 1440, height: 900)
        )

        let farContainer = MockAXNode(
            role: "AXGroup",
            frame: QuartzRect(x: 1000, y: 700, width: 400, height: 180),
            children: [
                MockAXNode(role: "AXButton", title: "UnvisitedFarBtn", frame: QuartzRect(x: 1100, y: 750, width: 80, height: 30)),
            ]
        )
        let nearContainer = MockAXNode(
            role: "AXGroup",
            frame: QuartzRect(x: 100, y: 100, width: 300, height: 200),
            children: [
                MockAXNode(role: "AXButton", title: "NearA", frame: QuartzRect(x: 120, y: 120, width: 60, height: 30)),
                MockAXNode(role: "AXButton", title: "NearB", frame: QuartzRect(x: 200, y: 120, width: 60, height: 30)),
                MockAXNode(role: "AXButton", title: "NearC", frame: QuartzRect(x: 280, y: 120, width: 60, height: 30)),
            ]
        )
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [farContainer, nearContainer])

        let engine = UIElementSearchEngine(
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 230, y: 135),
            displays: [mainDisplay],
            overrideInitialRadius: 200
        ))

        XCTAssertEqual(Set(result.candidates.compactMap(\.title)), ["NearA", "NearB", "NearC"])
        XCTAssertEqual(farContainer.childrenCallCount, 0, "範囲外の親コンテナは子要素を問い合わせず枝刈りされるべき")
        XCTAssertEqual(nearContainer.childrenCallCount, 1)
    }

    // MARK: - Depth, Visited Node, and Time Limits

    func testDepthLimitStopsDeepBranchWithoutFreezingAndReturnsCollectedCandidates() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 1000, height: 800)
        )

        // 深さ 25 の深い木を作成し、最深部にボタンを配置
        var deepNode = MockAXNode(
            role: "AXButton",
            title: "TooDeepButton",
            frame: QuartzRect(x: 200, y: 200, width: 80, height: 30)
        )
        for _ in 0..<25 {
            deepNode = MockAXNode(
                role: "AXGroup",
                frame: QuartzRect(x: 150, y: 150, width: 200, height: 200),
                children: [deepNode]
            )
        }

        // 浅い兄弟ブランチのボタン（深さ 2）は取得される
        let shallowButton = MockAXNode(
            role: "AXButton",
            title: "ShallowButton",
            frame: QuartzRect(x: 250, y: 250, width: 80, height: 30)
        )
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [deepNode, shallowButton])

        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(
                minimumCandidateCount: 1,
                maxDepth: 5
            ),
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 250, y: 250),
            displays: [mainDisplay],
            overrideInitialRadius: 300
        ))

        XCTAssertTrue(result.truncationReasons.contains(.depthLimit))
        XCTAssertTrue(result.wasTruncated)
        XCTAssertEqual(result.candidates.compactMap(\.title), ["ShallowButton"])
    }

    func testVisitedNodeLimitStopsPromptlyAndReturnsCollectedCandidates() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 1440, height: 900)
        )

        // 500 個のボタンを持つ巨大なウィンドウ
        let manyButtons = (0..<500).map { idx in
            let row = idx / 25
            let col = idx % 25
            return MockAXNode(
                role: "AXButton",
                title: "Btn\(idx)",
                frame: QuartzRect(x: Double(20 + col * 40), y: Double(20 + row * 32), width: 30, height: 24)
            )
        }
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: manyButtons)

        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(
                minimumCandidateCount: 100,
                maxVisitedNodes: 25
            ),
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 200, y: 200),
            displays: [mainDisplay],
            overrideInitialRadius: 800
        ))

        XCTAssertTrue(result.truncationReasons.contains(.nodeLimit))
        XCTAssertLessThanOrEqual(result.visitedNodeCount, 25)
        XCTAssertGreaterThan(result.candidates.count, 0)
        XCTAssertLessThan(result.candidates.count, 500)
        // ノード上限に達しているため余計な範囲拡張は行われない
        XCTAssertFalse(result.didExpandSearchRange)
    }

    func testTimeBudgetLimitStopsPromptlyAndReturnsPartialCandidates() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 1440, height: 900)
        )

        let clock = StepClock(start: 10.0)
        // 各ボタンの属性読み取りごとに 20ms 進める -> 100ms 予算なら 4〜5 ノードで時間切れ
        let slowButtons: [MockAXNode] = (0..<50).map { idx in
            let x = Double(100 + (idx % 10) * 60)
            let y = Double(100 + (idx / 10) * 50)
            return MockAXNode(
                role: "AXButton",
                title: "SlowBtn\(idx)",
                frame: QuartzRect(x: x, y: y, width: 40, height: 30),
                onReadAttributes: { clock.advance(by: 0.020) }
            )
        }
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: slowButtons)

        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(
                minimumCandidateCount: 20,
                timeBudget: 0.10
            ),
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]]),
            clock: clock
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 300, y: 200),
            displays: [mainDisplay],
            overrideInitialRadius: 500
        ))

        XCTAssertTrue(result.truncationReasons.contains(.timeLimit))
        XCTAssertGreaterThan(result.candidates.count, 0)
        XCTAssertLessThan(result.candidates.count, 50)
        XCTAssertGreaterThanOrEqual(result.elapsedTime, 0.10)
        XCTAssertFalse(result.didExpandSearchRange)
    }

    func testExpansionTruncationPreservesInitialStageCandidates() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let clock = StepClock(start: 0.0)

        // 初期半径 150 内には 1 件だけあり、拡張ステージに入った直後に時間上限に到達するシナリオ
        let initialBtn = MockAXNode(
            role: "AXButton",
            title: "InitialStageBtn",
            frame: QuartzRect(x: 200, y: 200, width: 80, height: 30),
            onReadAttributes: { clock.advance(by: 0.06) }
        )
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [initialBtn])

        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(
                minimumCandidateCount: 3,
                timeBudget: 0.10
            ),
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]]),
            clock: clock
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 240, y: 215),
            displays: [mainDisplay],
            overrideInitialRadius: 150
        ))

        XCTAssertTrue(result.didExpandSearchRange)
        XCTAssertTrue(result.truncationReasons.contains(.timeLimit))
        XCTAssertEqual(result.candidates.compactMap(\.title), ["InitialStageBtn"])
    }

    func testLeafAtDepthLimitIsNotReportedAsTruncated() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 1000, height: 800)
        )
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [
            MockAXNode(role: "AXButton", title: "Leaf", frame: QuartzRect(x: 250, y: 250, width: 80, height: 30)),
        ])
        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(minimumCandidateCount: 1, maxDepth: 1),
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 290, y: 265),
            displays: [mainDisplay],
            overrideInitialRadius: 300
        ))

        XCTAssertEqual(result.candidates.compactMap(\.title), ["Leaf"])
        XCTAssertFalse(result.wasTruncated)
    }

    func testStageMergeKeepsPressableRoleOverCloserParent() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 1000, height: 800)
        )
        let child = MockAXNode(role: "AXButton", title: "Child", frame: QuartzRect(x: 184, y: 90, width: 40, height: 20))
        let parent = MockAXNode(
            role: "AXTextField",
            title: "Parent",
            frame: QuartzRect(x: 180, y: 90, width: 40, height: 20),
            children: [child]
        )
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [parent])
        let engine = UIElementSearchEngine(
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 100, y: 100),
            displays: [mainDisplay],
            overrideInitialRadius: 100
        ))

        XCTAssertTrue(result.didExpandSearchRange)
        XCTAssertEqual(result.candidates.compactMap(\.title), ["Child"])
    }

    func testProviderReceivesOccludedWindowsForMatching() async {
        let bounds = QuartzRect(x: 0, y: 0, width: 800, height: 600)
        let front = WindowInfo(windowID: 1, ownerPID: 10, bounds: bounds)
        let back = WindowInfo(windowID: 2, ownerPID: 10, bounds: bounds)
        let queried = LockedFlag()
        let engine = UIElementSearchEngine(
            windowListProvider: MockWindowListProvider(windows: [front, back]),
            accessibilityProvider: ProbingTreeProvider { targets, owners, _ in
                queried.set(true)
                XCTAssertEqual(targets.map(\.windowID), [1])
                XCTAssertEqual(owners.map(\.windowID), [1, 2])
            }
        )

        _ = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 400, y: 300),
            displays: [mainDisplay]
        ))

        XCTAssertTrue(queried.get())
    }

    func testProviderCanObserveDeadlineDuringRootPreparation() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 800, height: 600)
        )
        let clock = StepClock()
        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(timeBudget: 0.10),
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: ProbingTreeProvider { _, _, shouldStop in
                XCTAssertFalse(shouldStop())
                clock.advance(by: 0.2)
                XCTAssertTrue(shouldStop())
            },
            clock: clock
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 400, y: 300),
            displays: [mainDisplay]
        ))

        XCTAssertTrue(result.truncationReasons.contains(.timeLimit))
    }

    // MARK: - Background Execution & Cancellation

    @MainActor
    func testSearchExecutesOffMainThreadEvenWhenAwaitedFromMainActor() async {
        let windowProviderOnMain = LockedFlag(true)
        let axProviderOnMain = LockedFlag(true)

        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 800, height: 600)
        )
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [
            MockAXNode(role: "AXButton", title: "AsyncBtn", frame: QuartzRect(x: 200, y: 200, width: 80, height: 30)),
        ])

        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(minimumCandidateCount: 1),
            windowListProvider: MockWindowListProvider(windows: [window]) {
                windowProviderOnMain.set(Thread.isMainThread)
            },
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]]) { _ in
                axProviderOnMain.set(Thread.isMainThread)
            }
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 240, y: 215),
            displays: [mainDisplay],
            overrideInitialRadius: 200
        ))

        XCTAssertEqual(result.candidates.compactMap(\.title), ["AsyncBtn"])
        XCTAssertFalse(windowProviderOnMain.get(), "WindowList 取得はメインスレッド外で実行されるべき")
        XCTAssertFalse(axProviderOnMain.get(), "AX ツリー探索はメインスレッド外で実行されるべき")
    }

    func testCancelledTaskReturnsCancelledResultWithoutTraversing() async {
        let window = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            bounds: QuartzRect(x: 0, y: 0, width: 800, height: 600)
        )
        let root = MockAXNode(role: "AXWindow", frame: window.bounds, children: [
            MockAXNode(role: "AXButton", title: "Btn", frame: QuartzRect(x: 200, y: 200, width: 80, height: 30)),
        ])

        let engine = UIElementSearchEngine(
            windowListProvider: MockWindowListProvider(windows: [window]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [1: [root]])
        )

        let task = Task { () -> UIElementSearchResult in
            withUnsafeCurrentTask { $0?.cancel() }
            return await engine.search(UIElementSearchRequest(
                gazePoint: QuartzPoint(x: 240, y: 215),
                displays: [mainDisplay]
            ))
        }

        let result = await task.value
        XCTAssertTrue(result.truncationReasons.contains(.cancelled))
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertEqual(result.visitedNodeCount, 0)
    }

    // MARK: - Negative Coordinate Multi-Display

    func testLeftDisplayWithNegativeQuartzCoordinatesIsSearchedProperly() async {
        let leftWindow = WindowInfo(
            windowID: 50,
            ownerPID: 500,
            bounds: QuartzRect(x: -1800, y: 100, width: 1000, height: 700)
        )
        let root = MockAXNode(role: "AXWindow", frame: leftWindow.bounds, children: [
            MockAXNode(
                role: "AXTextField",
                title: "LeftScreenInput",
                frame: QuartzRect(x: -1400, y: 300, width: 240, height: 32)
            ),
            MockAXNode(
                role: "AXButton",
                title: "LeftScreenSubmit",
                frame: QuartzRect(x: -1140, y: 300, width: 80, height: 32),
                actions: ["AXPress"]
            ),
        ])

        let engine = UIElementSearchEngine(
            configuration: UIElementSearchConfiguration(minimumCandidateCount: 2),
            windowListProvider: MockWindowListProvider(windows: [leftWindow]),
            accessibilityProvider: MockAccessibilityTreeProvider(rootsByWindowID: [50: [root]])
        )

        let result = await engine.search(UIElementSearchRequest(
            gazePoint: QuartzPoint(x: -1250, y: 316),
            displays: [leftDisplay, mainDisplay]
        ))

        XCTAssertFalse(result.didExpandSearchRange)
        XCTAssertEqual(result.initialSearchRadius, 360.0, accuracy: 1e-6)
        XCTAssertEqual(result.candidates.compactMap(\.title), ["LeftScreenInput", "LeftScreenSubmit"])
    }
}
