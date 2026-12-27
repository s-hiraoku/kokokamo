import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import KokokamoCore

@MainActor
final class CandidateOverlayAndClickExecutorTests: XCTestCase {
    private let mainDisplay = DisplayInfo(
        uuid: "11111111-AAAA-BBBB-CCCC-000000000001",
        frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
        backingScaleFactor: 2,
        isMain: true
    )
    private let leftDisplay = DisplayInfo(
        uuid: "22222222-DDDD-EEEE-FFFF-000000000002",
        frame: QuartzRect(x: -1920, y: -180, width: 1920, height: 1080),
        backingScaleFactor: 2,
        isMain: false
    )

    private struct PostedMouseEvent: Equatable {
        let type: CGEventType
        let location: QuartzPoint
        let button: CGMouseButton
        let clickState: Int64
        let modifiers: ModifierFlags
    }

    private final class MockMouseEventPoster: CGMouseEventPosting, @unchecked Sendable {
        var cursorPosition: QuartzPoint?
        var failingType: CGEventType?
        private(set) var events: [PostedMouseEvent] = []

        func currentCursorPosition() -> QuartzPoint? {
            cursorPosition
        }

        func makeMouseEvent(
            type: CGEventType,
            location: QuartzPoint,
            button: CGMouseButton,
            clickState: Int64,
            modifiers: ModifierFlags
        ) throws -> () -> Void {
            if type == failingType {
                throw ClickExecutionError.failedToCreateEvent
            }
            let event = PostedMouseEvent(
                type: type,
                location: location,
                button: button,
                clickState: clickState,
                modifiers: modifiers
            )
            return { self.events.append(event) }
        }
    }

    // MARK: - CandidateOverlayWindowController

    func testCandidateOverlayPanelsAreNonActivatingMousePassthroughAcrossDisplays() {
        let controller = CandidateOverlayWindowController(ordersWindowsFront: false)
        controller.present(displays: [leftDisplay, mainDisplay])

        XCTAssertTrue(controller.isPresented)
        XCTAssertEqual(controller.panels.count, 2)
        XCTAssertEqual(controller.presentedDisplays, [mainDisplay, leftDisplay])

        let converter = CoordinateConverter(displays: [mainDisplay, leftDisplay])!
        for (panel, display) in zip(controller.panels, controller.presentedDisplays) {
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(panel.styleMask.contains(.borderless))
            XCTAssertTrue(panel.ignoresMouseEvents)
            XCTAssertFalse(panel.canBecomeKey)
            XCTAssertFalse(panel.canBecomeMain)
            XCTAssertFalse(panel.hidesOnDeactivate)
            XCTAssertFalse(panel.isOpaque)
            XCTAssertEqual(panel.backgroundColor, .clear)
            XCTAssertEqual(panel.level, CandidateOverlayLayout.panelWindowLevel)
            XCTAssertGreaterThan(panel.level.rawValue, GazeOverlayLayout.panelWindowLevel.rawValue)
            XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
            XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))

            let expected = converter.appKit(from: display.frame)
            XCTAssertEqual(panel.frame.origin.x, expected.x, accuracy: 1e-6)
            XCTAssertEqual(panel.frame.origin.y, expected.y, accuracy: 1e-6)
            XCTAssertEqual(panel.frame.size.width, expected.width, accuracy: 1e-6)
            XCTAssertEqual(panel.frame.size.height, expected.height, accuracy: 1e-6)
        }

        // 両画面に候補がある場合は両画面がアクティブ描画対象になる
        let crossDisplayCandidates = [
            UIElementCandidate(
                role: "AXButton",
                title: "Main",
                frame: QuartzRect(x: 20, y: 400, width: 60, height: 28),
                windowID: 1,
                ownerPID: 100,
                windowZIndex: 0,
                distanceFromGaze: 10
            ),
            UIElementCandidate(
                role: "AXButton",
                title: "Left",
                frame: QuartzRect(x: -80, y: 400, width: 60, height: 28),
                windowID: 2,
                ownerPID: 101,
                windowZIndex: 1,
                distanceFromGaze: 50
            ),
        ]
        let page = CandidatePaginator(candidates: crossDisplayCandidates).currentPage!
        let snapshot = GazeSnapshot(point: QuartzPoint(x: 20, y: 400), timestamp: 1.0, modelMode: .headAndPupil)
        controller.render(state: .active(page: page, gazeSnapshot: snapshot, searchRadius: 300))

        XCTAssertEqual(
            controller.activeDisplayUUIDs,
            [mainDisplay.uuid.uppercased(), leftDisplay.uuid.uppercased()]
        )
        XCTAssertEqual(controller.lastDisplayPlans.count, 2)

        // 描画パス（ラベルバッジ・要素ハイライト・ページング HUD）がオフスクリーン描画で例外なく実行できること
        for panel in controller.panels {
            if let view = panel.contentView,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
            }
        }

        // メイン画面のみに候補がある場合はメイン画面だけアクティブ
        let mainOnlyPage = CandidatePaginator(candidates: [crossDisplayCandidates[0]]).currentPage!
        controller.render(state: .active(page: mainOnlyPage, gazeSnapshot: snapshot, searchRadius: 300))
        XCTAssertEqual(controller.activeDisplayUUIDs, [mainDisplay.uuid.uppercased()])

        // フィードバック表示
        controller.render(state: .feedback(kind: .noFace, anchorPoint: nil))
        XCTAssertEqual(controller.activeDisplayUUIDs, [mainDisplay.uuid.uppercased()])
        XCTAssertEqual(controller.lastDisplayPlans.first?.feedbackMessage, CandidateFeedbackKind.noFace.message)

        controller.dismiss()
        XCTAssertFalse(controller.isPresented)
        XCTAssertTrue(controller.activeDisplayUUIDs.isEmpty)
        XCTAssertTrue(controller.panels.isEmpty)
    }

    // MARK: - Paging HUD Placement

    func testPagingHUDAvoidsLabelsAtBothTopAndBottom() {
        let labels = [
            CGRect(x: 708, y: 848, width: 24, height: 20),
            CGRect(x: 708, y: 40, width: 24, height: 20),
        ]
        let hud = CandidateOverlayLayout.pagingHUDRect(
            size: CGSize(width: 300, height: 28),
            boundsSize: CGSize(width: 1440, height: 900),
            avoiding: labels
        )

        XCTAssertFalse(labels.contains { $0.intersects(hud) })
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 1440, height: 900).contains(hud))
    }

    // MARK: - CGEventMouseClickExecutor

    func testMouseUpCreationFailurePostsNoMouseDown() {
        for (action, upType) in [(ClickAction.leftClick, CGEventType.leftMouseUp), (.rightClick, .rightMouseUp)] {
            let poster = MockMouseEventPoster()
            poster.failingType = upType
            let executor = CGEventMouseClickExecutor(poster: poster)

            XCTAssertThrowsError(try executor.execute(ClickExecutionRequest(
                point: QuartzPoint(x: 10, y: 10),
                action: action
            )))
            XCTAssertTrue(poster.events.isEmpty)
        }
    }

    func testLeftClickStayAtTargetPostsDownThenUpAtQuartzPoint() throws {
        let poster = MockMouseEventPoster()
        poster.cursorPosition = QuartzPoint(x: 100, y: 100)
        let executor = CGEventMouseClickExecutor(poster: poster)

        let target = QuartzPoint(x: -420, y: 315)
        try executor.execute(ClickExecutionRequest(
            point: target,
            action: .leftClick,
            cursorPolicy: .stayAtTarget
        ))

        XCTAssertEqual(poster.events, [
            PostedMouseEvent(type: .leftMouseDown, location: target, button: .left, clickState: 1, modifiers: []),
            PostedMouseEvent(type: .leftMouseUp, location: target, button: .left, clickState: 1, modifiers: []),
        ])
    }

    func testLeftClickRestorePreviousPositionReturnsCursorAfterMouseUp() throws {
        let poster = MockMouseEventPoster()
        let previous = QuartzPoint(x: 900, y: 500)
        poster.cursorPosition = previous
        let executor = CGEventMouseClickExecutor(poster: poster)

        let target = QuartzPoint(x: 240, y: 180)
        try executor.execute(ClickExecutionRequest(
            point: target,
            action: .leftClick,
            cursorPolicy: .restorePreviousPosition
        ))

        XCTAssertEqual(poster.events, [
            PostedMouseEvent(type: .leftMouseDown, location: target, button: .left, clickState: 1, modifiers: []),
            PostedMouseEvent(type: .leftMouseUp, location: target, button: .left, clickState: 1, modifiers: []),
            PostedMouseEvent(type: .mouseMoved, location: previous, button: .left, clickState: 0, modifiers: []),
        ])
    }

    func testClickActionExtensibleForRightClickDoubleClickAndModifiers() throws {
        let poster = MockMouseEventPoster()
        let executor = CGEventMouseClickExecutor(poster: poster)
        let target = QuartzPoint(x: 300, y: 200)

        try executor.execute(ClickExecutionRequest(point: target, action: .doubleLeftClick))
        XCTAssertEqual(poster.events.map(\.clickState), [1, 1, 2, 2])
        XCTAssertEqual(poster.events.map(\.type), [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])

        let rightPoster = MockMouseEventPoster()
        let rightExecutor = CGEventMouseClickExecutor(poster: rightPoster)
        try rightExecutor.execute(ClickExecutionRequest(
            point: target,
            action: ClickAction(button: .right, clickCount: 1, modifiers: [.command])
        ))
        XCTAssertEqual(rightPoster.events, [
            PostedMouseEvent(type: .rightMouseDown, location: target, button: .right, clickState: 1, modifiers: [.command]),
            PostedMouseEvent(type: .rightMouseUp, location: target, button: .right, clickState: 1, modifiers: [.command]),
        ])

        XCTAssertThrowsError(try executor.execute(ClickExecutionRequest(
            point: QuartzPoint(x: .nan, y: 100),
            action: .leftClick
        ))) { error in
            XCTAssertEqual(error as? ClickExecutionError, .invalidPoint)
        }
    }
}
