import AppKit
import Foundation
import XCTest
@testable import KokokamoCore

@MainActor
final class GazeOverlayTests: XCTestCase {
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

    func testOverlayPanelsAreNonActivatingAndMousePassthroughAcrossDisplays() {
        let controller = GazeOverlayWindowController(ordersWindowsFront: false)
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
            XCTAssertEqual(panel.level, GazeOverlayLayout.panelWindowLevel)
            XCTAssertGreaterThan(panel.level.rawValue, NSWindow.Level.floating.rawValue)
            XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
            XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))

            let expected = converter.appKit(from: display.frame)
            XCTAssertEqual(panel.frame.origin.x, expected.x, accuracy: 1e-6)
            XCTAssertEqual(panel.frame.origin.y, expected.y, accuracy: 1e-6)
            XCTAssertEqual(panel.frame.size.width, expected.width, accuracy: 1e-6)
            XCTAssertEqual(panel.frame.size.height, expected.height, accuracy: 1e-6)
        }

        controller.render(
            state: .tracking(
                point: QuartzPoint(x: 720, y: 450),
                guideRadius: 300,
                mode: .headAndPupil
            )
        )
        XCTAssertEqual(
            controller.currentState,
            .tracking(point: QuartzPoint(x: 720, y: 450), guideRadius: 300, mode: .headAndPupil)
        )

        controller.render(state: .noFace(mode: .headOnly))
        XCTAssertEqual(controller.currentState, .noFace(mode: .headOnly))

        controller.dismiss()
        XCTAssertFalse(controller.isPresented)
        XCTAssertTrue(controller.panels.isEmpty)
    }

    func testGuideRadiusUsesOneThirdOfDisplayShortSideAndRespectsValidationMargin() {
        let displays = [mainDisplay, leftDisplay]

        // メイン画面（短辺 900）上 → 900 / 3 = 300pt
        let mainRadius = GazeOverlayLayout.guideRadius(
            for: QuartzPoint(x: 720, y: 450),
            in: displays
        )
        XCTAssertEqual(mainRadius, 300.0, accuracy: 1e-9)

        // 左画面（短辺 1080）上 → 1080 / 3 = 360pt
        let leftRadius = GazeOverlayLayout.guideRadius(
            for: QuartzPoint(x: -960, y: 360),
            in: displays
        )
        XCTAssertEqual(leftRadius, 360.0, accuracy: 1e-9)

        // 測定誤差が短辺 1/3 より大きい場合は安全側に広がる
        let expandedRadius = GazeOverlayLayout.guideRadius(
            for: QuartzPoint(x: 720, y: 450),
            in: displays,
            validationErrorMargin: 420.0
        )
        XCTAssertEqual(expandedRadius, 420.0, accuracy: 1e-9)

        // 測定誤差が短辺 1/3 以下の場合は基準の短辺 1/3 を維持
        let baseKeptRadius = GazeOverlayLayout.guideRadius(
            for: QuartzPoint(x: 720, y: 450),
            in: displays,
            validationErrorMargin: 180.0
        )
        XCTAssertEqual(baseKeptRadius, 300.0, accuracy: 1e-9)
    }

    func testCrossDisplayCircleIntersectionAndLocalCoordinateMapping() {
        // メイン画面の左端付近（x = 60）に視線がある場合、半径 300pt の目安円は左画面とも交差する
        let nearBorder = QuartzPoint(x: 60, y: 450)
        XCTAssertTrue(GazeOverlayLayout.circleIntersectsDisplay(center: nearBorder, radius: 300, display: mainDisplay))
        XCTAssertTrue(GazeOverlayLayout.circleIntersectsDisplay(center: nearBorder, radius: 300, display: leftDisplay))

        // 左画面ローカル座標では x = 60 - (-1920) = 1980, y = 450 - (-180) = 630
        let localOnLeft = GazeOverlayLayout.localPoint(for: nearBorder, in: leftDisplay)
        XCTAssertEqual(localOnLeft.x, 1980.0, accuracy: 1e-9)
        XCTAssertEqual(localOnLeft.y, 630.0, accuracy: 1e-9)

        // メイン画面右端（x = 1380）なら左画面とは交差しない
        let farFromLeft = QuartzPoint(x: 1380, y: 450)
        XCTAssertFalse(GazeOverlayLayout.circleIntersectsDisplay(center: farFromLeft, radius: 300, display: leftDisplay))
    }

    func testStatusBadgeTextReflectsTrackingModeAndNoFaceState() {
        XCTAssertNil(GazeOverlayLayout.statusBadgeText(for: .hidden))
        XCTAssertEqual(
            GazeOverlayLayout.statusBadgeText(for: .tracking(point: QuartzPoint(x: 0, y: 0), guideRadius: 300, mode: .headAndPupil)),
            "視線表示: 瞳補正あり"
        )
        XCTAssertEqual(
            GazeOverlayLayout.statusBadgeText(for: .tracking(point: QuartzPoint(x: 0, y: 0), guideRadius: 300, mode: .headOnly)),
            "視線表示: 頭のみ"
        )
        XCTAssertEqual(
            GazeOverlayLayout.statusBadgeText(for: .noFace(mode: .headAndPupil)),
            "顔未検出（推定不能）"
        )
        XCTAssertEqual(
            GazeOverlayLayout.statusBadgeText(for: .uncalibrated),
            "未キャリブレーション"
        )
    }
}
