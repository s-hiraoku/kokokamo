import Foundation
import XCTest
@testable import KokokamoCore

final class CalibrationPointGeneratorTests: XCTestCase {
    private struct SeededRNG: RandomNumberGenerator {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        }

        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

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

    private let rightDisplay = DisplayInfo(
        uuid: "33333333-1111-2222-3333-000000000003",
        frame: QuartzRect(x: 1440, y: 0, width: 2560, height: 1440),
        backingScaleFactor: 1,
        isMain: false
    )

    func testSingleDisplayGeneratesNinePointsIn3x3GridWithInnerMarginAndCenterFirst() {
        var rng = SeededRNG(seed: 42)
        let margin = 0.09
        let targets = CalibrationPointGenerator.generate(
            for: [mainDisplay],
            marginFraction: margin,
            using: &rng
        )

        XCTAssertEqual(targets.count, 9)

        // 先頭は必ず中央 (1, 1)
        let first = targets[0]
        XCTAssertEqual(first.gridPosition, .center)
        XCTAssertEqual(first.displayIndex, 0)
        XCTAssertEqual(first.displayCount, 1)
        XCTAssertEqual(first.pointIndexInDisplay, 0)
        XCTAssertEqual(first.pointsPerDisplay, 9)
        XCTAssertEqual(first.overallIndex, 0)
        XCTAssertEqual(first.totalPoints, 9)
        XCTAssertEqual(first.point.x, 720.0, accuracy: 1e-9)
        XCTAssertEqual(first.point.y, 450.0, accuracy: 1e-9)

        // 3×3 全格子が過不足なく含まれる
        let gridPositions = Set(targets.map(\.gridPosition))
        XCTAssertEqual(gridPositions, Set(CalibrationGridPosition.allGridPositions))

        // 各点がマージン内側の厳密な 3×3 座標と一致する
        let expectedXs = [1440.0 * margin, 720.0, 1440.0 * (1.0 - margin)]
        let expectedYs = [900.0 * margin, 450.0, 900.0 * (1.0 - margin)]
        for (index, target) in targets.enumerated() {
            XCTAssertEqual(target.pointIndexInDisplay, index)
            XCTAssertEqual(target.overallIndex, index)
            XCTAssertEqual(target.point.x, expectedXs[target.gridPosition.column], accuracy: 1e-9)
            XCTAssertEqual(target.point.y, expectedYs[target.gridPosition.row], accuracy: 1e-9)
            XCTAssertGreaterThanOrEqual(target.point.x, expectedXs[0] - 1e-9)
            XCTAssertLessThanOrEqual(target.point.x, expectedXs[2] + 1e-9)
            XCTAssertGreaterThanOrEqual(target.point.y, expectedYs[0] - 1e-9)
            XCTAssertLessThanOrEqual(target.point.y, expectedYs[2] + 1e-9)
        }
    }

    func testMultiDisplayGeneratesNinePointsPerDisplayIncludingNegativeQuartzCoordinates() {
        var rng = SeededRNG(seed: 100)
        // メイン以外が先頭にある入力でも、メイン画面優先 + 座標昇順で安定生成される
        let displays = [rightDisplay, leftDisplay, mainDisplay]
        let margin = 0.10
        let targets = CalibrationPointGenerator.generate(
            for: displays,
            marginFraction: margin,
            using: &rng
        )

        XCTAssertEqual(targets.count, 27)
        let expectedOrder = [mainDisplay, leftDisplay, rightDisplay]

        for (displayIndex, display) in expectedOrder.enumerated() {
            let slice = Array(targets[(displayIndex * 9)..<((displayIndex + 1) * 9)])
            XCTAssertEqual(slice.count, 9)
            XCTAssertEqual(slice[0].gridPosition, .center)
            XCTAssertEqual(slice[0].point.x, display.frame.center.x, accuracy: 1e-9)
            XCTAssertEqual(slice[0].point.y, display.frame.center.y, accuracy: 1e-9)

            let minAllowedX = display.frame.minX + display.frame.width * margin
            let maxAllowedX = display.frame.maxX - display.frame.width * margin
            let minAllowedY = display.frame.minY + display.frame.height * margin
            let maxAllowedY = display.frame.maxY - display.frame.height * margin

            XCTAssertEqual(Set(slice.map(\.gridPosition)), Set(CalibrationGridPosition.allGridPositions))

            for (pointIndex, target) in slice.enumerated() {
                XCTAssertEqual(target.displayUUID, display.uuid)
                XCTAssertEqual(target.displayIndex, displayIndex)
                XCTAssertEqual(target.displayCount, 3)
                XCTAssertEqual(target.pointIndexInDisplay, pointIndex)
                XCTAssertEqual(target.overallIndex, displayIndex * 9 + pointIndex)
                XCTAssertEqual(target.totalPoints, 27)
                XCTAssertTrue(display.frame.contains(target.point))
                XCTAssertGreaterThanOrEqual(target.point.x, minAllowedX - 1e-9)
                XCTAssertLessThanOrEqual(target.point.x, maxAllowedX + 1e-9)
                XCTAssertGreaterThanOrEqual(target.point.y, minAllowedY - 1e-9)
                XCTAssertLessThanOrEqual(target.point.y, maxAllowedY + 1e-9)
            }
        }
    }

    func testRemainingEightPointsOrderIsRandomizedAcrossSeedsWhileCenterAlwaysFirst() {
        var outerOrders: Set<[CalibrationGridPosition]> = []
        for seed in UInt64(1)...UInt64(10) {
            var rng = SeededRNG(seed: seed)
            let targets = CalibrationPointGenerator.generate(for: [mainDisplay], using: &rng)
            XCTAssertEqual(targets.first?.gridPosition, .center)
            let outer = Array(targets.dropFirst().map(\.gridPosition))
            XCTAssertEqual(outer.count, 8)
            XCTAssertFalse(outer.contains(.center))
            outerOrders.insert(outer)
        }
        // 異なるシードで複数パターンのランダム順が生成されること
        XCTAssertGreaterThan(outerOrders.count, 1)
    }

    func testEmptyOrDegenerateDisplaysAndMarginClamping() {
        XCTAssertTrue(CalibrationPointGenerator.generate(for: []).isEmpty)

        let emptyDisplay = DisplayInfo(
            uuid: "EMPTY",
            frame: QuartzRect(x: 0, y: 0, width: 0, height: 0),
            backingScaleFactor: 2,
            isMain: false
        )
        var rng = SeededRNG(seed: 7)
        let targets = CalibrationPointGenerator.generate(
            for: [emptyDisplay, mainDisplay],
            marginFraction: .nan,
            using: &rng
        )
        XCTAssertEqual(targets.count, 9)
        XCTAssertTrue(targets.allSatisfy { $0.displayUUID == mainDisplay.uuid })

        // 0 や 0.9 のような極端なマージン指定は安全な範囲へクランプされ、画面内側かつ 9 点が重複しない
        var rngClamp = SeededRNG(seed: 8)
        let clampedTargets = CalibrationPointGenerator.generate(
            for: [mainDisplay],
            marginFraction: 0.0,
            using: &rngClamp
        )
        XCTAssertEqual(Set(clampedTargets.map(\.point)).count, 9)
        for target in clampedTargets {
            XCTAssertGreaterThan(target.point.x, mainDisplay.frame.minX)
            XCTAssertLessThan(target.point.x, mainDisplay.frame.maxX)
            XCTAssertGreaterThan(target.point.y, mainDisplay.frame.minY)
            XCTAssertLessThan(target.point.y, mainDisplay.frame.maxY)
        }
    }
}
