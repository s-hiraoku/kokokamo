import Foundation
import XCTest
@testable import KokokamoCore

final class GazeTemporalFilterTests: XCTestCase {
    private func standardDeviation(of points: [QuartzPoint], around center: QuartzPoint) -> Double {
        guard !points.isEmpty else { return 0 }
        let sumSq = points.reduce(0.0) { acc, point in
            let dx = point.x - center.x
            let dy = point.y - center.y
            return acc + dx * dx + dy * dy
        }
        return sqrt(sumSq / Double(points.count))
    }

    private func makeTrainedLinearModel() throws -> GazeEstimationModel {
        let coords: [(Double, Double)] = [
            (-0.2, -0.15), (0.0, -0.15), (0.2, -0.15),
            (-0.2, 0.0), (0.0, 0.0), (0.2, 0.0),
            (-0.2, 0.15), (0.0, 0.15), (0.2, 0.15),
        ]
        let samples = coords.map { yaw, pitch -> GazeCalibrationSample in
            let face = FaceFeatureExtractor.makeSample(
                timestamp: 0,
                confidence: 0.95,
                boundingBox: NormalizedRect(x: 0.35, y: 0.35, width: 0.3, height: 0.3),
                imageSize: CGSize(width: 640, height: 480),
                yaw: yaw,
                pitch: pitch,
                roll: 0,
                leftEyePoints: [],
                leftPupilPoints: [],
                rightEyePoints: [],
                rightPupilPoints: []
            )
            return GazeCalibrationSample(
                sample: face,
                target: QuartzPoint(x: 720 + 2500 * yaw, y: 450 + 2000 * pitch)
            )
        }
        return try GazeEstimationModel.train(
            samples: samples,
            configuration: GazeModelConfiguration(mode: .headOnly)
        )
    }

    // MARK: - ジッター低減

    func testOneEuroFilterReducesStationaryJitterWhileTrackingRapidJump() {
        var filter = OneEuroPointFilter(
            configuration: OneEuroFilterConfiguration(minCutoff: 1.0, beta: 0.004, derivativeCutoff: 1.0)
        )
        let center = QuartzPoint(x: 720, y: 450)
        let dt = 1.0 / 15.0 // 15 fps

        // 静止点まわりで ±40pt の高周波ジッターを与える
        var rawPoints: [QuartzPoint] = []
        var filteredPoints: [QuartzPoint] = []
        for i in 0..<45 {
            let signX: Double = (i % 2 == 0) ? 1.0 : -1.0
            let signY: Double = (i % 3 == 0) ? 1.0 : -1.0
            let raw = QuartzPoint(x: center.x + 40.0 * signX, y: center.y + 30.0 * signY)
            rawPoints.append(raw)
            filteredPoints.append(filter.filter(raw, at: Double(i) * dt))
        }

        // 初期過渡後の後半フレームでジッターが大幅に減っていること
        let rawJitter = standardDeviation(of: Array(rawPoints.dropFirst(5)), around: center)
        let filteredJitter = standardDeviation(of: Array(filteredPoints.dropFirst(5)), around: center)
        XCTAssertLessThan(filteredJitter, rawJitter * 0.55)

        // 一方で大きな視線移動（+900pt）に対しては、同じ静止時平滑化の固定 EMA より素早く追従すること
        var fixedEMA = ExponentialMovingAverageFilter(alpha: 0.25)
        let startTimestamp = 45.0 * dt
        _ = fixedEMA.filter(center, at: startTimestamp)

        let jumpTarget = QuartzPoint(x: 1620, y: 450)
        var oneEuroAfterJump = center
        var emaAfterJump = center
        for step in 1...4 {
            let t = startTimestamp + Double(step) * dt
            oneEuroAfterJump = filter.filter(jumpTarget, at: t)
            emaAfterJump = fixedEMA.filter(jumpTarget, at: t)
        }

        let oneEuroError = abs(jumpTarget.x - oneEuroAfterJump.x)
        let emaError = abs(jumpTarget.x - emaAfterJump.x)
        XCTAssertLessThan(oneEuroError, emaError)
        XCTAssertLessThan(oneEuroError, 180.0)
    }

    func testEMAFilterReducesStationaryJitter() {
        var filter = ExponentialMovingAverageFilter(alpha: 0.25)
        let center = QuartzPoint(x: 600, y: 400)
        let dt = 1.0 / 15.0

        var rawPoints: [QuartzPoint] = []
        var filteredPoints: [QuartzPoint] = []
        for i in 0..<40 {
            let sign: Double = (i % 2 == 0) ? 1.0 : -1.0
            let raw = QuartzPoint(x: center.x + 50.0 * sign, y: center.y - 35.0 * sign)
            rawPoints.append(raw)
            filteredPoints.append(filter.filter(raw, at: Double(i) * dt))
        }

        let rawJitter = standardDeviation(of: Array(rawPoints.dropFirst(5)), around: center)
        let filteredJitter = standardDeviation(of: Array(filteredPoints.dropFirst(5)), around: center)
        XCTAssertLessThan(filteredJitter, rawJitter * 0.45)
    }

    // MARK: - リセットおよび顔未検出復帰時の初期化

    func testExplicitResetClearsHistoryImmediatelyForBothFilters() {
        var oneEuro = OneEuroPointFilter()
        var ema = ExponentialMovingAverageFilter(alpha: 0.2)

        _ = oneEuro.filter(QuartzPoint(x: 100, y: 100), at: 0.0)
        _ = oneEuro.filter(QuartzPoint(x: 120, y: 110), at: 0.07)
        _ = ema.filter(QuartzPoint(x: 100, y: 100), at: 0.0)
        _ = ema.filter(QuartzPoint(x: 120, y: 110), at: 0.07)

        oneEuro.reset()
        ema.reset()
        XCTAssertNil(oneEuro.lastOutput)
        XCTAssertNil(ema.lastOutput)

        let recoveredPoint = QuartzPoint(x: 1300, y: 800)
        XCTAssertEqual(oneEuro.filter(recoveredPoint, at: 0.14), recoveredPoint)
        XCTAssertEqual(ema.filter(recoveredPoint, at: 0.14), recoveredPoint)
    }

    func testFiltersAutoResetAfterLongTimestampGapAndBackwardTimestamp() {
        var oneEuro = OneEuroPointFilter(
            configuration: OneEuroFilterConfiguration(resetAfterGap: 0.5)
        )
        var ema = ExponentialMovingAverageFilter(alpha: 0.2, resetAfterGap: 0.5)

        _ = oneEuro.filter(QuartzPoint(x: 150, y: 150), at: 1.0)
        _ = ema.filter(QuartzPoint(x: 150, y: 150), at: 1.0)

        // 500ms 以上のギャップ後は旧座標に引っ張られず新座標で初期化される
        let afterGap = QuartzPoint(x: 1250, y: 750)
        XCTAssertEqual(oneEuro.filter(afterGap, at: 1.55), afterGap)
        XCTAssertEqual(ema.filter(afterGap, at: 1.55), afterGap)

        // 逆行タイムスタンプでも NaN にならず安全に再初期化する
        let afterBackward = QuartzPoint(x: 300, y: 200)
        XCTAssertEqual(oneEuro.filter(afterBackward, at: 1.0), afterBackward)
        XCTAssertEqual(ema.filter(afterBackward, at: 1.0), afterBackward)
    }

    func testOneEuroFilterHandlesDuplicateTimestampSafely() {
        var filter = OneEuroPointFilter()
        let first = QuartzPoint(x: 500, y: 400)
        let second = QuartzPoint(x: 600, y: 450)

        XCTAssertEqual(filter.filter(first, at: 1.0), first)
        let duplicate = filter.filter(second, at: 1.0)
        XCTAssertTrue(duplicate.x.isFinite && duplicate.y.isFinite)
        XCTAssertEqual(duplicate, first)
    }

    func testGazeEstimatorResetsFilterOnNoFaceAndRecoveryStartsCleanly() throws {
        let model = try makeTrainedLinearModel()
        var estimator = GazeEstimator(
            model: model,
            filter: OneEuroPointFilter(
                configuration: OneEuroFilterConfiguration(
                    minCutoff: 0.5,
                    beta: 0.0,
                    resetAfterGap: nil // ギャップ自動リセットをオフにして .noFace 経由の初期化を厳密に検証
                )
            )
        )

        func makeTrackingSample(timestamp: TimeInterval, yaw: Double, pitch: Double) -> FaceFeatureSample {
            FaceFeatureExtractor.makeSample(
                timestamp: timestamp,
                confidence: 0.95,
                boundingBox: NormalizedRect(x: 0.35, y: 0.35, width: 0.3, height: 0.3),
                imageSize: CGSize(width: 640, height: 480),
                yaw: yaw,
                pitch: pitch,
                roll: 0,
                leftEyePoints: [],
                leftPupilPoints: [],
                rightEyePoints: [],
                rightPupilPoints: []
            )
        }

        // 左上を見ている状態
        let leftSample = makeTrackingSample(timestamp: 1.0, yaw: -0.2, pitch: -0.15)
        let firstOutput = try XCTUnwrap(estimator.process(.tracking(leftSample)))
        XCTAssertEqual(firstOutput.smoothedPoint, firstOutput.rawPoint)

        // 顔未検出状態へ遷移 → フィルタがリセットされる
        XCTAssertNil(estimator.process(.noFace))
        XCTAssertNil(estimator.lastSmoothedPoint)

        // 復帰直後に右下を見ているフレームが来た場合、左上座標に引っ張られず生推定値そのままから再開する
        let rightSample = makeTrackingSample(timestamp: 1.1, yaw: 0.2, pitch: 0.15)
        let recoveredOutput = try XCTUnwrap(estimator.process(.tracking(rightSample)))
        XCTAssertEqual(recoveredOutput.smoothedPoint.x, recoveredOutput.rawPoint.x, accuracy: 1e-9)
        XCTAssertEqual(recoveredOutput.smoothedPoint.y, recoveredOutput.rawPoint.y, accuracy: 1e-9)
        XCTAssertGreaterThan(recoveredOutput.smoothedPoint.x - firstOutput.smoothedPoint.x, 700.0)
    }
}
