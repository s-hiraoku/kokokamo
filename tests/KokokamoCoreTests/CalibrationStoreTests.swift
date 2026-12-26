import Foundation
import XCTest
@testable import KokokamoCore

final class CalibrationStoreTests: XCTestCase {
    private var temporaryDirectory: URL!

    private let builtInCamera = CameraIdentifier(uniqueID: "built-in-facetime-hd")
    private let externalCamera = CameraIdentifier(uniqueID: "usb-webcam-001")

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

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kokokamo-calibration-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory, FileManager.default.fileExists(atPath: temporaryDirectory.path) {
            try FileManager.default.removeItem(at: temporaryDirectory)
        }
    }

    private func makeSampleModel(mode: GazeModelMode = .headAndPupil) throws -> GazeEstimationModel {
        let coords: [(Double, Double)] = [
            (-0.2, -0.15), (0.0, -0.15), (0.2, -0.15),
            (-0.2, 0.0), (0.0, 0.0), (0.2, 0.0),
            (-0.2, 0.15), (0.0, 0.15), (0.2, 0.15),
        ]
        let samples = coords.map { yaw, pitch -> GazeCalibrationSample in
            let pupil = NormalizedPoint(x: 0.5 + 0.2 * yaw, y: 0.5 + 0.2 * pitch)
            let face = FaceFeatureSample(
                timestamp: 0,
                confidence: 0.95,
                headPose: HeadPose(yaw: yaw, pitch: pitch, roll: 0),
                boundingBox: NormalizedRect(x: 0.35, y: 0.35, width: 0.3, height: 0.3),
                leftEye: EyeFeature(pupilRelativePosition: pupil, aspectRatio: 0.3),
                rightEye: EyeFeature(pupilRelativePosition: pupil, aspectRatio: 0.3),
                quality: FaceFeatureQuality(
                    leftEyeAspectRatio: 0.3,
                    rightEyeAspectRatio: 0.3,
                    averageEyeAspectRatio: 0.3,
                    hasLeftPupil: true,
                    hasRightPupil: true,
                    isLikelyBlinking: false,
                    hasCompleteHeadPose: true
                )
            )
            return GazeCalibrationSample(
                sample: face,
                target: QuartzPoint(x: 720 + 2400 * yaw, y: 450 + 1800 * pitch)
            )
        }
        return try GazeEstimationModel.train(
            samples: samples,
            configuration: GazeModelConfiguration(mode: mode)
        )
    }

    // MARK: - 保存先・保存・読み込み

    func testDefaultDirectoryResolvesUnderApplicationSupportKokokamo() {
        let defaultDir = JSONCalibrationStore.defaultDirectoryURL()
        XCTAssertEqual(defaultDir.lastPathComponent, "kokokamo")
        XCTAssertTrue(defaultDir.path.contains("Application Support/kokokamo"))
    }

    func testSaveAndLoadRoundTripByCameraAndDisplayConfiguration() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let model = try makeSampleModel(mode: .headAndPupil)
        let key = CalibrationKey(cameraID: builtInCamera, displays: [mainDisplay, externalDisplay])
        let createdAt = Date(timeIntervalSince1970: 1_760_000_000.25)
        let metrics = GazeEvaluationMetrics(
            sampleCount: 8,
            meanError: 42.5,
            medianError: 38.0,
            p90Error: 71.2,
            maxError: 89.0,
            displayHitRate: 1.0
        )

        let record = CalibrationRecord(
            key: key,
            model: model,
            calibrationPointCount: 18,
            validationMetrics: metrics,
            createdAt: createdAt
        )

        try store.save(record)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL.path))

        // ディスプレイの並び順や UUID の大文字小文字が異なっても同一構成としてロードできる。
        var lowercasedExternal = externalDisplay
        lowercasedExternal.uuid = externalDisplay.uuid.lowercased()
        let lookup = try store.load(
            cameraID: builtInCamera,
            displays: [lowercasedExternal, mainDisplay]
        )

        guard case .calibrated(let loaded) = lookup else {
            XCTFail("Expected calibrated record, got \(lookup)")
            return
        }

        XCTAssertEqual(loaded.key, key)
        XCTAssertEqual(loaded.modelParameters, model.parameters)
        XCTAssertEqual(loaded.metadata.modelMode, .headAndPupil)
        XCTAssertEqual(loaded.metadata.calibrationPointCount, 18)
        XCTAssertEqual(loaded.metadata.validationMetrics, metrics)
        XCTAssertEqual(loaded.metadata.createdAt.timeIntervalSince1970, createdAt.timeIntervalSince1970, accuracy: 1e-3)

        let restoredModel = try loaded.makeModel()
        XCTAssertEqual(restoredModel, model)
        XCTAssertNil(try loaded.makeHeadOnlyModel())
    }

    func testSaveAndLoadRoundTripWithCompanionHeadOnlyModelPreservesPrivacy() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let headAndPupil = try makeSampleModel(mode: .headAndPupil)
        let headOnly = try makeSampleModel(mode: .headOnly)
        let key = CalibrationKey(cameraID: builtInCamera, displays: [mainDisplay, externalDisplay])

        let record = CalibrationRecord(
            key: key,
            model: headAndPupil,
            headOnlyModel: headOnly,
            calibrationPointCount: 18
        )
        try store.save(record)

        let lookup = try store.load(for: key)
        guard case .calibrated(let loaded) = lookup else {
            XCTFail("Expected calibrated record")
            return
        }
        XCTAssertEqual(try loaded.makeModel(), headAndPupil)
        XCTAssertEqual(try loaded.makeHeadOnlyModel(), headOnly)

        // 2 モデル同時保存時も生特徴量・画像キーは含まれない
        let jsonText = try String(contentsOf: store.fileURL, encoding: .utf8)
        for keyName in ["boundingBox", "leftEye", "rightEye", "aspectRatio", "pupilRelativePosition", "headPose", "image", "pixelBuffer"] {
            XCTAssertFalse(jsonText.contains("\"\(keyName)\""))
        }

        // 不正なモード（headAndPupil）を headOnlyModelParameters に入れたレコードは拒否される
        let invalidRecord = CalibrationRecord(
            key: key,
            model: headAndPupil,
            headOnlyModel: headAndPupil,
            calibrationPointCount: 18
        )
        XCTAssertThrowsError(try store.save(invalidRecord)) { error in
            XCTAssertEqual(error as? CalibrationStoreError, .invalidModelParameters)
        }
    }

    // MARK: - 構成不一致時のフォールバック

    func testReturnsUncalibratedWhenEmptyOrWhenCameraOrDisplayConfigurationChanges() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)

        // ファイル未作成時は未キャリブレーション
        XCTAssertEqual(
            try store.load(cameraID: builtInCamera, displays: [mainDisplay]),
            .uncalibrated
        )

        let model = try makeSampleModel(mode: .headOnly)
        let savedKey = CalibrationKey(cameraID: builtInCamera, displays: [mainDisplay, externalDisplay])
        try store.save(CalibrationRecord(key: savedKey, model: model, calibrationPointCount: 18))

        // カメラ変更 → 未キャリブレーション
        XCTAssertEqual(
            try store.load(cameraID: externalCamera, displays: [mainDisplay, externalDisplay]),
            .uncalibrated
        )

        // 外部ディスプレイ取り外し（1 画面構成へ変化） → 未キャリブレーション
        XCTAssertEqual(
            try store.load(cameraID: builtInCamera, displays: [mainDisplay]),
            .uncalibrated
        )

        // 外部ディスプレイの位置変更 → 未キャリブレーション
        var movedExternal = externalDisplay
        movedExternal.frame.x = -1920
        XCTAssertEqual(
            try store.load(cameraID: builtInCamera, displays: [mainDisplay, movedExternal]),
            .uncalibrated
        )

        // 論理解像度変更 → 未キャリブレーション
        var resizedExternal = externalDisplay
        resizedExternal.frame.width = 2560
        XCTAssertEqual(
            try store.load(cameraID: builtInCamera, displays: [mainDisplay, resizedExternal]),
            .uncalibrated
        )

        // ディスプレイ UUID 変更 → 未キャリブレーション
        var swappedExternal = externalDisplay
        swappedExternal.uuid = "33333333-0000-0000-0000-000000000003"
        XCTAssertEqual(
            try store.load(cameraID: builtInCamera, displays: [mainDisplay, swappedExternal]),
            .uncalibrated
        )

        // GazeEstimator への反映で未キャリブレーション時はモデル解除＋フィルタ初期化される
        var estimator = GazeEstimator(model: model)
        XCTAssertFalse(try estimator.applyCalibration(.uncalibrated))
        XCTAssertNil(estimator.model)
    }

    // MARK: - 複数構成の共存・上書き・個別削除・全削除

    func testMultipleConfigurationsOverwriteIndividualDeleteAndDeleteAll() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let modelA = try makeSampleModel(mode: .headOnly)
        let modelB = try makeSampleModel(mode: .headAndPupil)

        let keyA = CalibrationKey(cameraID: builtInCamera, displays: [mainDisplay])
        let keyB = CalibrationKey(cameraID: externalCamera, displays: [mainDisplay, externalDisplay])

        try store.save(CalibrationRecord(key: keyA, model: modelA, calibrationPointCount: 9))
        try store.save(CalibrationRecord(key: keyB, model: modelB, calibrationPointCount: 18))
        XCTAssertEqual(try store.allRecords().count, 2)

        // 同じキーで上書きすると件数は増えず内容が更新される
        try store.save(CalibrationRecord(key: keyA, model: modelB, calibrationPointCount: 9))
        XCTAssertEqual(try store.allRecords().count, 2)
        XCTAssertEqual(try store.load(for: keyA).record?.metadata.modelMode, .headAndPupil)

        // 個別削除: keyA だけ消え、keyB は残る
        XCTAssertTrue(try store.delete(for: keyA))
        XCTAssertFalse(try store.delete(for: keyA)) // 存在しないキーの再削除は false
        XCTAssertEqual(try store.load(for: keyA), .uncalibrated)
        XCTAssertTrue(try store.load(for: keyB).isCalibrated)
        XCTAssertEqual(try store.allRecords().count, 1)

        // 全削除: すべて消えファイルも削除される
        try store.deleteAll()
        XCTAssertEqual(try store.allRecords().count, 0)
        XCTAssertEqual(try store.load(for: keyB), .uncalibrated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    // MARK: - プライバシー制約

    func testPersistedJSONContainsOnlyParametersAndMetadataWithoutRawFeaturesOrImages() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let model = try makeSampleModel(mode: .headAndPupil)
        let key = CalibrationKey(cameraID: builtInCamera, displays: [mainDisplay])

        try store.save(CalibrationRecord(key: key, model: model, calibrationPointCount: 9))

        let jsonText = try String(contentsOf: store.fileURL, encoding: .utf8)
        let forbiddenKeys = [
            "boundingBox",
            "leftEye",
            "rightEye",
            "aspectRatio",
            "pupilRelativePosition",
            "headPose",
            "image",
            "pixelBuffer",
        ]
        for keyName in forbiddenKeys {
            XCTAssertFalse(
                jsonText.contains("\"\(keyName)\""),
                "Persisted calibration JSON must not contain raw feature or image field '\(keyName)'"
            )
        }

        // CalibrationStore.swift 自体もネットワーク API を含まないことを確認
        let testFileURL = URL(fileURLWithPath: #filePath)
        let storeSourceURL = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("src/KokokamoCore/CalibrationStore.swift")
        let source = try String(contentsOf: storeSourceURL, encoding: .utf8)
        XCTAssertFalse(source.contains("URLSession"))
        XCTAssertFalse(source.contains("NWConnection"))
    }

    func testCorruptedJSONThrowsDecodingFailedError() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        try Data("{ invalid json".utf8).write(to: store.fileURL)

        XCTAssertThrowsError(try store.load(cameraID: builtInCamera, displays: [mainDisplay])) { error in
            guard case CalibrationStoreError.decodingFailed = error else {
                XCTFail("Expected decodingFailed, got \(error)")
                return
            }
        }
    }

    func testMetadataSelectsValidationMetricsAndSearchErrorMarginPerModelMode() {
        let pupilMetrics = GazeEvaluationMetrics(
            sampleCount: 10,
            meanError: 100,
            medianError: 110,
            p90Error: 340,
            maxError: 380
        )
        let headOnlyMetrics = GazeEvaluationMetrics(
            sampleCount: 10,
            meanError: 210,
            medianError: 220,
            p90Error: 460,
            maxError: 500
        )

        // 主モデルが瞳補正あり + 両方の測定値あり
        let bothMetadata = CalibrationMetadata(
            modelMode: .headAndPupil,
            calibrationPointCount: 18,
            validationMetrics: pupilMetrics,
            headOnlyValidationMetrics: headOnlyMetrics
        )
        XCTAssertEqual(bothMetadata.validationMetrics(for: .headAndPupil), pupilMetrics)
        XCTAssertEqual(bothMetadata.validationMetrics(for: .headOnly), headOnlyMetrics)
        XCTAssertEqual(bothMetadata.recommendedSearchErrorMargin(for: .headAndPupil), 340)
        XCTAssertEqual(bothMetadata.recommendedSearchErrorMargin(for: .headOnly), 460)

        // 主モデルが瞳補正あり + 頭のみ測定値なし → 頭のみモードでは nil（瞳補正ありを流用しない）
        let pupilOnlyMetricsMetadata = CalibrationMetadata(
            modelMode: .headAndPupil,
            calibrationPointCount: 18,
            validationMetrics: pupilMetrics,
            headOnlyValidationMetrics: nil
        )
        XCTAssertEqual(pupilOnlyMetricsMetadata.validationMetrics(for: .headAndPupil), pupilMetrics)
        XCTAssertNil(pupilOnlyMetricsMetadata.validationMetrics(for: .headOnly))
        XCTAssertNil(pupilOnlyMetricsMetadata.recommendedSearchErrorMargin(for: .headOnly))

        // 主モデルが頭のみ + validationMetrics のみ記録 → 頭のみモードでは validationMetrics、瞳補正ありは nil
        let headPrimaryMetadata = CalibrationMetadata(
            modelMode: .headOnly,
            calibrationPointCount: 9,
            validationMetrics: headOnlyMetrics,
            headOnlyValidationMetrics: nil
        )
        XCTAssertEqual(headPrimaryMetadata.validationMetrics(for: .headOnly), headOnlyMetrics)
        XCTAssertEqual(headPrimaryMetadata.recommendedSearchErrorMargin(for: .headOnly), 460)
        XCTAssertNil(headPrimaryMetadata.validationMetrics(for: .headAndPupil))
        XCTAssertNil(headPrimaryMetadata.recommendedSearchErrorMargin(for: .headAndPupil))
    }
}
