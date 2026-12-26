import Foundation
import XCTest
@testable import KokokamoCore

final class GazeValidationTests: XCTestCase {
    private struct SeededRNG: RandomNumberGenerator {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed
        }

        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    private let cameraID = CameraIdentifier(uniqueID: "built-in-facetime-hd")
    private let mainDisplay = DisplayInfo(
        uuid: "11111111-AAAA-BBBB-CCCC-000000000001",
        frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
        backingScaleFactor: 2,
        isMain: true
    )
    private let externalDisplay = DisplayInfo(
        uuid: "22222222-DDDD-EEEE-FFFF-000000000002",
        frame: QuartzRect(x: 1440, y: -90, width: 1920, height: 1080),
        backingScaleFactor: 2,
        isMain: false
    )

    private func makeFaceSample(
        timestamp: TimeInterval = 0,
        yaw: Double?,
        pitch: Double?,
        roll: Double? = 0,
        faceCenter: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.5),
        pupil: NormalizedPoint? = NormalizedPoint(x: 0.5, y: 0.5)
    ) -> FaceFeatureSample {
        let size = NormalizedSize(width: 0.28, height: 0.34)
        let box = NormalizedRect(
            x: faceCenter.x - size.width / 2.0,
            y: faceCenter.y - size.height / 2.0,
            width: size.width,
            height: size.height
        )
        let pose = HeadPose(yaw: yaw, pitch: pitch, roll: roll)
        let eye = pupil.map { EyeFeature(pupilRelativePosition: $0, aspectRatio: 0.30) }
        return FaceFeatureSample(
            timestamp: timestamp,
            confidence: 0.96,
            headPose: pose,
            boundingBox: box,
            leftEye: eye,
            rightEye: eye,
            quality: FaceFeatureQuality(
                leftEyeAspectRatio: eye?.aspectRatio,
                rightEyeAspectRatio: eye?.aspectRatio,
                averageEyeAspectRatio: eye?.aspectRatio,
                hasLeftPupil: pupil != nil,
                hasRightPupil: pupil != nil,
                isLikelyBlinking: false,
                hasCompleteHeadPose: pose.isComplete
            )
        )
    }

    private func makeExactLinearModel(
        mode: GazeModelMode,
        offsetX: Double = 0,
        offsetY: Double = 0,
        pupilWeightX: Double = 0
    ) throws -> GazeEstimationModel {
        // featureMeans = 0, featureScales = 1 として yaw -> x, pitch -> y に厳密写像するモデルを構築。
        // x = biasX + 1000 * yaw (+ pupilWeightX * pupilX)
        // y = biasY + 1000 * pitch
        let count = GazeModelParameters.featureCount(mode: mode, usesNonlinearTerms: false)
        var weightsX = [Double](repeating: 0, count: count)
        var weightsY = [Double](repeating: 0, count: count)
        weightsX[0] = 1000.0
        weightsY[1] = 1000.0
        if mode == .headAndPupil {
            weightsX[7] = pupilWeightX
        }
        let params = GazeModelParameters(
            mode: mode,
            usesNonlinearTerms: false,
            featureMeans: [Double](repeating: 0, count: count),
            featureScales: [Double](repeating: 1, count: count),
            weightsX: weightsX,
            biasX: offsetX,
            weightsY: weightsY,
            biasY: offsetY,
            headRegularization: 0.5,
            pupilRegularization: 15.0,
            nonlinearRegularization: 10.0
        )
        return try GazeEstimationModel(parameters: params)
    }

    // MARK: - 1. 検証点生成

    func testValidationPointsAreDisjointFromCalibrationNinePointsAcrossDisplays() {
        let displays = [externalDisplay, mainDisplay]
        var rng = SeededRNG(seed: 42)
        let calibrationTargets = CalibrationPointGenerator.generate(for: displays, using: &rng)
        let validationTargets = ValidationPointGenerator.generate(for: displays)

        XCTAssertEqual(validationTargets.count, 10)
        XCTAssertEqual(validationTargets.filter { $0.displayUUID == mainDisplay.uuid }.count, 5)
        XCTAssertEqual(validationTargets.filter { $0.displayUUID == externalDisplay.uuid }.count, 5)

        // 先頭 5 点がメイン画面、後半 5 点が外部画面
        XCTAssertEqual(validationTargets[0].displayUUID, mainDisplay.uuid)
        XCTAssertEqual(validationTargets[5].displayUUID, externalDisplay.uuid)

        for target in validationTargets {
            let display = target.displayUUID == mainDisplay.uuid ? mainDisplay : externalDisplay
            XCTAssertTrue(display.frame.contains(target.point))

            // 同一画面上のどのキャリブレーション 9 点とも十分に離れていること（短辺の 15% 以上）
            let shortSide = min(display.frame.width, display.frame.height)
            let sameDisplayCalibration = calibrationTargets.filter { $0.displayUUID == target.displayUUID }
            for cal in sameDisplayCalibration {
                XCTAssertGreaterThan(target.point.distance(to: cal.point), shortSide * 0.15)
            }
        }
    }

    // MARK: - 2. 誤差集計（中央値・90パーセンタイル・短辺比・画面判定精度）

    func testErrorAggregationComputesExactMedianP90ShortSideRatioAndDisplayHitRate() throws {
        // バイアスなし厳密モデルで、各検証点に既知の誤差を与える。
        let model = try makeExactLinearModel(mode: .headOnly)
        let displays = [mainDisplay, externalDisplay] // 短辺: 900pt, 1080pt

        // 5 サンプル:
        //  1) main (short=900): target (360, 225), err = 90pt  -> ratio = 0.10, hit = true
        //  2) main (short=900): target (1080, 225), err = 180pt -> ratio = 0.20, hit = true
        //  3) ext  (short=1080): target (1920, 180), err = 162pt -> ratio = 0.15, hit = true
        //  4) ext  (short=1080): target (2880, 720), err = 270pt -> ratio = 0.25, hit = true
        //  5) main (short=900): target (1350, 450), pred x = 1650 (外部画面へ誤判定), err = 300pt -> ratio = 1/3, hit = false
        let cases: [(target: QuartzPoint, errorX: Double)] = [
            (QuartzPoint(x: 360, y: 225), 90),
            (QuartzPoint(x: 1080, y: 225), 180),
            (QuartzPoint(x: 1920, y: 180), 162),
            (QuartzPoint(x: 2880, y: 720), 270),
            (QuartzPoint(x: 1350, y: 450), 300),
        ]
        let samples = cases.map { item -> GazeCalibrationSample in
            let predX = item.target.x + item.errorX
            let predY = item.target.y
            let face = makeFaceSample(yaw: predX / 1000.0, pitch: predY / 1000.0)
            return GazeCalibrationSample(sample: face, target: item.target)
        }

        let metrics = try XCTUnwrap(model.evaluate(samples: samples, displays: displays))
        XCTAssertEqual(metrics.sampleCount, 5)
        // sorted errors: [90, 162, 180, 270, 300]
        // median = 180, p90 = index 3.6 -> 270 + 0.6 * (300 - 270) = 288
        XCTAssertEqual(metrics.medianError, 180.0, accuracy: 1e-9)
        XCTAssertEqual(metrics.p90Error, 288.0, accuracy: 1e-9)
        XCTAssertEqual(metrics.meanError, (90 + 162 + 180 + 270 + 300) / 5.0, accuracy: 1e-9)
        XCTAssertEqual(metrics.maxError, 300.0, accuracy: 1e-9)

        // sorted ratios: [0.10, 0.15, 0.20, 0.25, 1/3]
        // median = 0.20, p90 = 0.25 + 0.6 * (1/3 - 0.25) = 0.30
        XCTAssertEqual(try XCTUnwrap(metrics.medianShortSideRatio), 0.20, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(metrics.p90ShortSideRatio), 0.30, accuracy: 1e-9)

        // 5 点中 4 点が正しいディスプレイ
        XCTAssertEqual(try XCTUnwrap(metrics.displayHitRate), 0.80, accuracy: 1e-9)
    }

    // MARK: - 3. 継続判断目安の合否判定

    func testContinuationCriteriaPassAndFailureCases() {
        let passMetrics = GazeEvaluationMetrics(
            sampleCount: 10,
            meanError: 110,
            medianError: 120,
            p90Error: 260,
            maxError: 290,
            displayHitRate: 0.90,
            medianShortSideRatio: 0.19,
            p90ShortSideRatio: 0.32
        )
        let passEval = GazeValidationEvaluator.assess(metrics: passMetrics, displayCount: 2)
        XCTAssertTrue(passEval.medianPassed)
        XCTAssertTrue(passEval.p90Passed)
        XCTAssertEqual(passEval.displayHitRatePassed, true)
        XCTAssertTrue(passEval.overallPassed)
        XCTAssertFalse(passEval.shouldRecommendRecalibration)
        XCTAssertTrue(passEval.failureReasons.isEmpty)

        // 中央値が短辺 1/5 (0.20) を超過
        let failMedianMetrics = GazeEvaluationMetrics(
            sampleCount: 10,
            meanError: 200,
            medianError: 200,
            p90Error: 280,
            maxError: 295,
            displayHitRate: 1.0,
            medianShortSideRatio: 0.22,
            p90ShortSideRatio: 0.31
        )
        let failMedian = GazeValidationEvaluator.assess(metrics: failMedianMetrics, displayCount: 2)
        XCTAssertFalse(failMedian.medianPassed)
        XCTAssertTrue(failMedian.p90Passed)
        XCTAssertFalse(failMedian.overallPassed)
        XCTAssertTrue(failMedian.shouldRecommendRecalibration)
        XCTAssertEqual(failMedian.failureReasons, [.medianErrorTooLarge])

        // 90 パーセンタイルが短辺 1/3 (0.333...) を超過
        let failP90Metrics = GazeEvaluationMetrics(
            sampleCount: 10,
            meanError: 160,
            medianError: 140,
            p90Error: 350,
            maxError: 400,
            displayHitRate: 1.0,
            medianShortSideRatio: 0.15,
            p90ShortSideRatio: 0.38
        )
        let failP90 = GazeValidationEvaluator.assess(metrics: failP90Metrics, displayCount: 2)
        XCTAssertTrue(failP90.medianPassed)
        XCTAssertFalse(failP90.p90Passed)
        XCTAssertFalse(failP90.overallPassed)
        XCTAssertTrue(failP90.shouldRecommendRecalibration)
        XCTAssertEqual(failP90.failureReasons, [.p90ErrorTooLarge])

        // マルチディスプレイで画面判定精度が 90% 未満
        let failHitRateMetrics = GazeEvaluationMetrics(
            sampleCount: 10,
            meanError: 100,
            medianError: 100,
            p90Error: 200,
            maxError: 250,
            displayHitRate: 0.80,
            medianShortSideRatio: 0.11,
            p90ShortSideRatio: 0.22
        )
        let failHit = GazeValidationEvaluator.assess(metrics: failHitRateMetrics, displayCount: 2)
        XCTAssertTrue(failHit.medianPassed)
        XCTAssertTrue(failHit.p90Passed)
        XCTAssertEqual(failHit.displayHitRatePassed, false)
        XCTAssertFalse(failHit.overallPassed)
        XCTAssertTrue(failHit.shouldRecommendRecalibration)
        XCTAssertEqual(failHit.failureReasons, [.displayHitRateTooLow])

        // サンプル 0 件
        let emptyMetrics = GazeEvaluationMetrics(
            sampleCount: 0,
            meanError: 0,
            medianError: 0,
            p90Error: 0,
            maxError: 0
        )
        let emptyEval = GazeValidationEvaluator.assess(metrics: emptyMetrics, displayCount: 1)
        XCTAssertFalse(emptyEval.overallPassed)
        XCTAssertEqual(emptyEval.failureReasons, [.insufficientValidationSamples])
    }

    func testEvaluatorRejectsInsufficientSamplesOrMissingDisplayCoverage() throws {
        let headOnly = try makeExactLinearModel(mode: .headOnly)
        let headAndPupil = try makeExactLinearModel(mode: .headAndPupil)
        let displays = [mainDisplay, externalDisplay]
        let allTargets = ValidationPointGenerator.generate(for: displays)

        // 1. 全 10 点中メイン画面の 5 点だけ採取（外部画面が 0 点）→ 誤差 0 でも不合格（サンプル不足）
        let mainOnlySamples = allTargets
            .filter { $0.displayUUID == mainDisplay.uuid }
            .map { target in
                GazeCalibrationSample(
                    sample: makeFaceSample(yaw: target.point.x / 1000.0, pitch: target.point.y / 1000.0),
                    target: target.point
                )
            }
        let missingDisplayReport = try XCTUnwrap(
            GazeValidationEvaluator.evaluate(
                samples: mainOnlySamples,
                totalValidationPointCount: allTargets.count,
                displays: displays,
                cameraID: cameraID,
                headOnlyModel: headOnly,
                headAndPupilModel: headAndPupil,
                visionDiagnostics: VisionHeadPoseDiagnosticsCollector.summarize(samples: mainOnlySamples.map(\.sample))
            )
        )
        XCTAssertFalse(missingDisplayReport.headOnly.evaluation.overallPassed)
        XCTAssertEqual(missingDisplayReport.headOnly.evaluation.failureReasons, [.insufficientValidationSamples])
        XCTAssertEqual(missingDisplayReport.headAndPupil?.evaluation.overallPassed, false)
        XCTAssertEqual(missingDisplayReport.headAndPupil?.evaluation.failureReasons, [.insufficientValidationSamples])
        XCTAssertTrue(missingDisplayReport.recommendedRecalibration)

        // 2. 全 10 点中 4 点のみ採取（両画面に 2 点ずつあるが半分未満）→ 誤差 0 でも不合格（サンプル不足）
        let twoPerDisplayTargets = Array(allTargets.filter { $0.displayUUID == mainDisplay.uuid }.prefix(2))
            + Array(allTargets.filter { $0.displayUUID == externalDisplay.uuid }.prefix(2))
        let lessThanHalfSamples = twoPerDisplayTargets.map { target in
            GazeCalibrationSample(
                sample: makeFaceSample(yaw: target.point.x / 1000.0, pitch: target.point.y / 1000.0),
                target: target.point
            )
        }
        let lessThanHalfReport = try XCTUnwrap(
            GazeValidationEvaluator.evaluate(
                samples: lessThanHalfSamples,
                totalValidationPointCount: allTargets.count,
                displays: displays,
                cameraID: cameraID,
                headOnlyModel: headOnly,
                headAndPupilModel: headAndPupil,
                visionDiagnostics: VisionHeadPoseDiagnosticsCollector.summarize(samples: lessThanHalfSamples.map(\.sample))
            )
        )
        XCTAssertFalse(lessThanHalfReport.headOnly.evaluation.overallPassed)
        XCTAssertEqual(lessThanHalfReport.headOnly.evaluation.failureReasons, [.insufficientValidationSamples])
        XCTAssertEqual(lessThanHalfReport.headAndPupil?.evaluation.overallPassed, false)
        XCTAssertTrue(lessThanHalfReport.recommendedRecalibration)

        // 3. 単一画面 5 点中 2 点（半分 2.5 に満たない）→ 不合格、3 点（半分以上）→ 合格
        let singleTargets = ValidationPointGenerator.generate(for: [mainDisplay])
        let twoOfFiveSamples = singleTargets.prefix(2).map { target in
            GazeCalibrationSample(
                sample: makeFaceSample(yaw: target.point.x / 1000.0, pitch: target.point.y / 1000.0),
                target: target.point
            )
        }
        let twoOfFiveReport = try XCTUnwrap(
            GazeValidationEvaluator.evaluate(
                samples: twoOfFiveSamples,
                totalValidationPointCount: singleTargets.count,
                displays: [mainDisplay],
                cameraID: cameraID,
                headOnlyModel: headOnly,
                headAndPupilModel: headAndPupil,
                visionDiagnostics: VisionHeadPoseDiagnosticsCollector.summarize(samples: twoOfFiveSamples.map(\.sample))
            )
        )
        XCTAssertFalse(twoOfFiveReport.headOnly.evaluation.overallPassed)
        XCTAssertEqual(twoOfFiveReport.headOnly.evaluation.failureReasons, [.insufficientValidationSamples])
        XCTAssertTrue(twoOfFiveReport.recommendedRecalibration)

        let threeOfFiveSamples = singleTargets.prefix(3).map { target in
            GazeCalibrationSample(
                sample: makeFaceSample(yaw: target.point.x / 1000.0, pitch: target.point.y / 1000.0),
                target: target.point
            )
        }
        let threeOfFiveReport = try XCTUnwrap(
            GazeValidationEvaluator.evaluate(
                samples: threeOfFiveSamples,
                totalValidationPointCount: singleTargets.count,
                displays: [mainDisplay],
                cameraID: cameraID,
                headOnlyModel: headOnly,
                headAndPupilModel: headAndPupil,
                visionDiagnostics: VisionHeadPoseDiagnosticsCollector.summarize(samples: threeOfFiveSamples.map(\.sample))
            )
        )
        XCTAssertTrue(threeOfFiveReport.headOnly.evaluation.overallPassed)
        XCTAssertEqual(threeOfFiveReport.headAndPupil?.evaluation.overallPassed, true)
        XCTAssertFalse(threeOfFiveReport.recommendedRecalibration)
    }

    // MARK: - 4. 頭のみ vs 瞳補正あり比較 & Vision 診断

    func testEvaluatorComparesHeadOnlyAndHeadAndPupilOnSameSamples() throws {
        // 頭のみモデルは +220pt の定数ズレ、瞳補正ありモデルは瞳項 (-180 * 1.0 = -180pt) で誤差を 40pt に抑える。
        let headOnly = try makeExactLinearModel(mode: .headOnly, offsetX: 220)
        let headAndPupil = try makeExactLinearModel(mode: .headAndPupil, offsetX: 220, pupilWeightX: -180)
        let displays = [mainDisplay, externalDisplay]
        let targets = ValidationPointGenerator.generate(for: displays)

        let samples = targets.map { target -> GazeCalibrationSample in
            let face = makeFaceSample(
                yaw: target.point.x / 1000.0,
                pitch: target.point.y / 1000.0,
                pupil: NormalizedPoint(x: 1.0, y: 0.5)
            )
            return GazeCalibrationSample(sample: face, target: target.point)
        }

        let diagnostics = VisionHeadPoseDiagnosticsCollector.summarize(samples: samples.map(\.sample))
        let report = try XCTUnwrap(
            GazeValidationEvaluator.evaluate(
                samples: samples,
                totalValidationPointCount: targets.count,
                displays: displays,
                cameraID: cameraID,
                headOnlyModel: headOnly,
                headAndPupilModel: headAndPupil,
                visionDiagnostics: diagnostics,
                measuredAt: Date(timeIntervalSince1970: 1_760_000_000)
            )
        )

        XCTAssertEqual(report.validationPointCount, 10)
        XCTAssertEqual(report.collectedSampleCount, 10)
        XCTAssertEqual(report.pointComparisons.count, 10)

        // 頭のみ: 220pt ズレ（短辺 900 側で 0.244 > 0.20）→ 不合格
        XCTAssertEqual(report.headOnly.metrics.medianError, 220.0, accuracy: 1e-9)
        XCTAssertFalse(report.headOnly.evaluation.overallPassed)

        // 瞳補正あり: 40pt ズレ → 合格・推奨モードに選ばれる
        let pupilSummary = try XCTUnwrap(report.headAndPupil)
        XCTAssertEqual(pupilSummary.metrics.medianError, 40.0, accuracy: 1e-9)
        XCTAssertTrue(pupilSummary.evaluation.overallPassed)
        XCTAssertEqual(report.preferredMode, .headAndPupil)
        XCTAssertFalse(report.recommendedRecalibration)
    }

    func testVisionDiagnosticsReportsValidRateRangeAndCoarseQuantization() throws {
        var collector = VisionHeadPoseDiagnosticsCollector()

        // 10 フレーム:
        // - yaw: 全フレーム有効、細かい連続変化（0.01 rad 刻み）→ 非量子化（良好）
        // - pitch: 8/10 フレーム有効、0.26 rad（約 15°）刻みで粗く量子化 → isCoarselyQuantized == true
        // - roll: 全フレーム欠損 → validRate == 0.0
        for idx in 0..<10 {
            let yaw = -0.05 + Double(idx) * 0.01
            let pitch: Double? = idx < 8 ? Double(idx / 3) * 0.26 : nil
            let sample = makeFaceSample(
                timestamp: Double(idx) * 0.1,
                yaw: yaw,
                pitch: pitch,
                roll: nil,
                pupil: idx % 2 == 0 ? NormalizedPoint(x: 0.5, y: 0.5) : nil
            )
            collector.record(sample)
        }

        let diag = collector.finalize()
        XCTAssertEqual(diag.totalFrameCount, 10)
        XCTAssertEqual(diag.completePoseFrameCount, 0)
        XCTAssertEqual(diag.completePoseRate, 0.0, accuracy: 1e-9)
        XCTAssertEqual(diag.pupilDetectedFrameCount, 5)
        XCTAssertEqual(diag.pupilValidRate, 0.5, accuracy: 1e-9)

        XCTAssertEqual(diag.yaw.validRate, 1.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(diag.yaw.range), 0.09, accuracy: 1e-9)
        XCTAssertEqual(diag.yaw.uniqueValueCount, 10)
        XCTAssertEqual(try XCTUnwrap(diag.yaw.minimumNonZeroStep), 0.01, accuracy: 1e-9)
        XCTAssertFalse(diag.yaw.isCoarselyQuantized)

        XCTAssertEqual(diag.pitch.validRate, 0.8, accuracy: 1e-9)
        XCTAssertEqual(diag.pitch.uniqueValueCount, 3)
        XCTAssertEqual(try XCTUnwrap(diag.pitch.minimumNonZeroStep), 0.26, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(diag.pitch.medianNonZeroStep), 0.26, accuracy: 1e-9)
        XCTAssertTrue(diag.pitch.isCoarselyQuantized)

        XCTAssertEqual(diag.roll.validRate, 0.0, accuracy: 1e-9)
        XCTAssertNil(diag.roll.range)
        XCTAssertTrue(diag.hasCoarseQuantizationWarning)
    }

    // MARK: - 5. JSON / CSV 書き出しとプライバシー制約

    func testExportJSONAndCSVContainsOnlyNumericSummaryAndRoundTrips() throws {
        let headOnly = try makeExactLinearModel(mode: .headOnly, offsetX: 50)
        let headAndPupil = try makeExactLinearModel(mode: .headAndPupil, offsetX: 30)
        let displays = [mainDisplay]
        let targets = ValidationPointGenerator.generate(for: displays)
        let samples = targets.map { target in
            GazeCalibrationSample(
                sample: makeFaceSample(yaw: target.point.x / 1000.0, pitch: target.point.y / 1000.0),
                target: target.point
            )
        }
        let report = try XCTUnwrap(
            GazeValidationEvaluator.evaluate(
                samples: samples,
                displays: displays,
                cameraID: cameraID,
                headOnlyModel: headOnly,
                headAndPupilModel: headAndPupil,
                visionDiagnostics: VisionHeadPoseDiagnosticsCollector.summarize(samples: samples.map(\.sample)),
                measuredAt: Date(timeIntervalSince1970: 1_760_000_123.5)
            )
        )

        let jsonData = try ValidationReportExporter.encodeJSON(report)
        let decoded = try ValidationReportExporter.decodeJSON(jsonData)
        XCTAssertEqual(decoded, report)

        let jsonText = try XCTUnwrap(String(data: jsonData, encoding: .utf8))
        let csvText = ValidationReportExporter.encodeCSV(report)
        let summaryText = ValidationReportExporter.formattedSummaryText(report)

        // CSV に各セクションが含まれること
        XCTAssertTrue(csvText.contains("meta,summary"))
        XCTAssertTrue(csvText.contains("model_summary,pass,headOnly"))
        XCTAssertTrue(csvText.contains("model_summary,pass,headAndPupil"))
        XCTAssertTrue(csvText.contains("vision_overview,frames"))
        XCTAssertTrue(csvText.contains("vision_axis,yaw"))
        XCTAssertTrue(csvText.contains("point_error,0"))

        // サマリーテキストに比較項目・判定が含まれること
        XCTAssertTrue(summaryText.contains("頭のみモデル"))
        XCTAssertTrue(summaryText.contains("瞳補正ありモデル"))
        XCTAssertTrue(summaryText.contains("Apple Vision 姿勢診断サマリー"))

        // プライバシー制約: JSON / CSV に生特徴量・画像キーが一切含まれないこと
        let forbiddenKeys = [
            "boundingBox",
            "leftEye",
            "rightEye",
            "aspectRatio",
            "pupilRelativePosition",
            "pixelBuffer",
            "image",
        ]
        for key in forbiddenKeys {
            XCTAssertFalse(jsonText.contains("\"\(key)\""), "JSON must not contain '\(key)'")
            XCTAssertFalse(csvText.contains(key), "CSV must not contain '\(key)'")
        }

        // 新規ソース群にネットワーク API が含まれないこと
        let testFileURL = URL(fileURLWithPath: #filePath)
        let coreDir = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("src/KokokamoCore")

        for filename in [
            "GazeOverlayWindowController.swift",
            "GazeValidation.swift",
            "ValidationSessionCoordinator.swift",
            "GazePrototypeController.swift",
        ] {
            let source = try String(contentsOf: coreDir.appendingPathComponent(filename), encoding: .utf8)
            XCTAssertFalse(source.contains("URLSession"), "\(filename) must not use URLSession")
            XCTAssertFalse(source.contains("NWConnection"), "\(filename) must not use NWConnection")
        }
    }
}
