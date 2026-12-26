import Foundation

/// キャリブレーションのサンプル収集ステートマシン設定。
public struct CalibrationCollectionConfiguration: Hashable, Codable, Sendable {
    /// 点表示直後の視線移動時間（サッカード待ち: 0.4〜0.6 秒目安）。
    public static let defaultSaccadeWaitDuration: TimeInterval = 0.5
    /// 1 点あたりのタイムアウト（3〜5 秒目安）。自動進行が詰まるのを防ぐ。
    public static let defaultPointTimeout: TimeInterval = 4.0
    /// 安定状態で収集する規定フレーム数（15fps 想定で約 0.53 秒、サッカード待ちと合わせ 1 点約 1.0 秒・1 画面約 10 秒）。
    public static let defaultRequiredStableSamples: Int = 8
    /// 有効サンプルとして採用する顔検出信頼度の下限。
    public static let defaultMinimumConfidence: Double = 0.5
    /// 安定ウィンドウ内で許容する頭角度（yaw/pitch/roll、ラジアン）の最大変動幅。
    public static let defaultMaxHeadAngleVariation: Double = 0.035
    /// 安定ウィンドウ内で許容する顔中心位置（正規化座標）の最大変動幅。
    public static let defaultMaxFacePositionVariation: Double = 0.025
    /// 安定ウィンドウ内で許容する顔サイズ（正規化座標）の最大変動幅。
    public static let defaultMaxFaceSizeVariation: Double = 0.025
    /// 安定ウィンドウ内で許容する瞳相対位置（目ボックス基準）の最大変動幅。
    public static let defaultMaxPupilPositionVariation: Double = 0.08

    public let saccadeWaitDuration: TimeInterval
    public let pointTimeout: TimeInterval
    public let requiredStableSamples: Int
    public let minimumConfidence: Double
    public let maxHeadAngleVariation: Double
    public let maxFacePositionVariation: Double
    public let maxFaceSizeVariation: Double
    public let maxPupilPositionVariation: Double
    /// 追加のまばたき EAR 閾値。`nil` の場合は `sample.quality.isLikelyBlinking` のみを使う。
    public let blinkEARThreshold: Double?

    public init(
        saccadeWaitDuration: TimeInterval = defaultSaccadeWaitDuration,
        pointTimeout: TimeInterval = defaultPointTimeout,
        requiredStableSamples: Int = defaultRequiredStableSamples,
        minimumConfidence: Double = defaultMinimumConfidence,
        maxHeadAngleVariation: Double = defaultMaxHeadAngleVariation,
        maxFacePositionVariation: Double = defaultMaxFacePositionVariation,
        maxFaceSizeVariation: Double = defaultMaxFaceSizeVariation,
        maxPupilPositionVariation: Double = defaultMaxPupilPositionVariation,
        blinkEARThreshold: Double? = nil
    ) {
        let sanitizedSaccade = saccadeWaitDuration.isFinite ? max(0, saccadeWaitDuration) : Self.defaultSaccadeWaitDuration
        let sanitizedTimeout = pointTimeout.isFinite ? max(sanitizedSaccade, pointTimeout) : max(sanitizedSaccade, Self.defaultPointTimeout)

        self.saccadeWaitDuration = sanitizedSaccade
        self.pointTimeout = sanitizedTimeout
        self.requiredStableSamples = max(1, requiredStableSamples)
        self.minimumConfidence = minimumConfidence.isFinite ? min(max(minimumConfidence, 0), 1) : Self.defaultMinimumConfidence
        self.maxHeadAngleVariation = maxHeadAngleVariation.isFinite && maxHeadAngleVariation > 0
            ? maxHeadAngleVariation
            : Self.defaultMaxHeadAngleVariation
        self.maxFacePositionVariation = maxFacePositionVariation.isFinite && maxFacePositionVariation > 0
            ? maxFacePositionVariation
            : Self.defaultMaxFacePositionVariation
        self.maxFaceSizeVariation = maxFaceSizeVariation.isFinite && maxFaceSizeVariation > 0
            ? maxFaceSizeVariation
            : Self.defaultMaxFaceSizeVariation
        self.maxPupilPositionVariation = maxPupilPositionVariation.isFinite && maxPupilPositionVariation > 0
            ? maxPupilPositionVariation
            : Self.defaultMaxPupilPositionVariation
        if let blinkEARThreshold, blinkEARThreshold.isFinite, blinkEARThreshold > 0 {
            self.blinkEARThreshold = blinkEARThreshold
        } else {
            self.blinkEARThreshold = nil
        }
    }
}

/// 現在提示中の 1 点における収集フェーズ。
public enum CalibrationPointPhase: Hashable, Sendable {
    /// 点表示直後のサッカード待ち期間（この間のフレームは破棄される）。`progress` は `0.0...1.0`。
    case waitingSaccade(progress: Double)
    /// 特徴量の安定を検知しながら規定フレーム数を収集中。
    case collecting(
        collectedFrames: Int,
        requiredFrames: Int,
        isFaceDetected: Bool,
        isBlinking: Bool
    )
}

/// 1 点がサンプル収集をスキップされた理由。
public enum CalibrationSkipReason: Hashable, Sendable {
    case timeoutWithoutValidSamples
    case manualConfirmWithoutValidSamples
}

/// 1 点の確定方法。
public enum CalibrationPointResolution: Hashable, Sendable {
    /// 特徴量安定検知により規定フレーム数を収集して自動確定した。
    case autoStable(frameCount: Int)
    /// ユーザーの手動確定（`Space`）により確定した。
    case manualConfirmed(frameCount: Int)
    /// 点ごとのタイムアウト到達時に、収集済み有効フレームのロバスト代表値で確定した。
    case timedOutFallback(frameCount: Int)
    /// 有効フレームを 1 件も得られずにスキップした。
    case skipped(CalibrationSkipReason)
}

/// 1 つの注視点に対する収集結果。
public struct CalibrationPointOutcome: Hashable, Sendable {
    public let target: CalibrationTargetPoint
    public let sample: GazeCalibrationSample?
    public let resolution: CalibrationPointResolution

    public init(
        target: CalibrationTargetPoint,
        sample: GazeCalibrationSample?,
        resolution: CalibrationPointResolution
    ) {
        self.target = target
        self.sample = sample
        self.resolution = resolution
    }
}

/// 全ディスプレイ分のキャリブレーション収集結果。
public struct CalibrationCollectionResult: Hashable, Sendable {
    public let outcomes: [CalibrationPointOutcome]

    public init(outcomes: [CalibrationPointOutcome]) {
        self.outcomes = outcomes
    }

    public var collectedSamples: [GazeCalibrationSample] {
        outcomes.compactMap(\.sample)
    }

    public var totalTargetCount: Int { outcomes.count }
    public var collectedCount: Int { collectedSamples.count }
    public var skippedCount: Int { outcomes.count - collectedCount }
}

/// キャリブレーション収集ステートマシンの全体状態。
public enum CalibrationSessionState: Hashable, Sendable {
    case idle
    case active(target: CalibrationTargetPoint, phase: CalibrationPointPhase)
    case completed(CalibrationCollectionResult)
    case cancelled
}

/// ステートマシンの 1 ステップ更新結果。
public struct CalibrationCollectionUpdate: Hashable, Sendable {
    public let state: CalibrationSessionState
    /// この更新で確定した点があれば返す。
    public let finalizedPoint: CalibrationPointOutcome?

    public init(
        state: CalibrationSessionState,
        finalizedPoint: CalibrationPointOutcome? = nil
    ) {
        self.state = state
        self.finalizedPoint = finalizedPoint
    }
}

/// 複数フレームの `FaceFeatureSample` から外れ値を除き、各特徴量の中央値でロバスト代表サンプルを作る純粋計算。
public enum CalibrationSampleAggregator {
    /// MAD（中央絶対偏差）による外れ値除去を行ったうえで、各特徴量の中央値代表サンプルを生成する。
    public static func aggregate(
        samples: [FaceFeatureSample],
        configuration: CalibrationCollectionConfiguration,
        applyOutlierFilter: Bool
    ) -> (sample: FaceFeatureSample, usedFrameCount: Int)? {
        guard !samples.isEmpty else { return nil }

        let retained: [FaceFeatureSample]
        if applyOutlierFilter && samples.count >= 3 {
            let filtered = filterOutliers(samples: samples, configuration: configuration)
            retained = filtered.isEmpty ? samples : filtered
        } else {
            retained = samples
        }

        guard let representative = medianSample(from: retained) else { return nil }
        return (representative, retained.count)
    }

    /// MAD ベースで顕著なブレ・外れ値フレームを除外する。
    static func filterOutliers(
        samples: [FaceFeatureSample],
        configuration: CalibrationCollectionConfiguration
    ) -> [FaceFeatureSample] {
        let yaws = samples.compactMap(\.headPose.yaw)
        let pitches = samples.compactMap(\.headPose.pitch)
        let rolls = samples.compactMap(\.headPose.roll)
        guard yaws.count == samples.count,
              pitches.count == samples.count,
              rolls.count == samples.count else {
            return samples
        }

        let centerXs = samples.map(\.faceCenter.x)
        let centerYs = samples.map(\.faceCenter.y)
        let widths = samples.map(\.faceSize.width)
        let heights = samples.map(\.faceSize.height)

        let yawBound = robustTolerance(values: yaws, minimumTolerance: configuration.maxHeadAngleVariation)
        let pitchBound = robustTolerance(values: pitches, minimumTolerance: configuration.maxHeadAngleVariation)
        let rollBound = robustTolerance(values: rolls, minimumTolerance: configuration.maxHeadAngleVariation)
        let centerXBound = robustTolerance(values: centerXs, minimumTolerance: configuration.maxFacePositionVariation)
        let centerYBound = robustTolerance(values: centerYs, minimumTolerance: configuration.maxFacePositionVariation)
        let widthBound = robustTolerance(values: widths, minimumTolerance: configuration.maxFaceSizeVariation)
        let heightBound = robustTolerance(values: heights, minimumTolerance: configuration.maxFaceSizeVariation)

        let pupils = samples.compactMap(binocularPupil(from:))
        let pupilXBound: (median: Double, tolerance: Double)?
        let pupilYBound: (median: Double, tolerance: Double)?
        if pupils.count >= 3 {
            pupilXBound = robustTolerance(
                values: pupils.map(\.x),
                minimumTolerance: configuration.maxPupilPositionVariation
            )
            pupilYBound = robustTolerance(
                values: pupils.map(\.y),
                minimumTolerance: configuration.maxPupilPositionVariation
            )
        } else {
            pupilXBound = nil
            pupilYBound = nil
        }

        return samples.filter { sample in
            guard let yaw = sample.headPose.yaw,
                  let pitch = sample.headPose.pitch,
                  let roll = sample.headPose.roll else {
                return false
            }
            guard abs(yaw - yawBound.median) <= yawBound.tolerance,
                  abs(pitch - pitchBound.median) <= pitchBound.tolerance,
                  abs(roll - rollBound.median) <= rollBound.tolerance,
                  abs(sample.faceCenter.x - centerXBound.median) <= centerXBound.tolerance,
                  abs(sample.faceCenter.y - centerYBound.median) <= centerYBound.tolerance,
                  abs(sample.faceSize.width - widthBound.median) <= widthBound.tolerance,
                  abs(sample.faceSize.height - heightBound.median) <= heightBound.tolerance else {
                return false
            }

            if let pupilXBound, let pupilYBound, let pupil = binocularPupil(from: sample) {
                guard abs(pupil.x - pupilXBound.median) <= pupilXBound.tolerance,
                      abs(pupil.y - pupilYBound.median) <= pupilYBound.tolerance else {
                    return false
                }
            }
            return true
        }
    }

    static func medianSample(from samples: [FaceFeatureSample]) -> FaceFeatureSample? {
        guard !samples.isEmpty else { return nil }

        let yaws = samples.compactMap(\.headPose.yaw)
        let pitches = samples.compactMap(\.headPose.pitch)
        let rolls = samples.compactMap(\.headPose.roll)
        guard let medianYaw = median(yaws),
              let medianPitch = median(pitches),
              let medianRoll = median(rolls) else {
            return nil
        }

        guard let medianTimestamp = median(samples.map(\.timestamp)),
              let medianConfidence = median(samples.map(\.confidence)),
              let medianCenterX = median(samples.map(\.faceCenter.x)),
              let medianCenterY = median(samples.map(\.faceCenter.y)),
              let medianWidth = median(samples.map(\.faceSize.width)),
              let medianHeight = median(samples.map(\.faceSize.height)) else {
            return nil
        }

        let headPose = HeadPose(yaw: medianYaw, pitch: medianPitch, roll: medianRoll)
        let boundingBox = NormalizedRect(
            x: medianCenterX - medianWidth / 2.0,
            y: medianCenterY - medianHeight / 2.0,
            width: medianWidth,
            height: medianHeight
        )

        let leftEye = medianEyeFeature(samples.compactMap(\.leftEye))
        let rightEye = medianEyeFeature(samples.compactMap(\.rightEye))

        let leftEAR = leftEye?.aspectRatio
        let rightEAR = rightEye?.aspectRatio
        let averageEAR: Double?
        switch (leftEAR, rightEAR) {
        case let (l?, r?):
            averageEAR = (l + r) / 2.0
        case let (l?, nil):
            averageEAR = l
        case let (nil, r?):
            averageEAR = r
        case (nil, nil):
            averageEAR = nil
        }

        let quality = FaceFeatureQuality(
            leftEyeAspectRatio: leftEAR,
            rightEyeAspectRatio: rightEAR,
            averageEyeAspectRatio: averageEAR,
            hasLeftPupil: leftEye?.isPupilDetected ?? false,
            hasRightPupil: rightEye?.isPupilDetected ?? false,
            isLikelyBlinking: false,
            hasCompleteHeadPose: headPose.isComplete
        )

        return FaceFeatureSample(
            timestamp: medianTimestamp,
            confidence: medianConfidence,
            headPose: headPose,
            boundingBox: boundingBox,
            leftEye: leftEye,
            rightEye: rightEye,
            quality: quality
        )
    }

    static func binocularPupil(from sample: FaceFeatureSample) -> NormalizedPoint? {
        let left = sanitize(sample.leftEye?.pupilRelativePosition)
        let right = sanitize(sample.rightEye?.pupilRelativePosition)
        switch (left, right) {
        case let (l?, r?):
            return NormalizedPoint(x: (l.x + r.x) / 2.0, y: (l.y + r.y) / 2.0)
        case let (l?, nil):
            return l
        case let (nil, r?):
            return r
        case (nil, nil):
            return nil
        }
    }

    static func median(_ values: [Double]) -> Double? {
        let finite = values.filter(\.isFinite)
        guard !finite.isEmpty else { return nil }
        let sorted = finite.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }

    private static func medianEyeFeature(_ features: [EyeFeature]) -> EyeFeature? {
        guard !features.isEmpty else { return nil }
        let pupils = features.compactMap { sanitize($0.pupilRelativePosition) }
        let pupil: NormalizedPoint?
        if let px = median(pupils.map(\.x)), let py = median(pupils.map(\.y)) {
            pupil = NormalizedPoint(x: px, y: py)
        } else {
            pupil = nil
        }

        let ears = features.compactMap(\.aspectRatio).filter(\.isFinite)
        let ear = median(ears)

        if pupil == nil && ear == nil {
            return nil
        }
        return EyeFeature(pupilRelativePosition: pupil, aspectRatio: ear)
    }

    private static func robustTolerance(
        values: [Double],
        minimumTolerance: Double
    ) -> (median: Double, tolerance: Double) {
        guard let med = median(values) else {
            return (0, minimumTolerance)
        }
        let deviations = values.map { abs($0 - med) }
        let mad = median(deviations) ?? 0
        // 正規分布で MAD * 1.4826 ≒ σ。3.5σ を外れ値基準とし、下限は安定閾値で保護する。
        let scaled = 3.5 * 1.4826 * mad
        return (med, max(scaled, minimumTolerance))
    }

    private static func sanitize(_ point: NormalizedPoint?) -> NormalizedPoint? {
        guard let point, point.x.isFinite, point.y.isFinite else { return nil }
        return point
    }
}

/// 9 点キャリブレーションのサンプル収集を管理する純粋なステートマシン。
///
/// 視線推定モデルには依存せず（循環依存なし）、顔・頭・瞳の特徴量変動が閾値以下に
/// 安定した状態でのみサンプルを自動収集する。サッカード待ち破棄・まばたき/未検出/ブレ除外・
/// 中央値算出・タイムアウト・手動確定（`Space`）・全体キャンセル（`Esc`）を提供する。
public struct CalibrationCollectionStateMachine: Sendable {
    public let targets: [CalibrationTargetPoint]
    public let configuration: CalibrationCollectionConfiguration
    public private(set) var state: CalibrationSessionState = .idle
    public private(set) var outcomes: [CalibrationPointOutcome] = []

    private var currentIndex: Int = 0
    private var pointStartedAt: TimeInterval = 0
    private var stableWindow: [FaceFeatureSample] = []
    private var postSaccadeValidSamples: [FaceFeatureSample] = []
    private var pendingDivergentSample: FaceFeatureSample?
    private var lastValidSaccadeSample: FaceFeatureSample?
    private var lastFaceDetected: Bool = false
    private var lastBlinking: Bool = false

    public init(
        targets: [CalibrationTargetPoint],
        configuration: CalibrationCollectionConfiguration = CalibrationCollectionConfiguration()
    ) {
        self.targets = targets
        self.configuration = configuration
    }

    /// 収集セッションを開始する。
    @discardableResult
    public mutating func start(at timestamp: TimeInterval) -> CalibrationCollectionUpdate {
        guard timestamp.isFinite else {
            return CalibrationCollectionUpdate(state: state)
        }
        outcomes.removeAll(keepingCapacity: true)
        currentIndex = 0
        clearPointBuffers()

        guard let firstTarget = targets.first else {
            state = .completed(CalibrationCollectionResult(outcomes: []))
            return CalibrationCollectionUpdate(state: state)
        }

        pointStartedAt = timestamp
        state = .active(target: firstTarget, phase: initialPhaseForNewPoint())
        return CalibrationCollectionUpdate(state: state)
    }

    /// カメラから得られた 1 フレームの顔特徴量（未検出時は `nil`）を入力する。
    @discardableResult
    public mutating func ingest(
        sample: FaceFeatureSample?,
        at timestamp: TimeInterval
    ) -> CalibrationCollectionUpdate {
        guard case .active(let target, _) = state, timestamp.isFinite else {
            return CalibrationCollectionUpdate(state: state)
        }
        // 点切替より古いフレーム（処理遅延で遅れて届いた前点のフレーム）は破棄する。
        guard timestamp >= pointStartedAt else {
            return CalibrationCollectionUpdate(state: state)
        }

        let elapsed = timestamp - pointStartedAt
        if elapsed >= configuration.pointTimeout {
            return finalizeByTimeout(target: target, at: timestamp)
        }

        if elapsed < configuration.saccadeWaitDuration {
            // サッカード待ち期間のフレームは自動収集・タイムアウト用バッファには一切入れない。
            if let sample, isValidForCollection(sample) {
                lastValidSaccadeSample = sample
            }
            let progress = configuration.saccadeWaitDuration > 0
                ? min(max(elapsed / configuration.saccadeWaitDuration, 0), 1)
                : 1.0
            state = .active(target: target, phase: .waitingSaccade(progress: progress))
            return CalibrationCollectionUpdate(state: state)
        }

        // サッカード待ち完了後の評価・収集フェーズ。
        guard let sample else {
            lastFaceDetected = false
            lastBlinking = false
            state = .active(
                target: target,
                phase: .collecting(
                    collectedFrames: stableWindow.count,
                    requiredFrames: configuration.requiredStableSamples,
                    isFaceDetected: false,
                    isBlinking: false
                )
            )
            return CalibrationCollectionUpdate(state: state)
        }

        if isBlinking(sample) {
            lastFaceDetected = true
            lastBlinking = true
            state = .active(
                target: target,
                phase: .collecting(
                    collectedFrames: stableWindow.count,
                    requiredFrames: configuration.requiredStableSamples,
                    isFaceDetected: true,
                    isBlinking: true
                )
            )
            return CalibrationCollectionUpdate(state: state)
        }

        lastFaceDetected = true
        lastBlinking = false

        guard isValidForCollection(sample) else {
            state = .active(
                target: target,
                phase: .collecting(
                    collectedFrames: stableWindow.count,
                    requiredFrames: configuration.requiredStableSamples,
                    isFaceDetected: true,
                    isBlinking: false
                )
            )
            return CalibrationCollectionUpdate(state: state)
        }

        postSaccadeValidSamples.append(sample)
        updateStableWindow(with: sample)

        if stableWindow.count >= configuration.requiredStableSamples {
            return finalizeAutoStable(target: target, at: timestamp)
        }

        state = .active(
            target: target,
            phase: .collecting(
                collectedFrames: stableWindow.count,
                requiredFrames: configuration.requiredStableSamples,
                isFaceDetected: true,
                isBlinking: false
            )
        )
        return CalibrationCollectionUpdate(state: state)
    }

    /// 定期タイマーから呼び出し、カメラフレームが途絶えている間もサッカード進捗更新やタイムアウトを確実に進める。
    @discardableResult
    public mutating func tick(at timestamp: TimeInterval) -> CalibrationCollectionUpdate {
        guard case .active(let target, _) = state, timestamp.isFinite else {
            return CalibrationCollectionUpdate(state: state)
        }
        guard timestamp >= pointStartedAt else {
            return CalibrationCollectionUpdate(state: state)
        }

        let elapsed = timestamp - pointStartedAt
        if elapsed >= configuration.pointTimeout {
            return finalizeByTimeout(target: target, at: timestamp)
        }

        if elapsed < configuration.saccadeWaitDuration {
            let progress = configuration.saccadeWaitDuration > 0
                ? min(max(elapsed / configuration.saccadeWaitDuration, 0), 1)
                : 1.0
            state = .active(target: target, phase: .waitingSaccade(progress: progress))
        } else {
            state = .active(
                target: target,
                phase: .collecting(
                    collectedFrames: stableWindow.count,
                    requiredFrames: configuration.requiredStableSamples,
                    isFaceDetected: lastFaceDetected,
                    isBlinking: lastBlinking
                )
            )
        }
        return CalibrationCollectionUpdate(state: state)
    }

    /// ユーザー操作（`Space`）による現在の点の手動確定。
    @discardableResult
    public mutating func confirmCurrentPoint(at timestamp: TimeInterval) -> CalibrationCollectionUpdate {
        guard case .active(let target, _) = state, timestamp.isFinite else {
            return CalibrationCollectionUpdate(state: state)
        }

        let nextStart = max(timestamp, pointStartedAt)
        let candidateSamples: [FaceFeatureSample]
        let applyOutlierFilter: Bool

        if stableWindow.count >= 2 && stableWindow.count * 2 >= postSaccadeValidSamples.count {
            candidateSamples = stableWindow
            applyOutlierFilter = false
        } else if !postSaccadeValidSamples.isEmpty {
            candidateSamples = postSaccadeValidSamples
            applyOutlierFilter = true
        } else if let saccadeSample = lastValidSaccadeSample {
            candidateSamples = [saccadeSample]
            applyOutlierFilter = false
        } else {
            let outcome = CalibrationPointOutcome(
                target: target,
                sample: nil,
                resolution: .skipped(.manualConfirmWithoutValidSamples)
            )
            return advance(after: outcome, at: nextStart)
        }

        if let aggregated = CalibrationSampleAggregator.aggregate(
            samples: candidateSamples,
            configuration: configuration,
            applyOutlierFilter: applyOutlierFilter
        ) {
            let outcome = CalibrationPointOutcome(
                target: target,
                sample: GazeCalibrationSample(sample: aggregated.sample, target: target.point),
                resolution: .manualConfirmed(frameCount: aggregated.usedFrameCount)
            )
            return advance(after: outcome, at: nextStart)
        }

        let outcome = CalibrationPointOutcome(
            target: target,
            sample: nil,
            resolution: .skipped(.manualConfirmWithoutValidSamples)
        )
        return advance(after: outcome, at: nextStart)
    }

    /// ユーザー操作（`Esc`）によるキャリブレーション全体のキャンセル。
    @discardableResult
    public mutating func cancel() -> CalibrationCollectionUpdate {
        switch state {
        case .completed, .cancelled:
            return CalibrationCollectionUpdate(state: state)
        case .idle, .active:
            clearPointBuffers()
            state = .cancelled
            return CalibrationCollectionUpdate(state: state)
        }
    }

    // MARK: - Private

    private mutating func updateStableWindow(with sample: FaceFeatureSample) {
        if stableWindow.isEmpty {
            stableWindow = [sample]
            pendingDivergentSample = nil
            return
        }

        if Self.areMutuallyStable(stableWindow + [sample], configuration: configuration) {
            stableWindow.append(sample)
            pendingDivergentSample = nil
            return
        }

        if stableWindow.count == 1 {
            // サッカード直後の収束途中など 1 フレームしか溜まっていない場合は最新フレームへ追従する。
            stableWindow = [sample]
            pendingDivergentSample = nil
            return
        }

        // 既に 2 フレーム以上の安定クラスタがある場合、単発のブレ（外れ値スパイク）は 1 フレーム保留して除外する。
        if let divergent = pendingDivergentSample {
            if Self.areMutuallyStable([divergent, sample], configuration: configuration) {
                // 2 フレーム連続で新しい姿勢に一致したため、姿勢移行とみなして新しい安定クラスタへ切替える。
                stableWindow = [divergent, sample]
                pendingDivergentSample = nil
            } else {
                // 連続して不規則に動いているため安定クラスタをリセットする。
                stableWindow = [sample]
                pendingDivergentSample = nil
            }
        } else {
            pendingDivergentSample = sample
        }
    }

    private mutating func finalizeAutoStable(
        target: CalibrationTargetPoint,
        at timestamp: TimeInterval
    ) -> CalibrationCollectionUpdate {
        guard let aggregated = CalibrationSampleAggregator.aggregate(
            samples: stableWindow,
            configuration: configuration,
            applyOutlierFilter: false
        ) else {
            let outcome = CalibrationPointOutcome(
                target: target,
                sample: nil,
                resolution: .skipped(.timeoutWithoutValidSamples)
            )
            return advance(after: outcome, at: timestamp)
        }

        let outcome = CalibrationPointOutcome(
            target: target,
            sample: GazeCalibrationSample(sample: aggregated.sample, target: target.point),
            resolution: .autoStable(frameCount: aggregated.usedFrameCount)
        )
        return advance(after: outcome, at: timestamp)
    }

    private mutating func finalizeByTimeout(
        target: CalibrationTargetPoint,
        at timestamp: TimeInterval
    ) -> CalibrationCollectionUpdate {
        let candidateSamples: [FaceFeatureSample]
        let applyOutlierFilter: Bool

        if stableWindow.count >= 2 && stableWindow.count * 2 >= postSaccadeValidSamples.count {
            candidateSamples = stableWindow
            applyOutlierFilter = false
        } else if !postSaccadeValidSamples.isEmpty {
            candidateSamples = postSaccadeValidSamples
            applyOutlierFilter = true
        } else {
            let outcome = CalibrationPointOutcome(
                target: target,
                sample: nil,
                resolution: .skipped(.timeoutWithoutValidSamples)
            )
            return advance(after: outcome, at: timestamp)
        }

        if let aggregated = CalibrationSampleAggregator.aggregate(
            samples: candidateSamples,
            configuration: configuration,
            applyOutlierFilter: applyOutlierFilter
        ) {
            let outcome = CalibrationPointOutcome(
                target: target,
                sample: GazeCalibrationSample(sample: aggregated.sample, target: target.point),
                resolution: .timedOutFallback(frameCount: aggregated.usedFrameCount)
            )
            return advance(after: outcome, at: timestamp)
        }

        let outcome = CalibrationPointOutcome(
            target: target,
            sample: nil,
            resolution: .skipped(.timeoutWithoutValidSamples)
        )
        return advance(after: outcome, at: timestamp)
    }

    private mutating func advance(
        after outcome: CalibrationPointOutcome,
        at timestamp: TimeInterval
    ) -> CalibrationCollectionUpdate {
        outcomes.append(outcome)
        clearPointBuffers()

        let nextIndex = currentIndex + 1
        if nextIndex < targets.count {
            currentIndex = nextIndex
            pointStartedAt = max(timestamp, pointStartedAt)
            state = .active(target: targets[nextIndex], phase: initialPhaseForNewPoint())
        } else {
            state = .completed(CalibrationCollectionResult(outcomes: outcomes))
        }
        return CalibrationCollectionUpdate(state: state, finalizedPoint: outcome)
    }

    private func initialPhaseForNewPoint() -> CalibrationPointPhase {
        if configuration.saccadeWaitDuration > 0 {
            return .waitingSaccade(progress: 0)
        }
        return .collecting(
            collectedFrames: 0,
            requiredFrames: configuration.requiredStableSamples,
            isFaceDetected: false,
            isBlinking: false
        )
    }

    private mutating func clearPointBuffers() {
        stableWindow.removeAll(keepingCapacity: true)
        postSaccadeValidSamples.removeAll(keepingCapacity: true)
        pendingDivergentSample = nil
        lastValidSaccadeSample = nil
        lastFaceDetected = false
        lastBlinking = false
    }

    private func isBlinking(_ sample: FaceFeatureSample) -> Bool {
        if sample.quality.isLikelyBlinking {
            return true
        }
        if let threshold = configuration.blinkEARThreshold,
           let ear = sample.quality.averageEyeAspectRatio,
           ear.isFinite,
           ear < threshold {
            return true
        }
        return false
    }

    private func isValidForCollection(_ sample: FaceFeatureSample) -> Bool {
        guard sample.timestamp.isFinite,
              sample.confidence.isFinite,
              sample.confidence >= configuration.minimumConfidence,
              !isBlinking(sample),
              sample.headPose.isComplete else {
            return false
        }
        let box = sample.boundingBox
        return box.x.isFinite && box.y.isFinite
            && box.width.isFinite && box.height.isFinite
            && box.width > 0 && box.height > 0
    }

    /// 顔・頭・瞳の特徴量すべての変動幅が閾値以下に収まっているかを判定する。
    static func areMutuallyStable(
        _ samples: [FaceFeatureSample],
        configuration: CalibrationCollectionConfiguration
    ) -> Bool {
        guard samples.count > 1 else { return true }

        guard spread(samples.compactMap(\.headPose.yaw)) <= configuration.maxHeadAngleVariation,
              spread(samples.compactMap(\.headPose.pitch)) <= configuration.maxHeadAngleVariation,
              spread(samples.compactMap(\.headPose.roll)) <= configuration.maxHeadAngleVariation,
              spread(samples.map(\.faceCenter.x)) <= configuration.maxFacePositionVariation,
              spread(samples.map(\.faceCenter.y)) <= configuration.maxFacePositionVariation,
              spread(samples.map(\.faceSize.width)) <= configuration.maxFaceSizeVariation,
              spread(samples.map(\.faceSize.height)) <= configuration.maxFaceSizeVariation else {
            return false
        }

        let pupils = samples.compactMap(CalibrationSampleAggregator.binocularPupil(from:))
        if pupils.count >= 2 {
            guard spread(pupils.map(\.x)) <= configuration.maxPupilPositionVariation,
                  spread(pupils.map(\.y)) <= configuration.maxPupilPositionVariation else {
                return false
            }
        }

        return true
    }

    private static func spread(_ values: [Double]) -> Double {
        guard let minValue = values.min(), let maxValue = values.max() else {
            return .infinity
        }
        return maxValue - minValue
    }
}
