import CoreGraphics
import XCTest
@testable import KokokamoCore

final class UIElementFilteringAndSystemTests: XCTestCase {
    private let mainDisplay = DisplayInfo(
        uuid: "MAIN-DISPLAY",
        frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
        backingScaleFactor: 2.0,
        isMain: true
    )

    private let rightDisplay = DisplayInfo(
        uuid: "RIGHT-DISPLAY",
        frame: QuartzRect(x: 1440, y: 0, width: 1920, height: 1080),
        backingScaleFactor: 1.0,
        isMain: false
    )

    private let leftDisplay = DisplayInfo(
        uuid: "LEFT-DISPLAY",
        frame: QuartzRect(x: -1920, y: 0, width: 1920, height: 1080),
        backingScaleFactor: 1.0,
        isMain: false
    )

    // MARK: - OcclusionEvaluator

    func testOcclusionUnoccludedElementOnDisplayIsFullyVisible() {
        let button = QuartzRect(x: 100, y: 100, width: 100, height: 40)
        let assessment = OcclusionEvaluator.assessVisibility(
            of: button,
            displays: [mainDisplay],
            occludedBy: []
        )

        XCTAssertTrue(assessment.isCenterVisible)
        XCTAssertEqual(assessment.visibleAreaRatio, 1.0, accuracy: 1e-6)
    }

    func testOcclusionDetectsCenterCoveredByHigherWindow() {
        let button = QuartzRect(x: 100, y: 100, width: 100, height: 40) // center (150, 120)
        // 中心のみを小さく覆う上位ウィンドウ（面積は 20x20 = 400 / 4000 = 10% のみ）
        let higherWindow = QuartzRect(x: 140, y: 110, width: 20, height: 20)
        let assessment = OcclusionEvaluator.assessVisibility(
            of: button,
            displays: [mainDisplay],
            occludedBy: [higherWindow]
        )

        XCTAssertFalse(assessment.isCenterVisible)
        XCTAssertEqual(assessment.visibleAreaRatio, 0.9, accuracy: 1e-6)
    }

    func testOcclusionComputesExactUnionAcrossMultipleHigherWindows() {
        let button = QuartzRect(x: 100, y: 100, width: 100, height: 40) // center (150, 120), area 4000
        // 左 35% と右 35% を別々のウィンドウが覆う -> 中心は見えるが合計 70% 遮蔽で可視 30%
        let leftOccluder = QuartzRect(x: 100, y: 100, width: 35, height: 40)
        let rightOccluder = QuartzRect(x: 165, y: 100, width: 35, height: 40)

        let assessment = OcclusionEvaluator.assessVisibility(
            of: button,
            displays: [mainDisplay],
            occludedBy: [leftOccluder, rightOccluder]
        )

        XCTAssertTrue(assessment.isCenterVisible)
        XCTAssertEqual(assessment.visibleAreaRatio, 0.3, accuracy: 1e-6)
    }

    func testOcclusionAllowsElementSpanningDisplayBoundary() {
        // メインディスプレイと右ディスプレイの境界をまたぐ要素
        let spanning = QuartzRect(x: 1400, y: 200, width: 80, height: 40)
        let assessment = OcclusionEvaluator.assessVisibility(
            of: spanning,
            displays: [mainDisplay, rightDisplay],
            occludedBy: []
        )

        XCTAssertTrue(assessment.isCenterVisible)
        XCTAssertEqual(assessment.visibleAreaRatio, 1.0, accuracy: 1e-6)
    }

    func testOcclusionMarksOffscreenElementInvisible() {
        let offscreen = QuartzRect(x: 5000, y: 200, width: 80, height: 40)
        let assessment = OcclusionEvaluator.assessVisibility(
            of: offscreen,
            displays: [mainDisplay, rightDisplay],
            occludedBy: []
        )

        XCTAssertFalse(assessment.isCenterVisible)
        XCTAssertEqual(assessment.visibleAreaRatio, 0.0, accuracy: 1e-6)
    }

    func testIsCompletelyCoveredDetectsCompositeCover() {
        let target = QuartzRect(x: 0, y: 0, width: 100, height: 100)
        let topHalf = QuartzRect(x: 0, y: 0, width: 100, height: 50)
        let bottomHalf = QuartzRect(x: 0, y: 50, width: 100, height: 50)
        let partialBottom = QuartzRect(x: 0, y: 60, width: 100, height: 40)

        XCTAssertTrue(OcclusionEvaluator.isCompletelyCovered(target, by: [topHalf, bottomHalf]))
        XCTAssertFalse(OcclusionEvaluator.isCompletelyCovered(target, by: [topHalf, partialBottom]))
    }

    // MARK: - SearchRadiusSchedule

    func testInitialRadiusDefaultsToOneThirdOfContainingDisplayShortSide() {
        let config = UIElementSearchConfiguration()

        // 1440x900 の短辺は 900 -> 300
        let mainReq = UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 720, y: 450),
            displays: [mainDisplay, rightDisplay]
        )
        let mainPlan = SearchRadiusSchedule.makePlan(for: mainReq, configuration: config)
        XCTAssertEqual(mainPlan.initialRadius, 300.0, accuracy: 1e-6)
        XCTAssertEqual(mainPlan.stageRadii.first ?? 0, 300.0, accuracy: 1e-6)
        XCTAssertGreaterThan(mainPlan.stageRadii.count, 1)
        // 最終段階は対象ディスプレイの最遠角まで届く
        let mainFarthest = mainDisplay.frame.maxDistanceToCorner(from: mainReq.gazePoint)
        XCTAssertEqual(mainPlan.stageRadii.last ?? 0, mainFarthest, accuracy: 1e-6)

        // 1920x1080 の短辺は 1080 -> 360
        let rightReq = UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 2000, y: 500),
            displays: [mainDisplay, rightDisplay]
        )
        let rightPlan = SearchRadiusSchedule.makePlan(for: rightReq, configuration: config)
        XCTAssertEqual(rightPlan.initialRadius, 360.0, accuracy: 1e-6)
    }

    func testInitialRadiusRespectsOverrideAndValidationErrorMargin() {
        let config = UIElementSearchConfiguration()

        let widenedReq = UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 720, y: 450),
            displays: [mainDisplay],
            overrideInitialRadius: 200.0,
            validationErrorMargin: 350.0
        )
        let widenedPlan = SearchRadiusSchedule.makePlan(for: widenedReq, configuration: config)
        XCTAssertEqual(widenedPlan.initialRadius, 350.0, accuracy: 1e-6)

        let smallMarginReq = UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 720, y: 450),
            displays: [mainDisplay],
            overrideInitialRadius: 250.0,
            validationErrorMargin: 120.0
        )
        let smallMarginPlan = SearchRadiusSchedule.makePlan(for: smallMarginReq, configuration: config)
        XCTAssertEqual(smallMarginPlan.initialRadius, 250.0, accuracy: 1e-6)
    }

    func testPrimaryDisplayFallsBackToNearestWhenGazeIsOutsideDisplays() {
        let outsideLeft = QuartzPoint(x: -2000, y: 500)
        let selected = SearchRadiusSchedule.primaryDisplay(
            for: outsideLeft,
            in: [mainDisplay, leftDisplay, rightDisplay]
        )
        XCTAssertEqual(selected?.uuid, leftDisplay.uuid)
    }

    // MARK: - CGWindowListProvider Dictionary Parsing

    func testCGWindowListProviderParsesDictionariesInZOrder() {
        let frontBounds = CGRect(x: 100, y: 50, width: 800, height: 600).dictionaryRepresentation
        let backBounds = CGRect(x: -1920, y: 0, width: 1200, height: 900).dictionaryRepresentation

        let provider = CGWindowListProvider {
            [
                [
                    kCGWindowNumber as String: NSNumber(value: UInt32(101)),
                    kCGWindowOwnerPID as String: NSNumber(value: Int32(42)),
                    kCGWindowOwnerName as String: "Safari",
                    kCGWindowName as String: "GitHub",
                    kCGWindowBounds as String: frontBounds,
                    kCGWindowLayer as String: NSNumber(value: 0),
                    kCGWindowAlpha as String: NSNumber(value: 1.0),
                    kCGWindowIsOnscreen as String: NSNumber(value: true),
                ],
                [
                    // 必須キー欠落のエントリは安全にスキップされる
                    kCGWindowOwnerName as String: "Malformed",
                ],
                [
                    kCGWindowNumber as String: NSNumber(value: UInt32(202)),
                    kCGWindowOwnerPID as String: NSNumber(value: Int32(84)),
                    kCGWindowOwnerName as String: "Terminal",
                    kCGWindowName as String: "zsh",
                    kCGWindowBounds as String: backBounds,
                    kCGWindowLayer as String: NSNumber(value: 0),
                    kCGWindowAlpha as String: NSNumber(value: 0.95),
                    kCGWindowIsOnscreen as String: NSNumber(value: true),
                ],
            ]
        }

        let windows = provider.visibleWindows()
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(windows[0].windowID, 101)
        XCTAssertEqual(windows[0].ownerPID, 42)
        XCTAssertEqual(windows[0].ownerName, "Safari")
        XCTAssertEqual(windows[0].title, "GitHub")
        XCTAssertEqual(windows[0].bounds, QuartzRect(x: 100, y: 50, width: 800, height: 600))
        XCTAssertEqual(windows[1].windowID, 202)
        XCTAssertEqual(windows[1].ownerPID, 84)
        XCTAssertEqual(windows[1].bounds, QuartzRect(x: -1920, y: 0, width: 1200, height: 900))
    }

    // MARK: - AXWindowMatcher

    func testAXWindowMatcherMatchesByFrameAndTitleAndFallsBackToOverlap() {
        let cg1 = WindowInfo(
            windowID: 1,
            ownerPID: 10,
            title: "Main",
            bounds: QuartzRect(x: 0, y: 0, width: 800, height: 600)
        )
        let cg2 = WindowInfo(
            windowID: 2,
            ownerPID: 10,
            title: "Secondary",
            bounds: QuartzRect(x: 0, y: 0, width: 800, height: 600)
        )
        let axWindows = [
            AXWindowDescriptor(index: 0, frame: QuartzRect(x: 0, y: 0, width: 800, height: 600), title: "Secondary"),
            AXWindowDescriptor(index: 1, frame: QuartzRect(x: 1, y: 0, width: 800, height: 600), title: "Main"),
            // シート等（厳密一致しないが cg1 と大きく重なる）
            AXWindowDescriptor(index: 2, frame: QuartzRect(x: 100, y: 50, width: 600, height: 400), title: "Sheet"),
        ]

        let mapping = AXWindowMatcher.match(
            axWindows: axWindows,
            to: [cg1, cg2],
            searchBounds: QuartzRect(x: 0, y: 0, width: 800, height: 600)
        )

        XCTAssertEqual(mapping[1], [1, 2])
        XCTAssertEqual(mapping[2], [0])
    }

    func testAXWindowMatcherDoesNotReassignSameFrameWindowToFront() {
        let bounds = QuartzRect(x: 0, y: 0, width: 800, height: 600)
        let front = WindowInfo(windowID: 1, ownerPID: 10, title: "Front", bounds: bounds)
        let back = WindowInfo(windowID: 2, ownerPID: 10, title: "Back", bounds: bounds)
        let axWindows = [
            AXWindowDescriptor(index: 0, frame: bounds, title: "Front"),
            AXWindowDescriptor(index: 1, frame: bounds, title: "Back"),
        ]

        let both = AXWindowMatcher.match(axWindows: axWindows, to: [front, back], searchBounds: bounds)
        XCTAssertEqual(both, [1: [0], 2: [1]])

        // Back が CGWindowList に無い（最小化・別 Space）場合も Front へ混ぜない。
        let frontOnly = AXWindowMatcher.match(axWindows: axWindows, to: [front], searchBounds: bounds)
        XCTAssertEqual(frontOnly, [1: [0]])
    }

    func testAXWindowMatcherDoesNotReassignShiftedStandardWindowToFront() {
        let bounds = QuartzRect(x: 0, y: 0, width: 800, height: 600)
        let front = WindowInfo(windowID: 1, ownerPID: 10, title: "Front", bounds: bounds)
        let back = WindowInfo(windowID: 2, ownerPID: 10, title: "Back", bounds: bounds)
        let shifted = QuartzRect(x: 5, y: 0, width: 800, height: 600)
        let axWindows = [
            AXWindowDescriptor(index: 0, frame: bounds, title: "Front", subrole: "AXStandardWindow"),
            AXWindowDescriptor(index: 1, frame: shifted, title: "Back", subrole: "AXStandardWindow"),
        ]

        let both = AXWindowMatcher.match(axWindows: axWindows, to: [front, back], searchBounds: bounds)
        XCTAssertEqual(both, [1: [0], 2: [1]])

        let frontOnly = AXWindowMatcher.match(axWindows: axWindows, to: [front], searchBounds: bounds)
        XCTAssertEqual(frontOnly, [1: [0]])
    }

    // MARK: - UIElementDeduplicator

    func testDeduplicatorPrefersFrontmostZOrderEvenWhenBackElementIsDiscoveredFirst() {
        let sameFrame = QuartzRect(x: 200, y: 200, width: 80, height: 30)
        let back = RawUIElementCandidate(
            candidate: UIElementCandidate(
                role: "AXButton",
                title: "Back",
                frame: sameFrame,
                windowID: 2,
                ownerPID: 20,
                windowZIndex: 1,
                actions: ["AXPress"],
                distanceFromGaze: 5
            ),
            nodeID: 1,
            ancestorNodeIDs: [],
            depth: 1,
            discoveryOrder: 0
        )
        let front = RawUIElementCandidate(
            candidate: UIElementCandidate(
                role: "AXTextField",
                title: "Front",
                frame: sameFrame,
                windowID: 1,
                ownerPID: 10,
                windowZIndex: 0,
                actions: [],
                distanceFromGaze: 5
            ),
            nodeID: 2,
            ancestorNodeIDs: [],
            depth: 1,
            discoveryOrder: 1
        )

        let result = UIElementDeduplicator.deduplicate(
            [back, front],
            configuration: UIElementSearchConfiguration()
        )
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.title, "Front")
        XCTAssertEqual(result.first?.windowZIndex, 0)
    }
}
