import Foundation

/// 試作1アプリの現在の動作モード。
public enum PrototypeActivity: Equatable, Sendable {
    case idle
    case calibrating
    case validating
}

/// メニューバー UI 描画用の状態スナップショット。
public struct PrototypeStatusSnapshot: Equatable, Sendable {
    public let pipelineState: CapturePipelineState
    public let activity: PrototypeActivity
    public let isCalibrated: Bool
    public let isOverlayEnabled: Bool
    public let selectedModelMode: GazeModelMode
    public let canSelectHeadAndPupil: Bool
    public let canSelectHeadOnly: Bool
    public let canStartValidation: Bool
    public let activeRecord: CalibrationRecord?
    public let lastValidationReport: GazeValidationReport?
    public let statusMessage: String

    public init(
        pipelineState: CapturePipelineState,
        activity: PrototypeActivity,
        isCalibrated: Bool,
        isOverlayEnabled: Bool,
        selectedModelMode: GazeModelMode,
        canSelectHeadAndPupil: Bool,
        canSelectHeadOnly: Bool,
        canStartValidation: Bool,
        activeRecord: CalibrationRecord?,
        lastValidationReport: GazeValidationReport?,
        statusMessage: String
    ) {
        self.pipelineState = pipelineState
        self.activity = activity
        self.isCalibrated = isCalibrated
        self.isOverlayEnabled = isOverlayEnabled
        self.selectedModelMode = selectedModelMode
        self.canSelectHeadAndPupil = canSelectHeadAndPupil
        self.canSelectHeadOnly = canSelectHeadOnly
        self.canStartValidation = canStartValidation
        self.activeRecord = activeRecord
        self.lastValidationReport = lastValidationReport
        self.statusMessage = statusMessage
    }

    /// メニューバー上のカメラ稼働状態表示文字列。
    public var cameraStatusTitle: String {
        switch pipelineState {
        case .running(let camera):
            return "カメラ: 稼働中（\(camera.localizedName)）"
        case .pausedByUser:
            return "カメラ: 一時停止中"
        case .suspended:
            return "カメラ: スリープ／画面ロックにより停止中"
        case .unauthorized:
            return "カメラ: 権限が未許可です"
        case .noCamera:
            return "カメラ: 利用可能なカメラが見つかりません"
        case .failed(let message):
            return "カメラ: エラー（\(message)）"
        case .stopped:
            return "カメラ: 停止中"
        }
    }

    /// 現在実際に推論に使われる推定モード。
    private var effectiveModelMode: GazeModelMode {
        switch selectedModelMode {
        case .headAndPupil:
            if canSelectHeadAndPupil { return .headAndPupil }
            if canSelectHeadOnly { return .headOnly }
            return .headAndPupil
        case .headOnly:
            if canSelectHeadOnly { return .headOnly }
            if canSelectHeadAndPupil { return .headAndPupil }
            return .headOnly
        }
    }

    /// メニューバー上のキャリブレーション・検証状態文字列。
    public var modelStatusTitle: String {
        guard let record = activeRecord else {
            return "キャリブレーション: 未実施"
        }
        let mode = effectiveModelMode
        let modeText = mode == .headAndPupil ? "瞳補正あり" : "頭のみ"
        if let metrics = record.metadata.validationMetrics(for: mode) {
            let medianText = String(format: "%.0fpt", metrics.medianError)
            let p90Text = String(format: "%.0fpt", metrics.p90Error)
            return "キャリブレーション済み（\(modeText) / 中央値 \(medianText)・p90 \(p90Text)）"
        }
        return "キャリブレーション済み（\(modeText) / 未測定）"
    }

    /// 一時停止／再開メニュー項目のタイトル。
    public var pauseResumeTitle: String {
        switch pipelineState {
        case .pausedByUser, .stopped:
            return "カメラを再開"
        default:
            return "カメラを一時停止"
        }
    }
}

/// 試作1の全機能（常時視線推定＋リアルタイムオーバーレイ、9点キャリブレーション、
/// 検証点ズレ測定、頭のみ／瞳補正あり切替、一時停止／再開）を統合管理するコントローラ。
@MainActor
public final class GazePrototypeController {
    private enum PendingAction {
        case calibration
        case validation
    }

    public let pipeline: FaceCapturePipeline
    public let calibrationCoordinator: CalibrationSessionCoordinator
    public let validationCoordinator: ValidationSessionCoordinator

    public var autoValidateAfterCalibration: Bool
    public private(set) var isOverlayEnabled: Bool
    public private(set) var selectedModelMode: GazeModelMode
    public private(set) var activeRecord: CalibrationRecord?
    public private(set) var lastValidationReport: GazeValidationReport?
    public private(set) var currentDisplays: [DisplayInfo] = []
    public private(set) var lastStatusMessage: String = "待機中"

    public var onSnapshotChange: ((PrototypeStatusSnapshot) -> Void)?
    public var onValidationReport: ((GazeValidationReport) -> Void)?

    private let displayProvider: any DisplayProviding
    private let store: any CalibrationStoring
    private let gazeOverlay: any GazeOverlayPresenting

    private var gazeEstimator: GazeEstimator
    private var headOnlyModel: GazeEstimationModel?
    private var headAndPupilModel: GazeEstimationModel?
    private var pendingAction: PendingAction?

    public var activity: PrototypeActivity {
        if calibrationCoordinator.isRunning {
            return .calibrating
        }
        if validationCoordinator.isRunning {
            return .validating
        }
        return .idle
    }

    public var snapshot: PrototypeStatusSnapshot {
        PrototypeStatusSnapshot(
            pipelineState: pipeline.pipelineState,
            activity: activity,
            isCalibrated: activeRecord != nil,
            isOverlayEnabled: isOverlayEnabled,
            selectedModelMode: selectedModelMode,
            canSelectHeadAndPupil: headAndPupilModel != nil,
            canSelectHeadOnly: headOnlyModel != nil,
            canStartValidation: activeRecord != nil && headOnlyModel != nil,
            activeRecord: activeRecord,
            lastValidationReport: lastValidationReport,
            statusMessage: lastStatusMessage
        )
    }

    public init(
        pipeline: FaceCapturePipeline,
        displayProvider: any DisplayProviding,
        store: any CalibrationStoring,
        calibrationCoordinator: CalibrationSessionCoordinator,
        validationCoordinator: ValidationSessionCoordinator,
        gazeOverlay: any GazeOverlayPresenting,
        gazeEstimator: GazeEstimator = GazeEstimator(filter: OneEuroPointFilter()),
        initialModelMode: GazeModelMode = .headAndPupil,
        isOverlayEnabled: Bool = true,
        autoValidateAfterCalibration: Bool = true
    ) {
        self.pipeline = pipeline
        self.displayProvider = displayProvider
        self.store = store
        self.calibrationCoordinator = calibrationCoordinator
        self.validationCoordinator = validationCoordinator
        self.gazeOverlay = gazeOverlay
        self.gazeEstimator = gazeEstimator
        self.selectedModelMode = initialModelMode
        self.isOverlayEnabled = isOverlayEnabled
        self.autoValidateAfterCalibration = autoValidateAfterCalibration

        bindCallbacks()
    }

    public static func makeSystemDefault(
        store: any CalibrationStoring = JSONCalibrationStore.makeDefault(),
        autoValidateAfterCalibration: Bool = true
    ) -> GazePrototypeController {
        let displayProvider = SystemDisplayProvider()
        let pipeline = FaceCapturePipeline.makeSystemDefault()
        let calibrationCoordinator = CalibrationSessionCoordinator(
            displayProvider: displayProvider,
            store: store,
            overlayPresenter: CalibrationOverlayWindowController(purpose: .calibration)
        )
        let validationCoordinator = ValidationSessionCoordinator(
            displayProvider: displayProvider,
            store: store,
            overlayPresenter: CalibrationOverlayWindowController(purpose: .validation)
        )
        let gazeOverlay = GazeOverlayWindowController()
        return GazePrototypeController(
            pipeline: pipeline,
            displayProvider: displayProvider,
            store: store,
            calibrationCoordinator: calibrationCoordinator,
            validationCoordinator: validationCoordinator,
            gazeOverlay: gazeOverlay,
            autoValidateAfterCalibration: autoValidateAfterCalibration
        )
    }

    // MARK: - Lifecycle & Menu Actions

    /// カメラパイプラインを開始し、現在のカメラ×画面構成に一致するキャリブレーションを読み込む。
    public func start() {
        refreshDisplays()
        pipeline.start()
        if let camera = pipeline.pipelineState.activeCamera {
            loadSavedCalibration(for: camera.id)
        }
        syncOverlayPresentation()
        notifySnapshot()
    }

    /// 必要に応じてカメラ権限を要求したうえで開始する。
    public func startWithPermissionRequest() async {
        refreshDisplays()
        await pipeline.startWithPermissionRequest()
        if let camera = pipeline.pipelineState.activeCamera {
            loadSavedCalibration(for: camera.id)
        }
        syncOverlayPresentation()
        notifySnapshot()
    }

    /// アプリ終了時などの完全停止。
    public func stop() {
        pendingAction = nil
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.cancel()
        }
        if validationCoordinator.isRunning {
            validationCoordinator.cancel()
        }
        gazeOverlay.dismiss()
        pipeline.stop()
        gazeEstimator.resetFilter()
        lastStatusMessage = "停止中"
        notifySnapshot()
    }

    /// カメラ処理を一時停止または再開する。
    public func togglePause() {
        switch pipeline.pipelineState {
        case .pausedByUser:
            lastStatusMessage = "カメラを再開しています…"
            pipeline.resume()
        case .stopped:
            lastStatusMessage = "カメラを開始しています…"
            Task { [weak self] in
                await self?.startWithPermissionRequest()
            }
        default:
            pendingAction = nil
            if calibrationCoordinator.isRunning {
                calibrationCoordinator.cancel()
            }
            if validationCoordinator.isRunning {
                validationCoordinator.cancel()
            }
            gazeOverlay.dismiss()
            gazeEstimator.resetFilter()
            lastStatusMessage = "一時停止中"
            pipeline.pause()
        }
        notifySnapshot()
    }

    /// 9 点キャリブレーションを開始（実行中ならキャンセル）する。
    public func toggleCalibration() {
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.cancel()
            return
        }
        startCalibration()
    }

    /// 9 点キャリブレーションを開始する。カメラ未稼働なら起動してから開始する。
    public func startCalibration() {
        if validationCoordinator.isRunning {
            validationCoordinator.cancel()
        }
        if let camera = pipeline.pipelineState.activeCamera {
            beginCalibration(with: camera)
            return
        }

        beginPendingActionIfPossible(.calibration, preparingMessage: "カメラを起動してキャリブレーションを準備中…")
    }

    /// 検証点ズレ測定を開始（実行中ならキャンセル）する。
    public func toggleValidation() {
        if validationCoordinator.isRunning {
            validationCoordinator.cancel()
            return
        }
        startValidation()
    }

    /// 保存済みモデルに対して検証点ズレ測定を開始する。
    public func startValidation() {
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.cancel()
        }
        refreshDisplays()
        if activeRecord == nil, let camera = pipeline.pipelineState.activeCamera ?? pipeline.selectedCamera {
            loadSavedCalibration(for: camera.id)
        }
        guard activeRecord != nil else {
            lastStatusMessage = "先に9点キャリブレーションを実施してください"
            notifySnapshot()
            return
        }

        if let camera = pipeline.pipelineState.activeCamera {
            beginValidation(for: camera.id)
            return
        }

        beginPendingActionIfPossible(.validation, preparingMessage: "カメラを起動してズレ測定を準備中…")
    }

    /// 表示に使う視線推定モデル（頭のみ／瞳補正あり）を切り替える。
    public func setModelMode(_ mode: GazeModelMode) {
        selectedModelMode = mode
        applyActiveModelToEstimator()
        refreshOverlayForCurrentTrackingState()
        lastStatusMessage = mode == .headAndPupil
            ? "推定モードを「瞳補正あり」に切り替えました"
            : "推定モードを「頭のみ」に切り替えました"
        notifySnapshot()
    }

    /// リアルタイム視線点オーバーレイ表示の ON / OFF を切り替える。
    public func setOverlayEnabled(_ enabled: Bool) {
        isOverlayEnabled = enabled
        if !enabled {
            gazeEstimator.resetFilter()
        }
        syncOverlayPresentation()
        notifySnapshot()
    }

    /// オーバーレイ表示の ON / OFF を反転する。
    public func toggleOverlayEnabled() {
        setOverlayEnabled(!isOverlayEnabled)
    }

    /// ディスプレイ構成変更通知を受け取り、保存済みキャリブレーションを再照合しオーバーレイを再配置する。
    public func handleDisplayConfigurationChanged() {
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.cancel()
        }
        if validationCoordinator.isRunning {
            validationCoordinator.cancel()
        }
        refreshDisplays()
        if let camera = pipeline.pipelineState.activeCamera ?? pipeline.selectedCamera {
            loadSavedCalibration(for: camera.id)
        } else {
            clearLoadedModels()
        }
        if gazeOverlay.isPresented {
            gazeOverlay.dismiss()
        }
        syncOverlayPresentation()
        notifySnapshot()
    }

    // MARK: - Private Wiring

    private func bindCallbacks() {
        pipeline.onTrackingStateChange = { [weak self] trackingState in
            self?.handleTrackingStateChange(trackingState)
        }
        pipeline.onPipelineStateChange = { [weak self] pipelineState in
            self?.handlePipelineStateChange(pipelineState)
        }
        calibrationCoordinator.onCompletion = { [weak self] outcome in
            self?.handleCalibrationCompletion(outcome)
        }
        validationCoordinator.onCompletion = { [weak self] outcome in
            self?.handleValidationCompletion(outcome)
        }
    }

    private func handlePipelineStateChange(_ state: CapturePipelineState) {
        if let pending = pendingAction {
            switch state {
            case .running(let camera):
                pendingAction = nil
                switch pending {
                case .calibration:
                    beginCalibration(with: camera)
                case .validation:
                    beginValidation(for: camera.id)
                }
                return
            case .unauthorized:
                pendingAction = nil
                lastStatusMessage = "カメラ権限が許可されていません"
            case .noCamera:
                pendingAction = nil
                lastStatusMessage = "利用可能なカメラが見つかりません"
            case .failed(let message):
                pendingAction = nil
                lastStatusMessage = "カメラ起動エラー: \(message)"
            case .suspended:
                pendingAction = nil
                lastStatusMessage = "スリープまたは画面ロック中のため開始できません"
            case .pausedByUser, .stopped:
                break
            }
            syncOverlayPresentation()
            notifySnapshot()
            return
        }

        if calibrationCoordinator.isRunning {
            calibrationCoordinator.handle(pipelineState: state)
            if !calibrationCoordinator.isRunning {
                lastStatusMessage = "カメラが停止または切り替わったためキャリブレーションを中止しました"
            }
        }
        if validationCoordinator.isRunning {
            validationCoordinator.handle(pipelineState: state)
            if !validationCoordinator.isRunning {
                lastStatusMessage = "カメラが停止または切り替わったためズレ測定を中止しました"
            }
        }

        switch state {
        case .running(let camera):
            refreshDisplays()
            if activeRecord?.key.cameraID != camera.id {
                loadSavedCalibration(for: camera.id)
            }
            if activity == .idle {
                lastStatusMessage = activeRecord != nil
                    ? "リアルタイム視線推定中"
                    : "未キャリブレーション（合わせ直しを実行してください）"
            }
        case .pausedByUser:
            gazeEstimator.resetFilter()
            lastStatusMessage = "一時停止中"
        case .suspended:
            gazeEstimator.resetFilter()
            lastStatusMessage = "スリープ／画面ロックにより停止中"
        case .unauthorized:
            gazeEstimator.resetFilter()
            lastStatusMessage = "カメラ権限が許可されていません"
        case .noCamera:
            gazeEstimator.resetFilter()
            lastStatusMessage = "カメラが見つかりません"
        case .failed(let message):
            gazeEstimator.resetFilter()
            lastStatusMessage = "カメラエラー: \(message)"
        case .stopped:
            gazeEstimator.resetFilter()
            lastStatusMessage = "停止中"
        }

        syncOverlayPresentation()
        notifySnapshot()
    }

    private func handleTrackingStateChange(_ trackingState: FaceTrackingState) {
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.ingest(trackingState: trackingState)
            return
        }
        if validationCoordinator.isRunning {
            validationCoordinator.ingest(trackingState: trackingState)
            return
        }
        guard pipeline.pipelineState.isRunning, isOverlayEnabled else { return }
        ensureOverlayPresented()

        guard activeRecord != nil, gazeEstimator.model != nil else {
            gazeOverlay.render(state: .uncalibrated)
            return
        }

        let effectiveMode = gazeEstimator.model?.mode ?? selectedModelMode
        if let output = gazeEstimator.process(trackingState) {
            let radius = GazeOverlayLayout.guideRadius(
                for: output.smoothedPoint,
                in: currentDisplays,
                validationErrorMargin: activeRecord?.metadata.recommendedSearchErrorMargin(for: effectiveMode)
            )
            gazeOverlay.render(
                state: .tracking(
                    point: output.smoothedPoint,
                    guideRadius: radius,
                    mode: effectiveMode
                )
            )
        } else {
            gazeOverlay.render(state: .noFace(mode: effectiveMode))
        }
    }

    private func beginCalibration(with camera: CameraDeviceInfo) {
        gazeOverlay.dismiss()
        gazeEstimator.resetFilter()
        lastStatusMessage = "キャリブレーション中（\(camera.localizedName)）"
        calibrationCoordinator.start(cameraID: camera.id)
        notifySnapshot()
    }

    private func beginPendingActionIfPossible(_ action: PendingAction, preparingMessage: String) {
        switch pipeline.pipelineState {
        case .running(let camera):
            switch action {
            case .calibration:
                beginCalibration(with: camera)
            case .validation:
                beginValidation(for: camera.id)
            }
        case .pausedByUser:
            pendingAction = action
            lastStatusMessage = preparingMessage
            notifySnapshot()
            pipeline.resume()
        case .stopped:
            pendingAction = action
            lastStatusMessage = preparingMessage
            notifySnapshot()
            Task { [weak self] in
                await self?.pipeline.startWithPermissionRequest()
            }
        case .unauthorized:
            pipeline.refreshAuthorizationStatus()
            if pipeline.pipelineState.activeCamera != nil {
                beginPendingActionIfPossible(action, preparingMessage: preparingMessage)
                return
            }
            pendingAction = nil
            lastStatusMessage = "カメラ権限が許可されていません"
            notifySnapshot()
        case .noCamera:
            pendingAction = nil
            lastStatusMessage = "利用可能なカメラが見つかりません"
            notifySnapshot()
        case .suspended:
            pendingAction = nil
            lastStatusMessage = "スリープまたは画面ロック中のため開始できません"
            notifySnapshot()
        case .failed(let message):
            pendingAction = nil
            lastStatusMessage = "カメラ起動エラー: \(message)"
            notifySnapshot()
        }
    }

    private func beginValidation(for cameraID: CameraIdentifier) {
        refreshDisplays()
        if activeRecord?.key.cameraID != cameraID {
            loadSavedCalibration(for: cameraID)
        }
        guard let record = activeRecord else {
            lastStatusMessage = "現在の構成に一致するキャリブレーションがありません"
            syncOverlayPresentation()
            notifySnapshot()
            return
        }

        gazeOverlay.dismiss()
        gazeEstimator.resetFilter()
        lastStatusMessage = "検証点ズレ測定中…"
        validationCoordinator.start(record: record)
        notifySnapshot()
    }

    private func handleCalibrationCompletion(_ outcome: CalibrationSessionOutcome) {
        switch outcome {
        case .completed(let result):
            refreshDisplays()
            applyLoadedRecord(
                result.savedRecord,
                headOnly: result.models.headOnly,
                headAndPupil: result.models.headAndPupil
            )
            let collected = result.collection.collectedCount
            let total = result.collection.totalTargetCount
            if autoValidateAfterCalibration, pipeline.pipelineState.isRunning {
                lastStatusMessage = "キャリブレーション完了（\(collected)/\(total)点）・続けてズレ測定を開始します"
                notifySnapshot()
                validationCoordinator.start(record: result.savedRecord)
                notifySnapshot()
                return
            }
            lastStatusMessage = "キャリブレーション完了（\(collected)/\(total)点・モデル保存済み）"
        case .cancelled:
            lastStatusMessage = "キャリブレーションをキャンセルしました"
        case .failed(let error):
            switch error {
            case .noDisplays:
                lastStatusMessage = "失敗: 有効なディスプレイが見つかりません"
            case .displayQueryFailed(let detail):
                lastStatusMessage = "失敗: ディスプレイ取得エラー（\(detail)）"
            case .insufficientSamples(let required, let actual):
                lastStatusMessage = "失敗: 有効サンプル不足（\(actual)/\(required)点）"
            case .trainingFailed:
                lastStatusMessage = "失敗: モデルの学習に失敗しました"
            case .persistenceFailed:
                lastStatusMessage = "失敗: モデルの保存に失敗しました"
            }
        }

        syncOverlayPresentation()
        notifySnapshot()
    }

    private func handleValidationCompletion(_ outcome: ValidationSessionOutcome) {
        switch outcome {
        case .completed(let result):
            refreshDisplays()
            applyLoadedRecord(result.updatedRecord)
            lastValidationReport = result.report
            let preferred = result.report.preferredSummary
            let medianText = String(format: "%.0fpt", preferred.metrics.medianError)
            let p90Text = String(format: "%.0fpt", preferred.metrics.p90Error)
            if result.report.recommendedRecalibration {
                lastStatusMessage = "ズレ測定完了（中央値 \(medianText) / p90 \(p90Text)・合わせ直し推奨）"
            } else {
                lastStatusMessage = "ズレ測定完了（中央値 \(medianText) / p90 \(p90Text)・目安達成）"
            }
            syncOverlayPresentation()
            notifySnapshot()
            onValidationReport?(result.report)
            return
        case .cancelled:
            lastStatusMessage = "ズレ測定をキャンセルしました"
        case .failed(let error):
            switch error {
            case .noDisplays:
                lastStatusMessage = "ズレ測定失敗: 有効なディスプレイが見つかりません"
            case .displayQueryFailed(let detail):
                lastStatusMessage = "ズレ測定失敗: ディスプレイ取得エラー（\(detail)）"
            case .displayConfigurationMismatch:
                lastStatusMessage = "ズレ測定失敗: 画面構成が変わっています（合わせ直しが必要です）"
            case .missingHeadOnlyModel, .invalidStoredModels:
                lastStatusMessage = "ズレ測定失敗: 保存済みモデルを読み込めませんでした"
            case .insufficientSamples:
                lastStatusMessage = "ズレ測定失敗: 有効な検証サンプルが不足しています"
            case .evaluationFailed:
                lastStatusMessage = "ズレ測定失敗: 誤差の評価に失敗しました"
            case .persistenceFailed:
                lastStatusMessage = "ズレ測定失敗: 測定結果の保存に失敗しました"
            }
        }

        syncOverlayPresentation()
        notifySnapshot()
    }

    // MARK: - Calibration Loading & Overlay Synchronization

    private func refreshDisplays() {
        if let queried = try? displayProvider.currentDisplays() {
            currentDisplays = CalibrationPointGenerator.orderedDisplays(from: queried)
        }
    }

    private func loadSavedCalibration(for cameraID: CameraIdentifier) {
        guard !currentDisplays.isEmpty else {
            clearLoadedModels()
            return
        }
        do {
            let lookup = try store.load(cameraID: cameraID, displays: currentDisplays)
            switch lookup {
            case .calibrated(let record):
                applyLoadedRecord(record)
            case .uncalibrated:
                clearLoadedModels()
            }
        } catch {
            clearLoadedModels()
        }
    }

    private func applyLoadedRecord(
        _ record: CalibrationRecord,
        headOnly: GazeEstimationModel? = nil,
        headAndPupil: GazeEstimationModel? = nil
    ) {
        let resolvedHeadOnly: GazeEstimationModel?
        let resolvedHeadAndPupil: GazeEstimationModel?
        if let headOnly {
            resolvedHeadOnly = headOnly
            resolvedHeadAndPupil = headAndPupil
        } else {
            let primary = try? record.makeModel()
            resolvedHeadOnly = try? record.makeHeadOnlyModel()
            resolvedHeadAndPupil = primary?.mode == .headAndPupil ? primary : nil
        }

        activeRecord = record
        headOnlyModel = resolvedHeadOnly
        headAndPupilModel = resolvedHeadAndPupil
        applyActiveModelToEstimator()
    }

    private func clearLoadedModels() {
        activeRecord = nil
        headOnlyModel = nil
        headAndPupilModel = nil
        gazeEstimator.setModel(nil)
    }

    private func applyActiveModelToEstimator() {
        switch selectedModelMode {
        case .headAndPupil:
            if let headAndPupilModel {
                gazeEstimator.setModel(headAndPupilModel)
            } else if let headOnlyModel {
                gazeEstimator.setModel(headOnlyModel)
            } else {
                gazeEstimator.setModel(nil)
            }
        case .headOnly:
            if let headOnlyModel {
                gazeEstimator.setModel(headOnlyModel)
            } else if let headAndPupilModel {
                gazeEstimator.setModel(headAndPupilModel)
            } else {
                gazeEstimator.setModel(nil)
            }
        }
    }

    private func syncOverlayPresentation() {
        guard isOverlayEnabled,
              activity == .idle,
              pipeline.pipelineState.isRunning,
              !currentDisplays.isEmpty else {
            if gazeOverlay.isPresented {
                gazeOverlay.render(state: .hidden)
                gazeOverlay.dismiss()
            }
            return
        }

        ensureOverlayPresented()
        refreshOverlayForCurrentTrackingState()
    }

    private func ensureOverlayPresented() {
        guard !gazeOverlay.isPresented, !currentDisplays.isEmpty else { return }
        gazeOverlay.present(displays: currentDisplays)
    }

    private func refreshOverlayForCurrentTrackingState() {
        guard gazeOverlay.isPresented else { return }
        guard activeRecord != nil, let activeModel = gazeEstimator.model else {
            gazeOverlay.render(state: .uncalibrated)
            return
        }
        if let point = gazeEstimator.lastSmoothedPoint {
            let radius = GazeOverlayLayout.guideRadius(
                for: point,
                in: currentDisplays,
                validationErrorMargin: activeRecord?.metadata.recommendedSearchErrorMargin(for: activeModel.mode)
            )
            gazeOverlay.render(
                state: .tracking(point: point, guideRadius: radius, mode: activeModel.mode)
            )
        } else {
            gazeOverlay.render(state: .noFace(mode: activeModel.mode))
        }
    }

    private func notifySnapshot() {
        onSnapshotChange?(snapshot)
    }
}
