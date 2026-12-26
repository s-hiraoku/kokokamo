import Foundation
import XCTest
@testable import KokokamoCore

@MainActor
final class CalibrationSessionCoordinatorTests: XCTestCase {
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

    private final class MockDisplayProvider: DisplayProviding {
        var result: Result<[DisplayInfo], Error>

        init(displays: [DisplayInfo]) {
            self.result = .success(displays)
        }

        func currentDisplays() throws -> [DisplayInfo] {
            try result.get()
        }
    }

    private final class MockOverlayPresenter: CalibrationOverlayPresenting {
        var onManualConfirm: (() -> Void)?
        var onCancel: (() -> Void)?

        private(set) var presentedDisplays: [DisplayInfo]?
        private(set) var renderedStates: [CalibrationSessionState] = []
        private(set) var dismissCount: Int = 0

        func present(displays: [DisplayInfo]) {
            presentedDisplays = displays
        }

        func render(state: CalibrationSessionState) {
            renderedStates.append(state)
        }

        func dismiss() {
            dismissCount += 1
        }
    }

    private var temporaryDirectory: URL!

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

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kokokamo-calibration-coordinator-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory, FileManager.default.fileExists(atPath: temporaryDirectory.path) {
            try FileManager.default.removeItem(at: temporaryDirectory)
        }
    }

    private func syntheticFaceSample(for point: QuartzPoint, timestamp: TimeInterval) -> FaceFeatureSample {
        // マルチディスプレイ全体（x: 0..3360, y: -90..990）に対して滑らかに変化する合成特徴量
        let nx = (point.x - 1680.0) / 1680.0
        let ny = (point.y - 450.0) / 540.0
        let yaw = 0.32 * nx
        let pitch = -0.22 * ny
        let roll = 0.01 * nx
        let center = NormalizedPoint(x: 0.5 + 0.03 * nx, y: 0.5 - 0.02 * ny)
        let size = NormalizedSize(width: 0.28, height: 0.34)
        let pupil = NormalizedPoint(x: 0.5 + 0.08 * nx, y: 0.5 - 0.08 * ny)
        let box = NormalizedRect(
            x: center.x - size.width / 2.0,
            y: center.y - size.height / 2.0,
            width: size.width,
            height: size.height
        )
        let eye = EyeFeature(pupilRelativePosition: pupil, aspectRatio: 0.30)
        return FaceFeatureSample(
            timestamp: timestamp,
            confidence: 0.96,
            headPose: HeadPose(yaw: yaw, pitch: pitch, roll: roll),
            boundingBox: box,
            leftEye: eye,
            rightEye: eye,
            quality: FaceFeatureQuality(
                leftEyeAspectRatio: 0.30,
                rightEyeAspectRatio: 0.30,
                averageEyeAspectRatio: 0.30,
                hasLeftPupil: true,
                hasRightPupil: true,
                isLikelyBlinking: false,
                hasCompleteHeadPose: true
            )
        )
    }

    func testMultiDisplayNinePointCalibrationTrainsBothModelsAndPersistsRecord() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let overlay = MockOverlayPresenter()
        let displays = [externalDisplay, mainDisplay]
        let displayProvider = MockDisplayProvider(displays: displays)

        var now: TimeInterval = 100.0
        let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)
        let config = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.5,
            pointTimeout: 4.0,
            requiredStableSamples: 4
        )
        let coordinator = CalibrationSessionCoordinator(
            displayProvider: displayProvider,
            store: store,
            overlayPresenter: overlay,
            collectionConfiguration: config,
            tickInterval: 0, // テストではタイマーを使わず決定的に駆動する
            clock: { now },
            dateProvider: { fixedDate }
        )

        var outcome: CalibrationSessionOutcome?
        coordinator.onCompletion = { outcome = $0 }

        var rng = SeededRNG(seed: 123)
        coordinator.start(cameraID: cameraID, using: &rng)

        XCTAssertTrue(coordinator.isRunning)
        XCTAssertEqual(overlay.presentedDisplays, [mainDisplay, externalDisplay])

        // 2 画面 × 9 点 = 18 点をすべて自動安定収集で完了させる
        var visitedDisplayUUIDs: Set<String> = []
        var completedPoints = 0
        while coordinator.isRunning {
            guard case .active(let target, _) = coordinator.sessionState else {
                XCTFail("Expected active state while running")
                break
            }
            visitedDisplayUUIDs.insert(target.displayUUID)

            // サッカード待ち（0.5s）を越えて安定フレームを 4 枚供給する
            now += 0.55
            for _ in 0..<4 {
                let sample = syntheticFaceSample(for: target.point, timestamp: now)
                coordinator.ingest(trackingState: .tracking(sample))
                now += 0.07
            }
            completedPoints += 1
            if completedPoints > 20 {
                XCTFail("Calibration did not terminate after 18 points")
                break
            }
        }

        XCTAssertEqual(completedPoints, 18)
        XCTAssertEqual(visitedDisplayUUIDs, Set([mainDisplay.uuid, externalDisplay.uuid]))
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertEqual(overlay.dismissCount, 1)

        guard case .completed(let result) = outcome else {
            XCTFail("Expected .completed outcome, got \(String(describing: outcome))")
            return
        }

        XCTAssertEqual(result.collection.totalTargetCount, 18)
        XCTAssertEqual(result.collection.collectedCount, 18)
        XCTAssertEqual(result.models.headOnly.mode, .headOnly)
        XCTAssertEqual(result.models.headAndPupil.mode, .headAndPupil)
        XCTAssertEqual(result.savedRecord.metadata.createdAt, fixedDate)
        XCTAssertEqual(result.savedRecord.metadata.calibrationPointCount, 18)

        // 永続ストアから復元でき、主モデル（瞳補正あり）と比較用モデル（頭のみ）の両方が保存されている
        let lookup = try store.load(cameraID: cameraID, displays: [mainDisplay, externalDisplay])
        guard case .calibrated(let loaded) = lookup else {
            XCTFail("Expected saved calibration in store")
            return
        }
        XCTAssertEqual(try loaded.makeModel(), result.models.headAndPupil)
        XCTAssertEqual(try loaded.makeHeadOnlyModel(), result.models.headOnly)

        // 学習済みモデルが両ディスプレイのターゲットを高精度に推論できる
        let headOnlyMetrics = result.models.headOnly.evaluate(
            samples: result.collection.collectedSamples,
            displays: [mainDisplay, externalDisplay]
        )
        let headAndPupilMetrics = result.models.headAndPupil.evaluate(
            samples: result.collection.collectedSamples,
            displays: [mainDisplay, externalDisplay]
        )
        XCTAssertNotNil(headOnlyMetrics)
        XCTAssertNotNil(headAndPupilMetrics)
        XCTAssertEqual(headOnlyMetrics?.displayHitRate ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(headAndPupilMetrics?.displayHitRate ?? 0, 1.0, accuracy: 1e-9)
    }

    func testOverlaySpaceAndEscCallbacksDriveManualConfirmAndCancel() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let overlay = MockOverlayPresenter()
        var now: TimeInterval = 0.0
        let coordinator = CalibrationSessionCoordinator(
            displayProvider: MockDisplayProvider(displays: [mainDisplay]),
            store: store,
            overlayPresenter: overlay,
            tickInterval: 0,
            clock: { now }
        )

        var outcome: CalibrationSessionOutcome?
        coordinator.onCompletion = { outcome = $0 }

        var rng = SeededRNG(seed: 9)
        coordinator.start(cameraID: cameraID, using: &rng)

        guard case .active(let firstTarget, _) = coordinator.sessionState else {
            XCTFail("Expected active state")
            return
        }
        XCTAssertEqual(firstTarget.pointIndexInDisplay, 0)

        // Space 相当のコールバックで即座に 2 点目へ進む
        now = 0.2
        overlay.onManualConfirm?()
        guard case .active(let secondTarget, _) = coordinator.sessionState else {
            XCTFail("Expected active state on second target")
            return
        }
        XCTAssertEqual(secondTarget.pointIndexInDisplay, 1)

        // Esc 相当のコールバックで全体キャンセルされ、オーバーレイが閉じてモデルも保存されない
        overlay.onCancel?()
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(overlay.dismissCount, 1)
        XCTAssertEqual(try store.allRecords().count, 0)
    }

    func testInsufficientSamplesReportsFailureWithoutSaving() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let overlay = MockOverlayPresenter()
        var now: TimeInterval = 0.0
        let config = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.5,
            pointTimeout: 3.0,
            requiredStableSamples: 5
        )
        let coordinator = CalibrationSessionCoordinator(
            displayProvider: MockDisplayProvider(displays: [mainDisplay]),
            store: store,
            overlayPresenter: overlay,
            collectionConfiguration: config,
            tickInterval: 0,
            clock: { now }
        )

        var outcome: CalibrationSessionOutcome?
        coordinator.onCompletion = { outcome = $0 }

        var rng = SeededRNG(seed: 1)
        coordinator.start(cameraID: cameraID, using: &rng)

        // 顔未検出のまま全 9 点をタイムアウトさせる
        for _ in 0..<9 {
            now += 3.0
            coordinator.tick()
        }

        XCTAssertFalse(coordinator.isRunning)
        XCTAssertEqual(
            outcome,
            .failed(.insufficientSamples(required: GazeEstimationModel.minimumTrainingSamples, actual: 0))
        )
        XCTAssertEqual(overlay.dismissCount, 1)
        XCTAssertEqual(try store.allRecords().count, 0)
    }

    func testCameraSwitchOrLossCancelsSessionWithoutSaving() throws {
        let camera = CameraDeviceInfo(id: cameraID, localizedName: "Built-in", isBuiltIn: true)
        let other = CameraDeviceInfo(
            id: CameraIdentifier(uniqueID: "usb"),
            localizedName: "USB",
            isBuiltIn: false
        )

        for lostState in [CapturePipelineState.running(other), .noCamera] {
            let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
            let coordinator = CalibrationSessionCoordinator(
                displayProvider: MockDisplayProvider(displays: [mainDisplay]),
                store: store,
                overlayPresenter: MockOverlayPresenter(),
                tickInterval: 0,
                clock: { 0 }
            )
            var outcome: CalibrationSessionOutcome?
            coordinator.onCompletion = { outcome = $0 }
            coordinator.start(cameraID: cameraID)

            coordinator.handle(pipelineState: .running(camera))
            XCTAssertTrue(coordinator.isRunning)

            coordinator.handle(pipelineState: lostState)
            XCTAssertFalse(coordinator.isRunning)
            XCTAssertEqual(outcome, .cancelled)
            XCTAssertEqual(try store.allRecords().count, 0)
        }
    }

    func testFinalizeRejectsDisplayWithoutEnoughSamplesBeforeSaving() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        var rng = SeededRNG(seed: 5)
        let targets = CalibrationPointGenerator.generate(for: [mainDisplay, externalDisplay], using: &rng)
        let outcomes = targets.map { target -> CalibrationPointOutcome in
            guard target.displayUUID == mainDisplay.uuid else {
                return CalibrationPointOutcome(
                    target: target,
                    sample: nil,
                    resolution: .skipped(.timeoutWithoutValidSamples)
                )
            }
            return CalibrationPointOutcome(
                target: target,
                sample: GazeCalibrationSample(
                    sample: syntheticFaceSample(for: target.point, timestamp: 0),
                    target: target.point
                ),
                resolution: .autoStable(frameCount: 1)
            )
        }

        XCTAssertThrowsError(
            try CalibrationFinalizer.finalize(
                collection: CalibrationCollectionResult(outcomes: outcomes),
                key: CalibrationKey(cameraID: cameraID, displays: [mainDisplay, externalDisplay]),
                store: store
            )
        ) { error in
            XCTAssertEqual(
                error as? CalibrationSessionError,
                .insufficientSamples(required: GazeEstimationModel.minimumTrainingSamples, actual: 0)
            )
        }
        XCTAssertEqual(try store.allRecords().count, 0)
    }

    func testOverlayLayoutCoordinateMappingAndHUDPlacement() {
        let leftDisplay = DisplayInfo(
            uuid: "LEFT",
            frame: QuartzRect(x: -1920, y: -180, width: 1920, height: 1080),
            backingScaleFactor: 2,
            isMain: false
        )
        let local = CalibrationOverlayLayout.localPoint(
            for: QuartzPoint(x: -960, y: 360),
            in: leftDisplay
        )
        XCTAssertEqual(local.x, 960, accuracy: 1e-9)
        XCTAssertEqual(local.y, 540, accuracy: 1e-9)

        let topTarget = CalibrationTargetPoint(
            displayUUID: mainDisplay.uuid,
            displayIndex: 0,
            displayCount: 2,
            pointIndexInDisplay: 0,
            pointsPerDisplay: 9,
            overallIndex: 0,
            totalPoints: 18,
            gridPosition: CalibrationGridPosition(row: 0, column: 1),
            point: QuartzPoint(x: 720, y: 81)
        )
        let bottomTarget = CalibrationTargetPoint(
            displayUUID: mainDisplay.uuid,
            displayIndex: 1,
            displayCount: 2,
            pointIndexInDisplay: 4,
            pointsPerDisplay: 9,
            overallIndex: 13,
            totalPoints: 18,
            gridPosition: CalibrationGridPosition(row: 2, column: 1),
            point: QuartzPoint(x: 720, y: 819)
        )

        XCTAssertFalse(CalibrationOverlayLayout.shouldPlaceHUDAtTop(for: topTarget))
        XCTAssertTrue(CalibrationOverlayLayout.shouldPlaceHUDAtTop(for: bottomTarget))
        XCTAssertEqual(CalibrationOverlayLayout.progressTitle(for: bottomTarget), "画面 2 / 2 ・ 点 5 / 9")
        XCTAssertEqual(CalibrationOverlayLayout.phaseProgress(for: .waitingSaccade(progress: 0.6)), 0.6, accuracy: 1e-9)
        XCTAssertEqual(
            CalibrationOverlayLayout.phaseProgress(
                for: .collecting(collectedFrames: 4, requiredFrames: 8, isFaceDetected: true, isBlinking: false)
            ),
            0.5,
            accuracy: 1e-9
        )
    }
}
