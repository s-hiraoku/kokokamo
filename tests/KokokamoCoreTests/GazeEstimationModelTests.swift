import Foundation
import XCTest
@testable import KokokamoCore

final class GazeEstimationModelTests: XCTestCase {
    // テストを完全決定的に保つための簡易 LCG 乱数生成器。
    private struct DeterministicRNG {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed
        }

        mutating func nextUnitSigned() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let fraction = Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF)
            return fraction * 2.0 - 1.0
        }
    }

    private func makeFaceSample(
        timestamp: TimeInterval = 0,
        yaw: Double?,
        pitch: Double?,
        roll: Double? = 0.0,
        faceCenter: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.5),
        faceSize: NormalizedSize = NormalizedSize(width: 0.28, height: 0.34),
        leftPupil: NormalizedPoint? = nil,
        rightPupil: NormalizedPoint? = nil
    ) -> FaceFeatureSample {
        let boundingBox = NormalizedRect(
            x: faceCenter.x - faceSize.width / 2.0,
            y: faceCenter.y - faceSize.height / 2.0,
            width: faceSize.width,
            height: faceSize.height
        )
        let headPose = HeadPose(yaw: yaw, pitch: pitch, roll: roll)
        let leftEye = leftPupil.map { EyeFeature(pupilRelativePosition: $0, aspectRatio: 0.3) }
        let rightEye = rightPupil.map { EyeFeature(pupilRelativePosition: $0, aspectRatio: 0.3) }
        let quality = FaceFeatureQuality(
            leftEyeAspectRatio: leftEye?.aspectRatio,
            rightEyeAspectRatio: rightEye?.aspectRatio,
            averageEyeAspectRatio: (leftEye != nil || rightEye != nil) ? 0.3 : nil,
            hasLeftPupil: leftPupil != nil,
            hasRightPupil: rightPupil != nil,
            isLikelyBlinking: false,
            hasCompleteHeadPose: headPose.isComplete
        )
        return FaceFeatureSample(
            timestamp: timestamp,
            confidence: 0.95,
            headPose: headPose,
            boundingBox: boundingBox,
            leftEye: leftEye,
            rightEye: rightEye,
            quality: quality
        )
    }

    /// 1 画面（1440×900）用の 3×3 キャリブレーション点と独立した検証点を生成する。
    ///
    /// 頭の向き（yaw/pitch）を主信号、顔位置の微小変動と瞳相対位置を補助信号とし、
    /// 現実的な微小計測ノイズを加えた合成データを作る。
    private func makeSingleScreenDataset(
        pupilNoiseAmplitude: Double,
        pupilSignalStrength: Double = 0.08,
        seed: UInt64 = 42
    ) -> (train: [GazeCalibrationSample], validation: [GazeCalibrationSample]) {
        var rng = DeterministicRNG(seed: seed)
        let screenWidth = 1440.0
        let screenHeight = 900.0

        func sampleFor(target: QuartzPoint) -> GazeCalibrationSample {
            let nx = (target.x - screenWidth / 2.0) / (screenWidth / 2.0)   // -1 .. 1
            let ny = (target.y - screenHeight / 2.0) / (screenHeight / 2.0) // -1 .. 1

            let yaw = 0.28 * nx + 0.008 * rng.nextUnitSigned()
            let pitch = -0.20 * ny + 0.008 * rng.nextUnitSigned()
            let roll = 0.015 * rng.nextUnitSigned()
            let faceCenter = NormalizedPoint(
                x: 0.50 + 0.025 * nx + 0.004 * rng.nextUnitSigned(),
                y: 0.50 - 0.020 * ny + 0.004 * rng.nextUnitSigned()
            )
            let faceSize = NormalizedSize(
                width: 0.28 + 0.005 * rng.nextUnitSigned(),
                height: 0.34 + 0.005 * rng.nextUnitSigned()
            )

            // 瞳は視線方向にわずかに追従しつつ、独立したノイズが乗る。
            let pupilX = 0.50 + pupilSignalStrength * nx + pupilNoiseAmplitude * rng.nextUnitSigned()
            let pupilY = 0.50 - pupilSignalStrength * ny + pupilNoiseAmplitude * rng.nextUnitSigned()
            let leftPupil = NormalizedPoint(
                x: pupilX + 0.005 * rng.nextUnitSigned(),
                y: pupilY + 0.005 * rng.nextUnitSigned()
            )
            let rightPupil = NormalizedPoint(
                x: pupilX + 0.005 * rng.nextUnitSigned(),
                y: pupilY + 0.005 * rng.nextUnitSigned()
            )

            let face = makeFaceSample(
                yaw: yaw,
                pitch: pitch,
                roll: roll,
                faceCenter: faceCenter,
                faceSize: faceSize,
                leftPupil: leftPupil,
                rightPupil: rightPupil
            )
            return GazeCalibrationSample(sample: face, target: target)
        }

        // 3×3 の 9 点（画面端から 10% 内側）
        let xs = [0.1, 0.5, 0.9].map { $0 * screenWidth }
        let ys = [0.1, 0.5, 0.9].map { $0 * screenHeight }
        var train: [GazeCalibrationSample] = []
        for y in ys {
            for x in xs {
                train.append(sampleFor(target: QuartzPoint(x: x, y: y)))
            }
        }

        // キャリブレーション点と重ならない 16 点の検証点
        let valXs = [0.2, 0.4, 0.6, 0.8].map { $0 * screenWidth }
        let valYs = [0.2, 0.4, 0.6, 0.8].map { $0 * screenHeight }
        var validation: [GazeCalibrationSample] = []
        for y in valYs {
            for x in valXs {
                validation.append(sampleFor(target: QuartzPoint(x: x, y: y)))
            }
        }

        return (train, validation)
    }

    // MARK: - 1. 頭のみモード・瞳補正ありモードの学習・推論と過学習防止

    func testHeadOnlyAndHeadAndPupilModesGeneralizeWithoutOverfittingOn9Points() throws {
        let (train, validation) = makeSingleScreenDataset(pupilNoiseAmplitude: 0.02, seed: 101)
        let shortEdge = 900.0

        let headOnlyModel = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(mode: .headOnly)
        )
        let headAndPupilModel = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(mode: .headAndPupil)
        )

        // 9 点ではデフォルトの .automatic(minimumSamples: 15) により非線形項がオフになり過学習を防ぐ。
        XCTAssertFalse(headOnlyModel.usesNonlinearTerms)
        XCTAssertFalse(headAndPupilModel.usesNonlinearTerms)
        XCTAssertEqual(headOnlyModel.parameters.weightsX.count, 7)
        XCTAssertEqual(headAndPupilModel.parameters.weightsX.count, 9)

        let headOnlyMetrics = try XCTUnwrap(headOnlyModel.evaluate(samples: validation))
        let headAndPupilMetrics = try XCTUnwrap(headAndPupilModel.evaluate(samples: validation))

        // DESIGN.md の継続判断目安（中央値 <= 短辺の1/5 = 180pt, p90 <= 短辺の1/3 = 300pt）を大きく下回ること。
        XCTAssertLessThan(headOnlyMetrics.medianError, shortEdge / 10.0)
        XCTAssertLessThan(headOnlyMetrics.p90Error, shortEdge / 6.0)
        XCTAssertLessThan(headAndPupilMetrics.medianError, shortEdge / 10.0)
        XCTAssertLessThan(headAndPupilMetrics.p90Error, shortEdge / 6.0)
    }

    func testHeadAndPupilModeReducesErrorWhenPupilCarriesIndependentResidualSignal() throws {
        var rng = DeterministicRNG(seed: 202)
        let screenWidth = 1440.0
        let screenHeight = 900.0

        // 頭の向きだけでは説明しきれない 140pt 程度の独立な瞳残差を含む合成データ。
        func makeSample(nx: Double, ny: Double, eyeOffsetX: Double, eyeOffsetY: Double) -> GazeCalibrationSample {
            let yaw = 0.25 * nx + 0.002 * rng.nextUnitSigned()
            let pitch = -0.18 * ny + 0.002 * rng.nextUnitSigned()
            let pupil = NormalizedPoint(x: 0.5 + 0.20 * eyeOffsetX, y: 0.5 + 0.20 * eyeOffsetY)
            let target = QuartzPoint(
                x: screenWidth / 2.0 + 500.0 * nx + 140.0 * eyeOffsetX,
                y: screenHeight / 2.0 + 300.0 * ny + 100.0 * eyeOffsetY
            )
            return GazeCalibrationSample(
                sample: makeFaceSample(yaw: yaw, pitch: pitch, leftPupil: pupil, rightPupil: pupil),
                target: target
            )
        }

        // 頭位置と瞳オフセットが直交するよう 18 点を生成
        var train: [GazeCalibrationSample] = []
        let grid = [-0.8, 0.0, 0.8]
        for (idx, ny) in grid.enumerated() {
            for (jdx, nx) in grid.enumerated() {
                let sign: Double = ((idx + jdx) % 2 == 0) ? 1.0 : -1.0
                train.append(makeSample(nx: nx, ny: ny, eyeOffsetX: sign * 0.8, eyeOffsetY: -sign * 0.6))
                train.append(makeSample(nx: nx, ny: ny, eyeOffsetX: -sign * 0.8, eyeOffsetY: sign * 0.6))
            }
        }

        var validation: [GazeCalibrationSample] = []
        for ny in [-0.5, 0.5] {
            for nx in [-0.5, 0.5] {
                validation.append(makeSample(nx: nx, ny: ny, eyeOffsetX: 0.9, eyeOffsetY: -0.7))
                validation.append(makeSample(nx: nx, ny: ny, eyeOffsetX: -0.9, eyeOffsetY: 0.7))
            }
        }

        let headOnly = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(mode: .headOnly, nonlinearTerms: .disabled)
        )
        let headAndPupil = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(mode: .headAndPupil, nonlinearTerms: .disabled)
        )

        let headOnlyMetrics = try XCTUnwrap(headOnly.evaluate(samples: validation))
        let pupilMetrics = try XCTUnwrap(headAndPupil.evaluate(samples: validation))

        XCTAssertLessThan(pupilMetrics.meanError, headOnlyMetrics.meanError)
    }

    // MARK: - 2. 瞳項への強い正則化によるノイズ耐性

    func testStrongPupilRegularizationPreventsPredictionExplosionUnderLargePupilNoise() throws {
        // 学習時にも頭と瞳が共線かつ瞳にノイズが混じる現実的なデータで比較する。
        let (train, _) = makeSingleScreenDataset(pupilNoiseAmplitude: 0.03, pupilSignalStrength: 0.12, seed: 303)

        let stronglyRegularized = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(
                mode: .headAndPupil,
                headRegularization: 0.5,
                pupilRegularization: 15.0,
                nonlinearTerms: .disabled
            )
        )
        let weaklyRegularized = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(
                mode: .headAndPupil,
                headRegularization: 0.5,
                pupilRegularization: 0.05,
                nonlinearTerms: .disabled
            )
        )

        // 同じ頭姿勢のまま、推論時に瞳検出が大きく暴れた（±0.45 ズレた）ケースを比較する。
        let baselineSample = makeFaceSample(
            yaw: 0.05,
            pitch: -0.02,
            roll: 0.0,
            faceCenter: NormalizedPoint(x: 0.5, y: 0.5),
            leftPupil: NormalizedPoint(x: 0.52, y: 0.50),
            rightPupil: NormalizedPoint(x: 0.52, y: 0.50)
        )
        let extremePupilNoiseSample = makeFaceSample(
            yaw: 0.05,
            pitch: -0.02,
            roll: 0.0,
            faceCenter: NormalizedPoint(x: 0.5, y: 0.5),
            leftPupil: NormalizedPoint(x: 0.97, y: 0.05),
            rightPupil: NormalizedPoint(x: 0.97, y: 0.05)
        )

        let strongBase = try XCTUnwrap(stronglyRegularized.predict(from: baselineSample))
        let strongNoisy = try XCTUnwrap(stronglyRegularized.predict(from: extremePupilNoiseSample))
        let strongShift = hypot(strongNoisy.x - strongBase.x, strongNoisy.y - strongBase.y)

        let weakBase = try XCTUnwrap(weaklyRegularized.predict(from: baselineSample))
        let weakNoisy = try XCTUnwrap(weaklyRegularized.predict(from: extremePupilNoiseSample))
        let weakShift = hypot(weakNoisy.x - weakBase.x, weakNoisy.y - weakBase.y)

        // 強い正則化では瞳の重みが小さく抑えられ、極端な瞳ノイズでも画面を大きく外れて暴れない。
        XCTAssertLessThan(strongShift, weakShift * 0.5)
        XCTAssertLessThan(strongShift, 220.0)

        // さらに、学習時の瞳項の重みノルム自体が弱正則化より明確に小さいことも確認する。
        let strongPupilNorm = hypot(
            stronglyRegularized.parameters.weightsX[7],
            stronglyRegularized.parameters.weightsY[8]
        )
        let weakPupilNorm = hypot(
            weaklyRegularized.parameters.weightsX[7],
            weaklyRegularized.parameters.weightsY[8]
        )
        XCTAssertLessThan(strongPupilNorm, weakPupilNorm * 0.5)
    }

    func testLowVariancePupilTrainingDataDoesNotAmplifyPupilNoise() throws {
        // 頭は固定で、瞳 X だけがごくわずかに正解 X と相関する学習データ。
        let levels = [(0.4998, 220.0), (0.5, 720.0), (0.5002, 1220.0)]
        let train = levels.flatMap { pupilX, targetX -> [GazeCalibrationSample] in
            let pupil = NormalizedPoint(x: pupilX, y: 0.5)
            let item = GazeCalibrationSample(
                sample: makeFaceSample(yaw: 0, pitch: 0, leftPupil: pupil, rightPupil: pupil),
                target: QuartzPoint(x: targetX, y: 450)
            )
            return [item, item, item]
        }
        let model = try GazeEstimationModel.train(samples: train)

        let center = NormalizedPoint(x: 0.5, y: 0.5)
        let noisy = NormalizedPoint(x: 0.95, y: 0.5)
        let base = try XCTUnwrap(model.predict(
            from: makeFaceSample(yaw: 0, pitch: 0, leftPupil: center, rightPupil: center)
        ))
        let shifted = try XCTUnwrap(model.predict(
            from: makeFaceSample(yaw: 0, pitch: 0, leftPupil: noisy, rightPupil: noisy)
        ))

        XCTAssertLessThan(hypot(shifted.x - base.x, shifted.y - base.y), 100.0)
    }

    func testDisplayHitRateDoesNotCountOffScreenPredictions() throws {
        let display = DisplayInfo(
            uuid: "MAIN-DISPLAY",
            frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
            backingScaleFactor: 2,
            isMain: true
        )
        let (train, _) = makeSingleScreenDataset(pupilNoiseAmplitude: 0.02, seed: 707)
        let model = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(mode: .headOnly)
        )

        let center = QuartzPoint(x: 720, y: 450)
        let onScreen = GazeCalibrationSample(sample: makeFaceSample(yaw: 0, pitch: 0), target: center)
        let offScreen = GazeCalibrationSample(sample: makeFaceSample(yaw: 2.0, pitch: 0), target: center)
        let predicted = try XCTUnwrap(model.predict(from: offScreen.sample))
        XCTAssertGreaterThan(predicted.x, display.frame.width)

        let metrics = try XCTUnwrap(model.evaluate(samples: [onScreen, offScreen], displays: [display]))
        XCTAssertEqual(try XCTUnwrap(metrics.displayHitRate), 0.5, accuracy: 1e-12)
    }

    // MARK: - 3. 非線形 2 次項の切り替えとマルチディスプレイ精度

    func testNonlinearTermsActivateAutomaticallyForMultiDisplayAndImproveCurvedAccuracy() throws {
        var rng = DeterministicRNG(seed: 404)
        let displays = [
            DisplayInfo(
                uuid: "MAIN-DISPLAY",
                frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
                backingScaleFactor: 2,
                isMain: true
            ),
            DisplayInfo(
                uuid: "RIGHT-DISPLAY",
                frame: QuartzRect(x: 1440, y: -90, width: 1920, height: 1080),
                backingScaleFactor: 2,
                isMain: false
            ),
        ]

        // 2 画面にまたがる広い視野で、画面端ほど 2 次歪みが効く合成モデル。
        func makeMultiDisplaySample(target: QuartzPoint) -> GazeCalibrationSample {
            let nx = (target.x - 1680.0) / 1680.0
            let ny = (target.y - 450.0) / 540.0
            // 逆写像として、目標座標が yaw/pitch の線形 + 2 次項で決まるデータを作る。
            let yaw = 0.50 * nx
            let pitch = -0.30 * ny
            // target 自体を yaw, pitch の 2 次式から生成（厳密な合成真値）
            let trueX = 1680.0 + 3100.0 * yaw + 950.0 * yaw * yaw + 180.0 * yaw * pitch
            let trueY = 450.0 - 1700.0 * pitch + 520.0 * pitch * pitch - 140.0 * yaw * pitch
            let sample = makeFaceSample(
                yaw: yaw + 0.004 * rng.nextUnitSigned(),
                pitch: pitch + 0.004 * rng.nextUnitSigned(),
                roll: 0.01 * rng.nextUnitSigned(),
                faceCenter: NormalizedPoint(x: 0.5 + 0.02 * nx, y: 0.5 - 0.015 * ny),
                leftPupil: NormalizedPoint(x: 0.5 + 0.08 * nx, y: 0.5 - 0.08 * ny),
                rightPupil: NormalizedPoint(x: 0.5 + 0.08 * nx, y: 0.5 - 0.08 * ny)
            )
            return GazeCalibrationSample(sample: sample, target: QuartzPoint(x: trueX, y: trueY))
        }

        var train: [GazeCalibrationSample] = []
        for display in displays {
            for fy in [0.12, 0.5, 0.88] {
                for fx in [0.12, 0.5, 0.88] {
                    let point = QuartzPoint(
                        x: display.frame.x + display.frame.width * fx,
                        y: display.frame.y + display.frame.height * fy
                    )
                    train.append(makeMultiDisplaySample(target: point))
                }
            }
        }
        XCTAssertEqual(train.count, 18)

        var validation: [GazeCalibrationSample] = []
        for display in displays {
            for fy in [0.25, 0.75] {
                for fx in [0.25, 0.5, 0.75] {
                    let point = QuartzPoint(
                        x: display.frame.x + display.frame.width * fx,
                        y: display.frame.y + display.frame.height * fy
                    )
                    validation.append(makeMultiDisplaySample(target: point))
                }
            }
        }

        let linearModel = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(
                mode: .headAndPupil,
                nonlinearTerms: .disabled
            )
        )
        let autoNonlinearModel = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(
                mode: .headAndPupil,
                nonlinearRegularization: 3.0,
                nonlinearTerms: .automatic(minimumSamples: 15)
            )
        )

        XCTAssertFalse(linearModel.usesNonlinearTerms)
        XCTAssertTrue(autoNonlinearModel.usesNonlinearTerms)
        XCTAssertEqual(autoNonlinearModel.parameters.weightsX.count, 12)

        let linearMetrics = try XCTUnwrap(linearModel.evaluate(samples: validation, displays: displays))
        let nonlinearMetrics = try XCTUnwrap(autoNonlinearModel.evaluate(samples: validation, displays: displays))

        XCTAssertLessThan(nonlinearMetrics.meanError, linearMetrics.meanError)
        XCTAssertLessThan(nonlinearMetrics.medianError, 90.0)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(nonlinearMetrics.displayHitRate), 0.9)
    }

    func testNonlinearTermsEnabledOn9PointsRemainsStableUnderStrongRegularization() throws {
        let (train, validation) = makeSingleScreenDataset(pupilNoiseAmplitude: 0.02, seed: 505)

        let model = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(
                mode: .headAndPupil,
                headRegularization: 0.5,
                pupilRegularization: 15.0,
                nonlinearRegularization: 15.0,
                nonlinearTerms: .enabled
            )
        )

        XCTAssertTrue(model.usesNonlinearTerms)
        let metrics = try XCTUnwrap(model.evaluate(samples: validation))
        XCTAssertLessThan(metrics.medianError, 100.0)
        XCTAssertLessThan(metrics.p90Error, 160.0)
    }

    // MARK: - 4. 欠損・定数特徴量・シリアライズ・エラー処理

    func testMissingPupilsAndConstantFeaturesDegradeSafely() throws {
        // roll・faceSize が完全に定数で、かつ一部の学習サンプルで瞳が欠損しているケース。
        var train: [GazeCalibrationSample] = []
        let coords: [(Double, Double)] = [
            (-0.2, -0.15), (0.0, -0.15), (0.2, -0.15),
            (-0.2, 0.0), (0.0, 0.0), (0.2, 0.0),
            (-0.2, 0.15), (0.0, 0.15), (0.2, 0.15),
        ]
        for (idx, (yaw, pitch)) in coords.enumerated() {
            let pupil: NormalizedPoint? = (idx == 4) ? nil : NormalizedPoint(x: 0.5 + yaw, y: 0.5 + pitch)
            let sample = makeFaceSample(
                yaw: yaw,
                pitch: pitch,
                roll: 0.0,
                faceCenter: NormalizedPoint(x: 0.5, y: 0.5),
                faceSize: NormalizedSize(width: 0.3, height: 0.3),
                leftPupil: pupil,
                rightPupil: idx % 3 == 0 ? nil : pupil
            )
            let target = QuartzPoint(x: 720 + 2500 * yaw, y: 450 + 2000 * pitch)
            train.append(GazeCalibrationSample(sample: sample, target: target))
        }

        let model = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(mode: .headAndPupil)
        )

        // 推論時に両目とも瞳未検出でも頭特徴量ベースで有限な座標を返す。
        let noPupilSample = makeFaceSample(yaw: 0.1, pitch: -0.05, leftPupil: nil, rightPupil: nil)
        let predicted = try XCTUnwrap(model.predict(from: noPupilSample))
        XCTAssertTrue(predicted.x.isFinite && predicted.y.isFinite)
        XCTAssertEqual(predicted.x, 720 + 2500 * 0.1, accuracy: 80.0)
        XCTAssertEqual(predicted.y, 450 + 2000 * -0.05, accuracy: 80.0)

        // 頭の向きが欠損しているフレームは nil を返す。
        let incompleteHead = makeFaceSample(yaw: 0.1, pitch: nil, roll: 0.0)
        XCTAssertNil(model.predict(from: incompleteHead))
    }

    func testParametersCodableRoundTripPreservesExactPredictions() throws {
        let (train, validation) = makeSingleScreenDataset(pupilNoiseAmplitude: 0.02, seed: 606)
        let model = try GazeEstimationModel.train(
            samples: train,
            configuration: GazeModelConfiguration(mode: .headAndPupil, nonlinearTerms: .enabled)
        )

        let data = try JSONEncoder().encode(model.parameters)
        let decodedParams = try JSONDecoder().decode(GazeModelParameters.self, from: data)
        let restoredModel = try GazeEstimationModel(parameters: decodedParams)

        XCTAssertEqual(restoredModel, model)
        for item in validation {
            let p1 = try XCTUnwrap(model.predict(from: item.sample))
            let p2 = try XCTUnwrap(restoredModel.predict(from: item.sample))
            XCTAssertEqual(p1.x, p2.x, accuracy: 1e-12)
            XCTAssertEqual(p1.y, p2.y, accuracy: 1e-12)
        }
    }

    func testTrainingValidationErrors() {
        let sample = makeFaceSample(yaw: 0, pitch: 0, roll: 0)
        let item = GazeCalibrationSample(sample: sample, target: QuartzPoint(x: 100, y: 100))

        XCTAssertThrowsError(try GazeEstimationModel.train(samples: [item, item])) { error in
            XCTAssertEqual(error as? GazeModelError, .insufficientSamples(required: 3, actual: 2))
        }

        let badConfig = GazeModelConfiguration(headRegularization: 0)
        XCTAssertThrowsError(try GazeEstimationModel.train(samples: [item, item, item], configuration: badConfig)) { error in
            XCTAssertEqual(error as? GazeModelError, .invalidRegularization)
        }

        let incomplete = GazeCalibrationSample(
            sample: makeFaceSample(yaw: 0, pitch: nil, roll: 0),
            target: QuartzPoint(x: 100, y: 100)
        )
        XCTAssertThrowsError(try GazeEstimationModel.train(samples: [item, incomplete, item])) { error in
            XCTAssertEqual(error as? GazeModelError, .incompleteHeadPose(sampleIndex: 1))
        }
    }
}
