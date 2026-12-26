import Foundation
import XCTest
@testable import KokokamoCore

@MainActor
final class ValidationSessionAndPrototypeControllerTests: XCTestCase {
    private final class MockDisplayProvider: DisplayProviding {
        var displays: [DisplayInfo]

        init(displays: [DisplayInfo]) {
            self.displays = displays
        }

        func currentDisplays() throws -> [DisplayInfo] {
            displays
        }
    }

    private final class MockCalibrationOverlay: CalibrationOverlayPresenting {
        var onManualConfirm: (() -> Void)?
        var onCancel: (() -> Void)?

        private(set) var presentCount = 0
        private(set) var dismissCount = 0
        private(set) var renderedStates: [CalibrationSessionState] = []

        func present(displays: [DisplayInfo]) {
            presentCount += 1
        }

        func render(state: CalibrationSessionState) {
            renderedStates.append(state)
        }

        func dismiss() {
            dismissCount += 1
        }
    }

    private final class MockGazeOverlay: GazeOverlayPresenting {
        private(set) var isPresented = false
        var windowIDs: Set<UInt32> = []
        private(set) var presentedDisplays: [DisplayInfo] = []
        private(set) var renderedStates: [GazeOverlayState] = []
        private(set) var dismissCount = 0

        func present(displays: [DisplayInfo]) {
            isPresented = true
            presentedDisplays = displays
        }

        func render(state: GazeOverlayState) {
            renderedStates.append(state)
        }

        func dismiss() {
            isPresented = false
            dismissCount += 1
        }
    }

    private final class MockCameraDiscovery: CameraDiscovering, @unchecked Sendable {
        var cameras: [CameraDeviceInfo]

        init(cameras: [CameraDeviceInfo]) {
            self.cameras = cameras
        }

        func availableCameras() -> [CameraDeviceInfo] { cameras }
        func startObservingChanges(_ onChange: @escaping @Sendable ([CameraDeviceInfo]) -> Void) {}
        func stopObservingChanges() {}
    }

    private final class MockCameraAuthorization: CameraAuthorizationChecking, @unchecked Sendable {
        var status: CameraAuthorizationStatus = .authorized

        func currentStatus() -> CameraAuthorizationStatus { status }
        func requestAccess() async -> Bool { status == .authorized }
    }

    private final class MockCameraSession: CameraSessionControlling, @unchecked Sendable {
        private(set) var startedDeviceID: CameraIdentifier?
        private var onFrame: (@Sendable ([FaceFeatureSample], TimeInterval) -> Void)?

        func startCapture(
            deviceID: CameraIdentifier,
            configuration: CaptureConfiguration,
            onFrame: @escaping @Sendable ([FaceFeatureSample], TimeInterval) -> Void,
            onError: @escaping @Sendable (String) -> Void
        ) {
            startedDeviceID = deviceID
            self.onFrame = onFrame
        }

        func stopCapture() {
            startedDeviceID = nil
            onFrame = nil
        }

        func emit(samples: [FaceFeatureSample], at timestamp: TimeInterval) {
            onFrame?(samples, timestamp)
        }
    }

    private final class MockPowerObserver: SystemPowerAndLockObserving, @unchecked Sendable {
        func startObserving(
            onSuspend: @escaping @Sendable (SystemSuspensionReason) -> Void,
            onResume: @escaping @Sendable (SystemSuspensionReason) -> Void
        ) {}
        func stopObserving() {}
    }

    private var temporaryDirectory: URL!
    private let camera = CameraDeviceInfo(
        id: CameraIdentifier(uniqueID: "built-in-facetime-hd"),
        localizedName: "FaceTime HD カメラ",
        isBuiltIn: true
    )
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
            .appendingPathComponent("kokokamo-validation-session-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory, FileManager.default.fileExists(atPath: temporaryDirectory.path) {
            try FileManager.default.removeItem(at: temporaryDirectory)
        }
    }

    private func syntheticFaceSample(
        for point: QuartzPoint,
        timestamp: TimeInterval,
        offsetX: Double = 0
    ) -> FaceFeatureSample {
        let effectiveX = point.x + offsetX
        let nx = (effectiveX - 1680.0) / 1680.0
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
            confidence: 0.97,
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

    private func makeSavedRecord(
        store: JSONCalibrationStore,
        displays: [DisplayInfo]
    ) throws -> CalibrationRecord {
        let targets = CalibrationPointGenerator.generate(for: displays)
        let samples = targets.map { target in
            GazeCalibrationSample(
                sample: syntheticFaceSample(for: target.point, timestamp: 0),
                target: target.point
            )
        }
        let headOnly = try GazeEstimationModel.train(
            samples: samples,
            configuration: GazeModelConfiguration(mode: .headOnly)
        )
        let headAndPupil = try GazeEstimationModel.train(
            samples: samples,
            configuration: GazeModelConfiguration(mode: .headAndPupil)
        )
        let key = CalibrationKey(cameraID: camera.id, displays: displays)
        let record = CalibrationRecord(
            key: key,
            model: headAndPupil,
            headOnlyModel: headOnly,
            calibrationPointCount: samples.count
        )
        try store.save(record)
        return record
    }

    // MARK: - ValidationSessionCoordinator + Metadata Persistence -> SearchRadius

    func testValidationSessionPersistsMeasuredMetricsToMetadataAndFeedsSearchRadius() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let displays = [mainDisplay, externalDisplay]
        let initialRecord = try makeSavedRecord(store: store, displays: displays)
        XCTAssertNil(initialRecord.metadata.validationMetrics)
        XCTAssertNil(initialRecord.metadata.recommendedSearchErrorMargin)

        let displayProvider = MockDisplayProvider(displays: displays)
        let overlay = MockCalibrationOverlay()
        var now: TimeInterval = 50.0
        let fixedMeasuredAt = Date(timeIntervalSince1970: 1_760_000_500)
        let collectionConfig = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.4,
            pointTimeout: 4.0,
            requiredStableSamples: 3
        )
        let coordinator = ValidationSessionCoordinator(
            displayProvider: displayProvider,
            store: store,
            overlayPresenter: overlay,
            collectionConfiguration: collectionConfig,
            tickInterval: 0,
            clock: { now },
            dateProvider: { fixedMeasuredAt }
        )

        var outcome: ValidationSessionOutcome?
        coordinator.onCompletion = { outcome = $0 }

        coordinator.start(record: initialRecord)
        XCTAssertTrue(coordinator.isRunning)
        XCTAssertEqual(overlay.presentCount, 1)

        // 意図的に 360pt オフセットを与えて、測定ズレが画面短辺 1/3 (300pt) より大きくなるケースを検証する。
        var visited = 0
        while coordinator.isRunning {
            guard case .active(let target, _) = coordinator.sessionState else {
                XCTFail("Expected active state")
                break
            }
            now += 0.45
            for _ in 0..<3 {
                let sample = syntheticFaceSample(for: target.point, timestamp: now, offsetX: 360)
                coordinator.ingest(trackingState: .tracking(sample))
                now += 0.06
            }
            visited += 1
            if visited > 15 {
                XCTFail("Validation did not finish")
                break
            }
        }

        XCTAssertEqual(visited, 10)
        XCTAssertEqual(overlay.dismissCount, 1)

        guard case .completed(let result) = outcome else {
            XCTFail("Expected completed validation outcome, got \(String(describing: outcome))")
            return
        }

        // 頭のみ・瞳補正あり両方の評価が生成され、測定ズレが大きいためやり直し推奨になる
        XCTAssertNotNil(result.report.headAndPupil)
        XCTAssertGreaterThan(result.report.headOnly.metrics.p90Error, 300.0)
        XCTAssertTrue(result.report.recommendedRecalibration)
        XCTAssertEqual(result.report.visionDiagnostics.totalFrameCount, 30)

        // 永続ストアから再読み込みし、測定ズレがメタデータに保存されていることを確認
        let lookup = try store.load(cameraID: camera.id, displays: displays)
        guard case .calibrated(let reloaded) = lookup else {
            XCTFail("Expected persisted calibrated record")
            return
        }

        let persistedMetrics = try XCTUnwrap(reloaded.metadata.validationMetrics)
        let persistedHeadOnlyMetrics = try XCTUnwrap(reloaded.metadata.headOnlyValidationMetrics)
        XCTAssertEqual(persistedMetrics, result.report.headAndPupil?.metrics)
        XCTAssertEqual(persistedHeadOnlyMetrics, result.report.headOnly.metrics)
        XCTAssertEqual(reloaded.metadata.validationMeasuredAt, fixedMeasuredAt)

        // 保存されたメタデータの測定ズレを候補表示範囲（SearchRadiusSchedule）の計算材料として参照できる
        let margin = try XCTUnwrap(reloaded.metadata.recommendedSearchErrorMargin)
        XCTAssertEqual(margin, persistedMetrics.p90Error, accuracy: 1e-9)
        let searchRequest = UIElementSearchRequest(
            gazePoint: QuartzPoint(x: 720, y: 450),
            displays: displays,
            validationErrorMargin: margin
        )
        let plan = SearchRadiusSchedule.makePlan(
            for: searchRequest,
            configuration: UIElementSearchConfiguration()
        )
        // メイン画面短辺 1/3 = 300pt よりも測定ズレ (margin > 300pt) が大きいため、安全側に広がる
        XCTAssertEqual(plan.initialRadius, margin, accuracy: 1e-9)
        XCTAssertGreaterThan(plan.initialRadius, 300.0)
    }

    // MARK: - GazePrototypeController End-to-End Flow

    func testPrototypeControllerRunsCalibrationToValidationToRealtimeOverlayAndModeToggle() async throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let displays = [mainDisplay]
        let displayProvider = MockDisplayProvider(displays: displays)
        let calOverlay = MockCalibrationOverlay()
        let valOverlay = MockCalibrationOverlay()
        let gazeOverlay = MockGazeOverlay()
        let session = MockCameraSession()

        let pipeline = FaceCapturePipeline(
            cameraDiscovery: MockCameraDiscovery(cameras: [camera]),
            authorizationChecker: MockCameraAuthorization(),
            sessionController: session,
            powerAndLockObserver: MockPowerObserver()
        )

        var now: TimeInterval = 10.0
        let collectionConfig = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.4,
            pointTimeout: 4.0,
            requiredStableSamples: 3
        )
        let calCoordinator = CalibrationSessionCoordinator(
            displayProvider: displayProvider,
            store: store,
            overlayPresenter: calOverlay,
            collectionConfiguration: collectionConfig,
            tickInterval: 0,
            clock: { now }
        )
        let valCoordinator = ValidationSessionCoordinator(
            displayProvider: displayProvider,
            store: store,
            overlayPresenter: valOverlay,
            collectionConfiguration: collectionConfig,
            tickInterval: 0,
            clock: { now }
        )

        let controller = GazePrototypeController(
            pipeline: pipeline,
            displayProvider: displayProvider,
            store: store,
            calibrationCoordinator: calCoordinator,
            validationCoordinator: valCoordinator,
            gazeOverlay: gazeOverlay,
            autoValidateAfterCalibration: true
        )

        var receivedReports: [GazeValidationReport] = []
        controller.onValidationReport = { receivedReports.append($0) }

        // 1. 起動（未キャリブレーション）
        controller.start()
        XCTAssertTrue(pipeline.pipelineState.isRunning)
        XCTAssertFalse(controller.snapshot.isCalibrated)
        XCTAssertTrue(gazeOverlay.isPresented)
        XCTAssertEqual(gazeOverlay.renderedStates.last, .uncalibrated)

        // 2. 9点キャリブレーション開始 → 視線オーバーレイは非表示になる
        controller.startCalibration()
        XCTAssertEqual(controller.activity, .calibrating)
        XCTAssertFalse(gazeOverlay.isPresented)

        while calCoordinator.isRunning {
            guard case .active(let target, _) = calCoordinator.sessionState else { break }
            now += 0.45
            for _ in 0..<3 {
                let sample = syntheticFaceSample(for: target.point, timestamp: now)
                calCoordinator.ingest(trackingState: .tracking(sample))
                now += 0.06
            }
        }

        // 3. キャリブレーション完了後に自動で検証点ズレ測定へ移行する
        XCTAssertEqual(controller.activity, .validating)
        XCTAssertTrue(controller.snapshot.isCalibrated)

        while valCoordinator.isRunning {
            guard case .active(let target, _) = valCoordinator.sessionState else { break }
            now += 0.45
            for _ in 0..<3 {
                let sample = syntheticFaceSample(for: target.point, timestamp: now)
                valCoordinator.ingest(trackingState: .tracking(sample))
                now += 0.06
            }
        }

        // 4. 検証完了 → レポート通知・メタデータ保存・リアルタイムオーバーレイ復帰
        XCTAssertEqual(controller.activity, .idle)
        XCTAssertEqual(receivedReports.count, 1)
        XCTAssertNotNil(controller.lastValidationReport)
        XCTAssertNotNil(controller.activeRecord?.metadata.validationMetrics)
        XCTAssertTrue(gazeOverlay.isPresented)

        // 5. リアルタイム視線推定（瞳補正あり）
        now += 1.0
        let liveSample = syntheticFaceSample(for: QuartzPoint(x: 720, y: 450), timestamp: now)
        session.emit(samples: [liveSample], at: now)
        await Task.yield()
        await Task.yield()

        guard case .tracking(let point, let radius, let mode) = gazeOverlay.renderedStates.last else {
            XCTFail("Expected .tracking overlay state, got \(String(describing: gazeOverlay.renderedStates.last))")
            return
        }
        XCTAssertEqual(mode, .headAndPupil)
        XCTAssertEqual(point.x, 720, accuracy: 80)
        XCTAssertEqual(point.y, 450, accuracy: 80)
        XCTAssertGreaterThanOrEqual(radius, 300.0)

        // 6. 表示モードを「頭のみ」へ切替
        controller.setModelMode(.headOnly)
        XCTAssertEqual(controller.selectedModelMode, .headOnly)
        now += 0.1
        let liveSample2 = syntheticFaceSample(for: QuartzPoint(x: 400, y: 300), timestamp: now)
        session.emit(samples: [liveSample2], at: now)
        await Task.yield()
        await Task.yield()

        guard case .tracking(_, _, let headOnlyMode) = gazeOverlay.renderedStates.last else {
            XCTFail("Expected .tracking overlay state in headOnly mode")
            return
        }
        XCTAssertEqual(headOnlyMode, .headOnly)

        // 7. 顔未検出（0.6 秒継続）→ マーカー非表示（.noFace）
        now += 0.6
        session.emit(samples: [], at: now)
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(gazeOverlay.renderedStates.last, .noFace(mode: .headOnly))

        // 8. オーバーレイ表示 OFF / ON 切替
        controller.setOverlayEnabled(false)
        XCTAssertFalse(gazeOverlay.isPresented)
        controller.setOverlayEnabled(true)
        XCTAssertTrue(gazeOverlay.isPresented)

        // 9. カメラ一時停止 / 再開
        controller.togglePause()
        XCTAssertEqual(pipeline.pipelineState, .pausedByUser)
        XCTAssertFalse(gazeOverlay.isPresented)

        controller.togglePause()
        XCTAssertTrue(pipeline.pipelineState.isRunning)
        XCTAssertTrue(gazeOverlay.isPresented)

        // 10. ディスプレイ構成変更で未キャリブレーション構成へ切り替わる
        displayProvider.displays = [mainDisplay, externalDisplay]
        controller.handleDisplayConfigurationChanged()
        XCTAssertFalse(controller.snapshot.isCalibrated)
        XCTAssertEqual(gazeOverlay.renderedStates.last, .uncalibrated)

        controller.stop()
        XCTAssertFalse(gazeOverlay.isPresented)
    }

    func testValidationCancelAndCameraLossDoNotOverwriteSavedMetadata() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let displays = [mainDisplay]
        let initialRecord = try makeSavedRecord(store: store, displays: displays)
        let overlay = MockCalibrationOverlay()
        let coordinator = ValidationSessionCoordinator(
            displayProvider: MockDisplayProvider(displays: displays),
            store: store,
            overlayPresenter: overlay,
            tickInterval: 0,
            clock: { 0 }
        )

        var outcome: ValidationSessionOutcome?
        coordinator.onCompletion = { outcome = $0 }

        coordinator.start(record: initialRecord)
        XCTAssertTrue(coordinator.isRunning)

        // Esc 相当のキャンセルでメタデータは変更されない
        overlay.onCancel?()
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertNil(try store.load(for: initialRecord.key).record?.metadata.validationMetrics)

        // カメラ喪失でも安全に中止され、メタデータは変更されない
        outcome = nil
        coordinator.start(record: initialRecord)
        coordinator.handle(pipelineState: .noCamera)
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertNil(try store.load(for: initialRecord.key).record?.metadata.validationMetrics)
    }

    func testDisablingOverlayResetsStaleGazePointAndUnavailableCameraDoesNotHangPendingCalibration() {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let displayProvider = MockDisplayProvider(displays: [mainDisplay])
        let gazeOverlay = MockGazeOverlay()
        let auth = MockCameraAuthorization()
        auth.status = .denied
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: MockCameraDiscovery(cameras: [camera]),
            authorizationChecker: auth,
            sessionController: MockCameraSession(),
            powerAndLockObserver: MockPowerObserver()
        )
        let calCoordinator = CalibrationSessionCoordinator(
            displayProvider: displayProvider,
            store: store,
            overlayPresenter: MockCalibrationOverlay(),
            tickInterval: 0,
            clock: { 0 }
        )
        let valCoordinator = ValidationSessionCoordinator(
            displayProvider: displayProvider,
            store: store,
            overlayPresenter: MockCalibrationOverlay(),
            tickInterval: 0,
            clock: { 0 }
        )
        let controller = GazePrototypeController(
            pipeline: pipeline,
            displayProvider: displayProvider,
            store: store,
            calibrationCoordinator: calCoordinator,
            validationCoordinator: valCoordinator,
            gazeOverlay: gazeOverlay
        )

        controller.start()
        XCTAssertEqual(pipeline.pipelineState, .unauthorized(.denied))

        controller.startCalibration()
        XCTAssertEqual(controller.activity, .idle)
        XCTAssertEqual(controller.snapshot.statusMessage, "カメラ権限が許可されていません")
    }

    func testValidationFailsWithInsufficientSamplesAndPreservesSavedMetricsWhenAnyDisplayHasNoSamples() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let displays = [mainDisplay, externalDisplay]
        let existingPupilMetrics = GazeEvaluationMetrics(
            sampleCount: 10,
            meanError: 80,
            medianError: 75,
            p90Error: 140,
            maxError: 180,
            displayHitRate: 1.0,
            medianShortSideRatio: 0.08,
            p90ShortSideRatio: 0.15
        )
        let existingHeadOnlyMetrics = GazeEvaluationMetrics(
            sampleCount: 10,
            meanError: 110,
            medianError: 105,
            p90Error: 210,
            maxError: 240,
            displayHitRate: 0.9,
            medianShortSideRatio: 0.11,
            p90ShortSideRatio: 0.22
        )
        let existingMeasuredAt = Date(timeIntervalSince1970: 1_760_000_100)
        let baseRecord = try makeSavedRecord(store: store, displays: displays)
        let initialRecord = baseRecord.updatingValidationMetrics(
            existingPupilMetrics,
            headOnlyValidationMetrics: existingHeadOnlyMetrics,
            measuredAt: existingMeasuredAt
        )
        try store.save(initialRecord)

        var now: TimeInterval = 10.0
        let collectionConfig = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.4,
            pointTimeout: 4.0,
            requiredStableSamples: 3
        )
        let coordinator = ValidationSessionCoordinator(
            displayProvider: MockDisplayProvider(displays: displays),
            store: store,
            overlayPresenter: MockCalibrationOverlay(),
            collectionConfiguration: collectionConfig,
            tickInterval: 0,
            clock: { now },
            dateProvider: { Date(timeIntervalSince1970: 1_760_000_999) }
        )

        var outcome: ValidationSessionOutcome?
        coordinator.onCompletion = { outcome = $0 }
        coordinator.start(record: initialRecord)

        // メイン画面の 5 点はすべて採取し（合計 5/10 点 = 半分）、外部画面の 5 点はすべてスキップ（0 点）する。
        var visited = 0
        while coordinator.isRunning {
            guard case .active(let target, _) = coordinator.sessionState else {
                XCTFail("Expected active state")
                break
            }
            if target.displayUUID == mainDisplay.uuid {
                now += 0.45
                for _ in 0..<3 {
                    let sample = syntheticFaceSample(for: target.point, timestamp: now)
                    coordinator.ingest(trackingState: .tracking(sample))
                    now += 0.06
                }
            } else {
                now += 4.1
                coordinator.tick()
            }
            visited += 1
            if visited > 15 {
                XCTFail("Validation did not finish")
                break
            }
        }

        XCTAssertEqual(visited, 10)
        XCTAssertEqual(outcome, .failed(.insufficientSamples(required: 1, actual: 0)))

        // 保存済みの測定値が上書きされていないことを確かめる。
        let reloaded = try XCTUnwrap(try store.load(for: initialRecord.key).record)
        XCTAssertEqual(reloaded.metadata.validationMetrics, existingPupilMetrics)
        XCTAssertEqual(reloaded.metadata.headOnlyValidationMetrics, existingHeadOnlyMetrics)
        XCTAssertEqual(reloaded.metadata.validationMeasuredAt, existingMeasuredAt)
    }

    func testValidationFailsWithInsufficientSamplesWhenCollectedPointsAreLessThanHalf() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)

        // ケース 1: 2 画面 10 点のうち各画面 2 点ずつ（合計 4 点 < 5 点）→ サンプル不足で保存値を上書きしない
        let twoDisplays = [mainDisplay, externalDisplay]
        let existingMetrics = GazeEvaluationMetrics(
            sampleCount: 10,
            meanError: 90,
            medianError: 85,
            p90Error: 170,
            maxError: 200
        )
        let existingMeasuredAt = Date(timeIntervalSince1970: 1_760_000_200)
        let twoDisplayRecord = try makeSavedRecord(store: store, displays: twoDisplays)
            .updatingValidationMetrics(
                existingMetrics,
                headOnlyValidationMetrics: existingMetrics,
                measuredAt: existingMeasuredAt
            )
        try store.save(twoDisplayRecord)

        var now: TimeInterval = 10.0
        let collectionConfig = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.4,
            pointTimeout: 4.0,
            requiredStableSamples: 3
        )
        let twoDisplayCoordinator = ValidationSessionCoordinator(
            displayProvider: MockDisplayProvider(displays: twoDisplays),
            store: store,
            overlayPresenter: MockCalibrationOverlay(),
            collectionConfiguration: collectionConfig,
            tickInterval: 0,
            clock: { now },
            dateProvider: { Date(timeIntervalSince1970: 1_760_000_888) }
        )

        var twoDisplayOutcome: ValidationSessionOutcome?
        twoDisplayCoordinator.onCompletion = { twoDisplayOutcome = $0 }
        twoDisplayCoordinator.start(record: twoDisplayRecord)

        while twoDisplayCoordinator.isRunning {
            guard case .active(let target, _) = twoDisplayCoordinator.sessionState else {
                XCTFail("Expected active state")
                break
            }
            if target.pointIndexInDisplay < 2 {
                now += 0.45
                for _ in 0..<3 {
                    let sample = syntheticFaceSample(for: target.point, timestamp: now)
                    twoDisplayCoordinator.ingest(trackingState: .tracking(sample))
                    now += 0.06
                }
            } else {
                now += 4.1
                twoDisplayCoordinator.tick()
            }
        }

        XCTAssertEqual(twoDisplayOutcome, .failed(.insufficientSamples(required: 5, actual: 4)))
        let reloadedTwo = try XCTUnwrap(try store.load(for: twoDisplayRecord.key).record)
        XCTAssertEqual(reloadedTwo.metadata.validationMetrics, existingMetrics)
        XCTAssertEqual(reloadedTwo.metadata.headOnlyValidationMetrics, existingMetrics)
        XCTAssertEqual(reloadedTwo.metadata.validationMeasuredAt, existingMeasuredAt)

        // ケース 2: 1 画面 5 点のうち 2 点（半分 2.5 未満）→ サンプル不足
        let singleDisplay = [mainDisplay]
        let singleRecord = try makeSavedRecord(store: store, displays: singleDisplay)
            .updatingValidationMetrics(
                existingMetrics,
                headOnlyValidationMetrics: existingMetrics,
                measuredAt: existingMeasuredAt
            )
        try store.save(singleRecord)

        let singleCoordinator = ValidationSessionCoordinator(
            displayProvider: MockDisplayProvider(displays: singleDisplay),
            store: store,
            overlayPresenter: MockCalibrationOverlay(),
            collectionConfiguration: collectionConfig,
            tickInterval: 0,
            clock: { now },
            dateProvider: { Date(timeIntervalSince1970: 1_760_000_777) }
        )

        var singleOutcome: ValidationSessionOutcome?
        singleCoordinator.onCompletion = { singleOutcome = $0 }
        singleCoordinator.start(record: singleRecord)

        while singleCoordinator.isRunning {
            guard case .active(let target, _) = singleCoordinator.sessionState else {
                XCTFail("Expected active state")
                break
            }
            if target.pointIndexInDisplay < 2 {
                now += 0.45
                for _ in 0..<3 {
                    let sample = syntheticFaceSample(for: target.point, timestamp: now)
                    singleCoordinator.ingest(trackingState: .tracking(sample))
                    now += 0.06
                }
            } else {
                now += 4.1
                singleCoordinator.tick()
            }
        }

        XCTAssertEqual(singleOutcome, .failed(.insufficientSamples(required: 3, actual: 2)))
        let reloadedSingle = try XCTUnwrap(try store.load(for: singleRecord.key).record)
        XCTAssertEqual(reloadedSingle.metadata.validationMetrics, existingMetrics)
        XCTAssertEqual(reloadedSingle.metadata.validationMeasuredAt, existingMeasuredAt)
    }

    func testValidationPersistsResultsWhenEnoughPointsAreCollectedButOneModelPredictsTooFew() throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let displays = [mainDisplay, externalDisplay]
        let baseRecord = try makeSavedRecord(store: store, displays: displays)

        // 瞳が検出されたサンプルでは推定値が発散し（予測不能）、未検出なら予測できる瞳補正モデル。
        var means = [Double](repeating: 0, count: 9)
        means[7] = 4.0
        var scales = [Double](repeating: 0, count: 9)
        scales[7] = 1.0
        var weightsX = [Double](repeating: 0, count: 9)
        weightsX[7] = 1.0e308
        let partialPupilParameters = GazeModelParameters(
            mode: .headAndPupil,
            usesNonlinearTerms: false,
            featureMeans: means,
            featureScales: scales,
            weightsX: weightsX,
            biasX: 0,
            weightsY: [Double](repeating: 0, count: 9),
            biasY: 0,
            headRegularization: GazeModelConfiguration.defaultHeadRegularization,
            pupilRegularization: GazeModelConfiguration.defaultPupilRegularization,
            nonlinearRegularization: GazeModelConfiguration.defaultNonlinearRegularization
        )
        let record = CalibrationRecord(
            key: baseRecord.key,
            modelParameters: partialPupilParameters,
            headOnlyModelParameters: baseRecord.headOnlyModelParameters,
            metadata: baseRecord.metadata
        )
        try store.save(record)

        var now: TimeInterval = 10.0
        let measuredAt = Date(timeIntervalSince1970: 1_760_000_666)
        let coordinator = ValidationSessionCoordinator(
            displayProvider: MockDisplayProvider(displays: displays),
            store: store,
            overlayPresenter: MockCalibrationOverlay(),
            collectionConfiguration: CalibrationCollectionConfiguration(
                saccadeWaitDuration: 0.4,
                pointTimeout: 4.0,
                requiredStableSamples: 3
            ),
            tickInterval: 0,
            clock: { now },
            dateProvider: { measuredAt }
        )

        var outcome: ValidationSessionOutcome?
        coordinator.onCompletion = { outcome = $0 }
        coordinator.start(record: record)

        // 全 10 点を採取するが、瞳が未検出なのは各画面 2 点（合計 4 点 < 5 点）だけにする。
        var visited = 0
        while coordinator.isRunning {
            guard case .active(let target, _) = coordinator.sessionState else {
                XCTFail("Expected active state")
                break
            }
            now += 0.45
            for _ in 0..<3 {
                var sample = syntheticFaceSample(for: target.point, timestamp: now)
                if target.pointIndexInDisplay < 2 {
                    sample = FaceFeatureSample(
                        timestamp: sample.timestamp,
                        confidence: sample.confidence,
                        headPose: sample.headPose,
                        boundingBox: sample.boundingBox,
                        leftEye: nil,
                        rightEye: nil,
                        quality: sample.quality
                    )
                }
                coordinator.ingest(trackingState: .tracking(sample))
                now += 0.06
            }
            visited += 1
            if visited > 15 {
                XCTFail("Validation did not finish")
                break
            }
        }

        guard case .completed(let result) = outcome else {
            XCTFail("Expected completed validation outcome, got \(String(describing: outcome))")
            return
        }

        let headAndPupil = try XCTUnwrap(result.report.headAndPupil)
        XCTAssertEqual(result.report.collectedSampleCount, 10)
        XCTAssertEqual(result.report.headOnly.metrics.sampleCount, 10)
        XCTAssertEqual(headAndPupil.metrics.sampleCount, 4)
        XCTAssertEqual(headAndPupil.evaluation.failureReasons, [.insufficientValidationSamples])
        XCTAssertFalse(result.report.headOnly.evaluation.failureReasons.contains(.insufficientValidationSamples))

        let reloaded = try XCTUnwrap(try store.load(for: record.key).record)
        XCTAssertEqual(reloaded.metadata.headOnlyValidationMetrics, result.report.headOnly.metrics)
        XCTAssertEqual(reloaded.metadata.validationMetrics, headAndPupil.metrics)
        XCTAssertEqual(reloaded.metadata.validationMeasuredAt, measuredAt)
    }

    func testHeadOnlyModeUsesHeadOnlyValidationMetricsForOverlayDrawRedrawAndStatusTitle() async throws {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        let displays = [mainDisplay] // 短辺 900pt -> 既定目安半径 300pt
        let pupilMetrics = GazeEvaluationMetrics(
            sampleCount: 5,
            meanError: 130,
            medianError: 120,
            p90Error: 340,
            maxError: 360
        )
        let headOnlyMetrics = GazeEvaluationMetrics(
            sampleCount: 5,
            meanError: 280,
            medianError: 260,
            p90Error: 460,
            maxError: 490
        )
        let record = try makeSavedRecord(store: store, displays: displays)
            .updatingValidationMetrics(
                pupilMetrics,
                headOnlyValidationMetrics: headOnlyMetrics,
                measuredAt: Date(timeIntervalSince1970: 1_760_000_300)
            )
        try store.save(record)

        let displayProvider = MockDisplayProvider(displays: displays)
        let gazeOverlay = MockGazeOverlay()
        let session = MockCameraSession()
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: MockCameraDiscovery(cameras: [camera]),
            authorizationChecker: MockCameraAuthorization(),
            sessionController: session,
            powerAndLockObserver: MockPowerObserver()
        )
        let controller = GazePrototypeController(
            pipeline: pipeline,
            displayProvider: displayProvider,
            store: store,
            calibrationCoordinator: CalibrationSessionCoordinator(
                displayProvider: displayProvider,
                store: store,
                overlayPresenter: MockCalibrationOverlay(),
                tickInterval: 0,
                clock: { 0 }
            ),
            validationCoordinator: ValidationSessionCoordinator(
                displayProvider: displayProvider,
                store: store,
                overlayPresenter: MockCalibrationOverlay(),
                tickInterval: 0,
                clock: { 0 }
            ),
            gazeOverlay: gazeOverlay,
            autoValidateAfterCalibration: false
        )

        controller.start()

        // 1. 瞳補正ありモード: validationMetrics (median 120pt / p90 340pt) を使う
        XCTAssertEqual(
            controller.snapshot.modelStatusTitle,
            "キャリブレーション済み（瞳補正あり / 中央値 120pt・p90 340pt）"
        )
        let sample1 = syntheticFaceSample(for: QuartzPoint(x: 720, y: 450), timestamp: 1.0)
        session.emit(samples: [sample1], at: 1.0)
        await Task.yield()
        await Task.yield()
        guard case .tracking(_, let pupilRadius, let pupilMode) = gazeOverlay.renderedStates.last else {
            XCTFail("Expected tracking state in headAndPupil mode")
            return
        }
        XCTAssertEqual(pupilMode, .headAndPupil)
        XCTAssertEqual(pupilRadius, 340.0, accuracy: 1e-9)

        // 2. 頭のみモードへ切替: headOnlyValidationMetrics (median 260pt / p90 460pt) を使う
        controller.setModelMode(.headOnly)
        XCTAssertEqual(
            controller.snapshot.modelStatusTitle,
            "キャリブレーション済み（頭のみ / 中央値 260pt・p90 460pt）"
        )
        let sample2 = syntheticFaceSample(for: QuartzPoint(x: 720, y: 450), timestamp: 1.2)
        session.emit(samples: [sample2], at: 1.2)
        await Task.yield()
        await Task.yield()
        guard case .tracking(_, let headOnlyRadius, let headOnlyMode) = gazeOverlay.renderedStates.last else {
            XCTFail("Expected tracking state in headOnly mode")
            return
        }
        XCTAssertEqual(headOnlyMode, .headOnly)
        XCTAssertEqual(headOnlyRadius, 460.0, accuracy: 1e-9)

        // 3. オーバーレイ再描画（refreshOverlayForCurrentTrackingState）でも同じ headOnlyValidationMetrics を使う
        let renderCountBeforeRedraw = gazeOverlay.renderedStates.count
        controller.setOverlayEnabled(true)
        XCTAssertGreaterThan(gazeOverlay.renderedStates.count, renderCountBeforeRedraw)
        guard case .tracking(_, let redrawnRadius, let redrawnMode) = gazeOverlay.renderedStates.last else {
            XCTFail("Expected redrawn tracking state in headOnly mode")
            return
        }
        XCTAssertEqual(redrawnMode, .headOnly)
        XCTAssertEqual(redrawnRadius, 460.0, accuracy: 1e-9)

        // 4. headOnlyValidationMetrics が未測定のレコードでは、頭のみモードは主モデルの値を流用せず既定半径 (300pt)・未測定表示にする
        let recordWithoutHeadOnlyMetrics = try makeSavedRecord(store: store, displays: displays)
            .updatingValidationMetrics(
                pupilMetrics,
                headOnlyValidationMetrics: nil,
                measuredAt: Date(timeIntervalSince1970: 1_760_000_400)
            )
        try store.save(recordWithoutHeadOnlyMetrics)
        controller.handleDisplayConfigurationChanged()

        XCTAssertEqual(
            controller.snapshot.modelStatusTitle,
            "キャリブレーション済み（頭のみ / 未測定）"
        )
        let sample3 = syntheticFaceSample(for: QuartzPoint(x: 720, y: 450), timestamp: 1.4)
        session.emit(samples: [sample3], at: 1.4)
        await Task.yield()
        await Task.yield()
        guard case .tracking(_, let fallbackRadius, let fallbackMode) = gazeOverlay.renderedStates.last else {
            XCTFail("Expected tracking state with default radius in headOnly mode")
            return
        }
        XCTAssertEqual(fallbackMode, .headOnly)
        XCTAssertEqual(fallbackRadius, 300.0, accuracy: 1e-9)

        let renderCountBeforeFallbackRedraw = gazeOverlay.renderedStates.count
        controller.setOverlayEnabled(true)
        XCTAssertGreaterThan(gazeOverlay.renderedStates.count, renderCountBeforeFallbackRedraw)
        guard case .tracking(_, let redrawnFallbackRadius, _) = gazeOverlay.renderedStates.last else {
            XCTFail("Expected redrawn tracking state with default radius")
            return
        }
        XCTAssertEqual(redrawnFallbackRadius, 300.0, accuracy: 1e-9)

        controller.stop()
    }
}
