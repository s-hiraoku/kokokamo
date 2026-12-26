import Foundation

/// キャリブレーション完了時に学習される 2 種類のモデル（頭のみ・瞳補正あり）。
public struct CalibrationTrainedModels: Hashable, Sendable {
    public let headOnly: GazeEstimationModel
    public let headAndPupil: GazeEstimationModel

    public init(headOnly: GazeEstimationModel, headAndPupil: GazeEstimationModel) {
        self.headOnly = headOnly
        self.headAndPupil = headAndPupil
    }

    public func model(for mode: GazeModelMode) -> GazeEstimationModel {
        switch mode {
        case .headOnly:
            return headOnly
        case .headAndPupil:
            return headAndPupil
        }
    }
}

/// キャリブレーション完了時の結果（収集結果・学習済みモデル群・永続化済みレコード）。
public struct CalibrationCompletionResult: Hashable, Sendable {
    public let key: CalibrationKey
    public let collection: CalibrationCollectionResult
    public let models: CalibrationTrainedModels
    public let savedRecord: CalibrationRecord

    public init(
        key: CalibrationKey,
        collection: CalibrationCollectionResult,
        models: CalibrationTrainedModels,
        savedRecord: CalibrationRecord
    ) {
        self.key = key
        self.collection = collection
        self.models = models
        self.savedRecord = savedRecord
    }
}

/// キャリブレーションセッションで起こりうるエラー。
public enum CalibrationSessionError: Error, Equatable, Sendable {
    case noDisplays
    case displayQueryFailed(String)
    case insufficientSamples(required: Int, actual: Int)
    case trainingFailed(GazeModelError)
    case persistenceFailed(CalibrationStoreError)
}

/// キャリブレーションセッションの最終結果。
public enum CalibrationSessionOutcome: Equatable, Sendable {
    case completed(CalibrationCompletionResult)
    case cancelled
    case failed(CalibrationSessionError)
}

/// 収集済みサンプルから頭のみ・瞳補正ありの両モデルを学習し永続化する純粋な仕上げ処理。
public enum CalibrationFinalizer {
    public static func finalize(
        collection: CalibrationCollectionResult,
        key: CalibrationKey,
        store: any CalibrationStoring,
        primaryMode: GazeModelMode = .headAndPupil,
        headOnlyConfiguration: GazeModelConfiguration = GazeModelConfiguration(mode: .headOnly),
        headAndPupilConfiguration: GazeModelConfiguration = GazeModelConfiguration(mode: .headAndPupil),
        createdAt: Date = Date()
    ) throws -> CalibrationCompletionResult {
        let samples = collection.collectedSamples
        guard samples.count >= GazeEstimationModel.minimumTrainingSamples else {
            throw CalibrationSessionError.insufficientSamples(
                required: GazeEstimationModel.minimumTrainingSamples,
                actual: samples.count
            )
        }

        // 合計だけでは、ある画面の点がすべて欠けても通過するため、画面ごとにも確認する。
        for target in collection.outcomes.map(\.target) {
            let count = collection.collectedSamples(onDisplay: target.displayUUID).count
            guard count >= GazeEstimationModel.minimumTrainingSamples else {
                throw CalibrationSessionError.insufficientSamples(
                    required: GazeEstimationModel.minimumTrainingSamples,
                    actual: count
                )
            }
        }

        let resolvedHeadOnlyConfig = GazeModelConfiguration(
            mode: .headOnly,
            headRegularization: headOnlyConfiguration.headRegularization,
            pupilRegularization: headOnlyConfiguration.pupilRegularization,
            nonlinearRegularization: headOnlyConfiguration.nonlinearRegularization,
            nonlinearTerms: headOnlyConfiguration.nonlinearTerms
        )
        let resolvedHeadAndPupilConfig = GazeModelConfiguration(
            mode: .headAndPupil,
            headRegularization: headAndPupilConfiguration.headRegularization,
            pupilRegularization: headAndPupilConfiguration.pupilRegularization,
            nonlinearRegularization: headAndPupilConfiguration.nonlinearRegularization,
            nonlinearTerms: headAndPupilConfiguration.nonlinearTerms
        )

        let headOnlyModel: GazeEstimationModel
        let headAndPupilModel: GazeEstimationModel
        do {
            headOnlyModel = try GazeEstimationModel.train(
                samples: samples,
                configuration: resolvedHeadOnlyConfig
            )
            headAndPupilModel = try GazeEstimationModel.train(
                samples: samples,
                configuration: resolvedHeadAndPupilConfig
            )
        } catch let error as GazeModelError {
            throw CalibrationSessionError.trainingFailed(error)
        } catch {
            throw CalibrationSessionError.trainingFailed(.numericalInstability)
        }

        let models = CalibrationTrainedModels(
            headOnly: headOnlyModel,
            headAndPupil: headAndPupilModel
        )
        let primaryModel = models.model(for: primaryMode)
        let companionHeadOnly: GazeEstimationModel? = primaryMode == .headAndPupil ? headOnlyModel : nil

        let record = CalibrationRecord(
            key: key,
            model: primaryModel,
            headOnlyModel: companionHeadOnly,
            calibrationPointCount: samples.count,
            validationMetrics: nil,
            createdAt: createdAt
        )

        do {
            try store.save(record)
        } catch let error as CalibrationStoreError {
            throw CalibrationSessionError.persistenceFailed(error)
        } catch {
            throw CalibrationSessionError.persistenceFailed(.ioFailed(error.localizedDescription))
        }

        return CalibrationCompletionResult(
            key: key,
            collection: collection,
            models: models,
            savedRecord: record
        )
    }
}

/// マルチディスプレイ 9 点キャリブレーションの一連のフロー（点生成・オーバーレイ表示・
/// サンプル収集・モデル学習・永続化・完了通知）を統合するコーディネータ。
@MainActor
public final class CalibrationSessionCoordinator {
    public let collectionConfiguration: CalibrationCollectionConfiguration
    public let marginFraction: Double
    public let primaryModelMode: GazeModelMode

    public private(set) var isRunning: Bool = false
    public private(set) var sessionState: CalibrationSessionState = .idle

    public var onStateChange: ((CalibrationSessionState) -> Void)?
    public var onCompletion: ((CalibrationSessionOutcome) -> Void)?

    private let displayProvider: any DisplayProviding
    private let store: any CalibrationStoring
    private let overlayPresenter: any CalibrationOverlayPresenting
    private let headOnlyModelConfiguration: GazeModelConfiguration
    private let headAndPupilModelConfiguration: GazeModelConfiguration
    private let clock: () -> TimeInterval
    private let dateProvider: () -> Date
    private let tickInterval: TimeInterval

    private var stateMachine: CalibrationCollectionStateMachine?
    private var activeKey: CalibrationKey?
    private var tickTimer: Timer?

    public init(
        displayProvider: any DisplayProviding,
        store: any CalibrationStoring,
        overlayPresenter: any CalibrationOverlayPresenting,
        collectionConfiguration: CalibrationCollectionConfiguration = CalibrationCollectionConfiguration(),
        marginFraction: Double = CalibrationPointGenerator.defaultMarginFraction,
        primaryModelMode: GazeModelMode = .headAndPupil,
        headOnlyModelConfiguration: GazeModelConfiguration = GazeModelConfiguration(mode: .headOnly),
        headAndPupilModelConfiguration: GazeModelConfiguration = GazeModelConfiguration(mode: .headAndPupil),
        tickInterval: TimeInterval = 0.05,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.displayProvider = displayProvider
        self.store = store
        self.overlayPresenter = overlayPresenter
        self.collectionConfiguration = collectionConfiguration
        self.marginFraction = marginFraction
        self.primaryModelMode = primaryModelMode
        self.headOnlyModelConfiguration = headOnlyModelConfiguration
        self.headAndPupilModelConfiguration = headAndPupilModelConfiguration
        self.tickInterval = tickInterval
        self.clock = clock
        self.dateProvider = dateProvider
    }

    public static func makeSystemDefault(
        store: any CalibrationStoring = JSONCalibrationStore.makeDefault(),
        collectionConfiguration: CalibrationCollectionConfiguration = CalibrationCollectionConfiguration()
    ) -> CalibrationSessionCoordinator {
        CalibrationSessionCoordinator(
            displayProvider: SystemDisplayProvider(),
            store: store,
            overlayPresenter: CalibrationOverlayWindowController(),
            collectionConfiguration: collectionConfiguration
        )
    }

    /// 接続中の全ディスプレイを対象に 9 点キャリブレーションを開始する。
    public func start(cameraID: CameraIdentifier) {
        var rng = SystemRandomNumberGenerator()
        start(cameraID: cameraID, using: &rng)
    }

    /// 任意の乱数生成器を使ってキャリブレーションを開始する（テストで決定的実行可能）。
    public func start<RNG: RandomNumberGenerator>(
        cameraID: CameraIdentifier,
        using rng: inout RNG
    ) {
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

        let targets = CalibrationPointGenerator.generate(
            for: orderedDisplays,
            marginFraction: marginFraction,
            using: &rng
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

        activeKey = CalibrationKey(cameraID: cameraID, displays: orderedDisplays)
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

    /// 顔特徴量サンプル（未検出時は `nil`）を現在のセッションへ供給する。
    ///
    /// `sample.timestamp` は `clock` と同じ時間軸の撮影時刻であること。
    public func ingest(sample: FaceFeatureSample?) {
        guard isRunning, var machine = stateMachine else { return }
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

    /// 開始時のカメラが使えなくなった（停止・喪失・別カメラへの切替）場合はセッションを中止する。
    /// 別カメラのフレームが開始時のカメラのモデルへ混ざることを防ぐ。
    public func handle(pipelineState: CapturePipelineState) {
        guard isRunning, pipelineState.activeCamera?.id != activeKey?.cameraID else { return }
        cancel()
    }

    /// 定期経過処理（サッカード進捗更新・タイムアウト処理）。
    public func tick() {
        guard isRunning, var machine = stateMachine else { return }
        let update = machine.tick(at: clock())
        stateMachine = machine
        applyUpdate(update)
    }

    /// 現在の点を手動確定する（`Space` 相当）。
    public func confirmCurrentPoint() {
        guard isRunning, var machine = stateMachine else { return }
        let update = machine.confirmCurrentPoint(at: clock())
        stateMachine = machine
        applyUpdate(update)
    }

    /// キャリブレーション全体をキャンセルする（`Esc` 相当）。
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
            let key = activeKey
            stopInternalSession()
            guard let key else {
                notifyCompletion(.failed(.noDisplays))
                return
            }
            do {
                let result = try CalibrationFinalizer.finalize(
                    collection: collectionResult,
                    key: key,
                    store: store,
                    primaryMode: primaryModelMode,
                    headOnlyConfiguration: headOnlyModelConfiguration,
                    headAndPupilConfiguration: headAndPupilModelConfiguration,
                    createdAt: dateProvider()
                )
                notifyCompletion(.completed(result))
            } catch let error as CalibrationSessionError {
                notifyCompletion(.failed(error))
            } catch {
                notifyCompletion(.failed(.trainingFailed(.numericalInstability)))
            }
        case .cancelled:
            stopInternalSession()
            notifyCompletion(.cancelled)
        }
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
        activeKey = nil
        isRunning = false
    }

    private func notifyCompletion(_ outcome: CalibrationSessionOutcome) {
        onCompletion?(outcome)
    }
}
