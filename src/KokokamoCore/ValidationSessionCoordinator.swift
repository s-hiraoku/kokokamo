import Foundation

/// 検証点ズレ測定セッションの完了結果（比較レポートと検証誤差を反映済みの保存レコード）。
public struct ValidationSessionResult: Hashable, Sendable {
    public let report: GazeValidationReport
    public let updatedRecord: CalibrationRecord

    public init(
        report: GazeValidationReport,
        updatedRecord: CalibrationRecord
    ) {
        self.report = report
        self.updatedRecord = updatedRecord
    }
}

/// 検証点ズレ測定セッションで起こりうるエラー。
public enum ValidationSessionError: Error, Equatable, Sendable {
    case noDisplays
    case displayQueryFailed(String)
    case displayConfigurationMismatch
    case missingHeadOnlyModel
    case invalidStoredModels(String)
    case insufficientSamples(required: Int, actual: Int)
    case evaluationFailed
    case persistenceFailed(CalibrationStoreError)
}

/// 検証点ズレ測定セッションの最終結果。
public enum ValidationSessionOutcome: Equatable, Sendable {
    case completed(ValidationSessionResult)
    case cancelled
    case failed(ValidationSessionError)
}

/// キャリブレーション後の検証点ズレ測定フロー（検証点提示・サンプル収集・Vision 診断・
/// 頭のみ vs 瞳補正あり比較・メタデータ保存）を統合するコーディネータ。
@MainActor
public final class ValidationSessionCoordinator {
    public let collectionConfiguration: CalibrationCollectionConfiguration
    public let normalizedPositions: [ValidationPointGenerator.NormalizedTarget]
    public let criteria: ValidationPassCriteria

    public private(set) var isRunning: Bool = false
    public private(set) var sessionState: CalibrationSessionState = .idle

    public var onStateChange: ((CalibrationSessionState) -> Void)?
    public var onCompletion: ((ValidationSessionOutcome) -> Void)?

    private let displayProvider: any DisplayProviding
    private let store: any CalibrationStoring
    private let overlayPresenter: any CalibrationOverlayPresenting
    private let clock: () -> TimeInterval
    private let dateProvider: () -> Date
    private let tickInterval: TimeInterval

    private var stateMachine: CalibrationCollectionStateMachine?
    private var diagnosticsCollector = VisionHeadPoseDiagnosticsCollector()
    private var activeRecord: CalibrationRecord?
    private var activeHeadOnlyModel: GazeEstimationModel?
    private var activeHeadAndPupilModel: GazeEstimationModel?
    private var activeDisplays: [DisplayInfo] = []
    private var tickTimer: Timer?

    public init(
        displayProvider: any DisplayProviding,
        store: any CalibrationStoring,
        overlayPresenter: any CalibrationOverlayPresenting,
        collectionConfiguration: CalibrationCollectionConfiguration = CalibrationCollectionConfiguration(),
        normalizedPositions: [ValidationPointGenerator.NormalizedTarget] = ValidationPointGenerator.defaultNormalizedPositions,
        criteria: ValidationPassCriteria = ValidationPassCriteria(),
        tickInterval: TimeInterval = 0.05,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.displayProvider = displayProvider
        self.store = store
        self.overlayPresenter = overlayPresenter
        self.collectionConfiguration = collectionConfiguration
        self.normalizedPositions = normalizedPositions
        self.criteria = criteria
        self.tickInterval = tickInterval
        self.clock = clock
        self.dateProvider = dateProvider
    }

    public static func makeSystemDefault(
        store: any CalibrationStoring = JSONCalibrationStore.makeDefault(),
        collectionConfiguration: CalibrationCollectionConfiguration = CalibrationCollectionConfiguration(),
        criteria: ValidationPassCriteria = ValidationPassCriteria()
    ) -> ValidationSessionCoordinator {
        ValidationSessionCoordinator(
            displayProvider: SystemDisplayProvider(),
            store: store,
            overlayPresenter: CalibrationOverlayWindowController(purpose: .validation),
            collectionConfiguration: collectionConfiguration,
            criteria: criteria
        )
    }

    /// 保存済み（またはキャリブレーション直後の）レコードに対して検証点ズレ測定を開始する。
    public func start(record: CalibrationRecord) {
        if isRunning {
            stopInternalSession()
        }

        let displays: [DisplayInfo]
        do {
            displays = try displayProvider.currentDisplays()
        } catch {
            notifyCompletion(.failed(.displayQueryFailed(String(describing: error))))
            return
        }

        let orderedDisplays = CalibrationPointGenerator.orderedDisplays(from: displays)
        guard !orderedDisplays.isEmpty else {
            notifyCompletion(.failed(.noDisplays))
            return
        }

        let currentFingerprint = DisplayConfigurationFingerprint(orderedDisplays)
        guard currentFingerprint == record.key.displayConfiguration else {
            notifyCompletion(.failed(.displayConfigurationMismatch))
            return
        }

        let headOnlyModel: GazeEstimationModel
        let headAndPupilModel: GazeEstimationModel?
        do {
            let primaryModel = try record.makeModel()
            guard let resolvedHeadOnly = try record.makeHeadOnlyModel() else {
                notifyCompletion(.failed(.missingHeadOnlyModel))
                return
            }
            headOnlyModel = resolvedHeadOnly
            headAndPupilModel = primaryModel.mode == .headAndPupil ? primaryModel : nil
        } catch {
            notifyCompletion(.failed(.invalidStoredModels(String(describing: error))))
            return
        }

        let targets = ValidationPointGenerator.generate(
            for: orderedDisplays,
            normalizedPositions: normalizedPositions
        )
        guard !targets.isEmpty else {
            notifyCompletion(.failed(.noDisplays))
            return
        }

        var machine = CalibrationCollectionStateMachine(
            targets: targets,
            configuration: collectionConfiguration
        )
        let update = machine.start(at: clock())

        diagnosticsCollector.reset()
        activeRecord = record
        activeHeadOnlyModel = headOnlyModel
        activeHeadAndPupilModel = headAndPupilModel
        activeDisplays = orderedDisplays
        stateMachine = machine
        isRunning = true

        overlayPresenter.onManualConfirm = { [weak self] in
            self?.confirmCurrentPoint()
        }
        overlayPresenter.onCancel = { [weak self] in
            self?.cancel()
        }
        overlayPresenter.present(displays: orderedDisplays)

        startTickTimerIfNeeded()
        applyUpdate(update)
    }

    /// 顔特徴量サンプル（未検出時は `nil`）を現在の測定セッションへ供給する。
    public func ingest(sample: FaceFeatureSample?) {
        guard isRunning, var machine = stateMachine else { return }
        if let sample {
            diagnosticsCollector.record(sample)
        }
        let now = clock()
        let update = machine.ingest(sample: sample, at: sample?.timestamp ?? now, now: now)
        stateMachine = machine
        applyUpdate(update)
    }

    /// `FaceCapturePipeline` の追跡状態をそのまま供給するヘルパー。
    public func ingest(trackingState: FaceTrackingState) {
        switch trackingState {
        case .tracking(let sample):
            ingest(sample: sample)
        case .noFace:
            ingest(sample: nil)
        }
    }

    /// 測定中にカメラが停止・喪失・別カメラへ切り替わった場合はセッションを中止する。
    public func handle(pipelineState: CapturePipelineState) {
        guard isRunning, pipelineState.activeCamera?.id != activeRecord?.key.cameraID else { return }
        cancel()
    }

    /// 定期経過処理（サッカード進捗更新・タイムアウト処理）。
    public func tick() {
        guard isRunning, var machine = stateMachine else { return }
        let update = machine.tick(at: clock())
        stateMachine = machine
        applyUpdate(update)
    }

    /// 現在の検証点を手動確定する（`Space` 相当）。
    public func confirmCurrentPoint() {
        guard isRunning, var machine = stateMachine else { return }
        let update = machine.confirmCurrentPoint(at: clock())
        stateMachine = machine
        applyUpdate(update)
    }

    /// 検証点ズレ測定をキャンセルする（`Esc` 相当）。
    public func cancel() {
        guard isRunning else { return }
        if var machine = stateMachine {
            let update = machine.cancel()
            stateMachine = machine
            sessionState = update.state
            onStateChange?(update.state)
        }
        stopInternalSession()
        notifyCompletion(.cancelled)
    }

    // MARK: - Private

    private func applyUpdate(_ update: CalibrationCollectionUpdate) {
        sessionState = update.state
        onStateChange?(update.state)

        switch update.state {
        case .idle:
            break
        case .active:
            overlayPresenter.render(state: update.state)
        case .completed(let collectionResult):
            finalizeValidation(collectionResult)
        case .cancelled:
            stopInternalSession()
            notifyCompletion(.cancelled)
        }
    }

    private func finalizeValidation(_ collectionResult: CalibrationCollectionResult) {
        let record = activeRecord
        let headOnlyModel = activeHeadOnlyModel
        let headAndPupilModel = activeHeadAndPupilModel
        let displays = activeDisplays
        let diagnostics = diagnosticsCollector.finalize()

        stopInternalSession()

        guard let record, let headOnlyModel else {
            notifyCompletion(.failed(.evaluationFailed))
            return
        }

        if let shortage = GazeValidationEvaluator.sampleShortage(
            collection: collectionResult,
            displays: displays
        ) {
            notifyCompletion(
                .failed(.insufficientSamples(required: shortage.required, actual: shortage.actual))
            )
            return
        }

        let samples = collectionResult.collectedSamples
        let measuredAt = dateProvider()
        guard let report = GazeValidationEvaluator.evaluate(
            samples: samples,
            totalValidationPointCount: collectionResult.totalTargetCount,
            displays: displays,
            cameraID: record.key.cameraID,
            headOnlyModel: headOnlyModel,
            headAndPupilModel: headAndPupilModel,
            visionDiagnostics: diagnostics,
            criteria: criteria,
            measuredAt: measuredAt
        ) else {
            notifyCompletion(.failed(.evaluationFailed))
            return
        }

        if report.headOnly.evaluation.failureReasons.contains(.insufficientValidationSamples)
            || (report.headAndPupil?.evaluation.failureReasons.contains(.insufficientValidationSamples) ?? false) {
            let required = GazeValidationEvaluator.minimumRequiredSampleCount(
                totalValidationPointCount: collectionResult.totalTargetCount
            )
            let evaluatedCount = min(
                report.headOnly.metrics.sampleCount,
                report.headAndPupil?.metrics.sampleCount ?? report.headOnly.metrics.sampleCount
            )
            if evaluatedCount < required {
                notifyCompletion(.failed(.insufficientSamples(required: required, actual: evaluatedCount)))
            } else {
                notifyCompletion(
                    .failed(
                        .insufficientSamples(
                            required: GazeValidationEvaluator.minimumSamplesPerDisplay,
                            actual: 0
                        )
                    )
                )
            }
            return
        }

        let primaryMetrics = report.summary(for: record.metadata.modelMode)?.metrics
            ?? report.preferredSummary.metrics
        let updatedRecord = record.updatingValidationMetrics(
            primaryMetrics,
            headOnlyValidationMetrics: report.headOnly.metrics,
            measuredAt: measuredAt
        )

        do {
            try store.save(updatedRecord)
        } catch let error as CalibrationStoreError {
            notifyCompletion(.failed(.persistenceFailed(error)))
            return
        } catch {
            notifyCompletion(.failed(.persistenceFailed(.ioFailed(error.localizedDescription))))
            return
        }

        notifyCompletion(
            .completed(ValidationSessionResult(report: report, updatedRecord: updatedRecord))
        )
    }

    private func startTickTimerIfNeeded() {
        stopTickTimer()
        guard tickInterval.isFinite, tickInterval > 0 else { return }
        let timer = Timer(timeInterval: tickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopTickTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func stopInternalSession() {
        stopTickTimer()
        overlayPresenter.onManualConfirm = nil
        overlayPresenter.onCancel = nil
        overlayPresenter.dismiss()
        stateMachine = nil
        diagnosticsCollector.reset()
        activeRecord = nil
        activeHeadOnlyModel = nil
        activeHeadAndPupilModel = nil
        activeDisplays = []
        isRunning = false
    }

    private func notifyCompletion(_ outcome: ValidationSessionOutcome) {
        onCompletion?(outcome)
    }
}
