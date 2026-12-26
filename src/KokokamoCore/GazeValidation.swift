import Foundation

// MARK: - 検証点生成器

/// キャリブレーション 9 点とは異なる位置に検証点（デフォルト各画面 5 点）を配置する生成器。
public enum ValidationPointGenerator {
    /// 画面内の正規化座標 `[0, 1] × [0, 1]`（左上原点）。
    public struct NormalizedTarget: Hashable, Codable, Sendable {
        public let x: Double
        public let y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// キャリブレーション 3×3（端 9%, 中央 50%, 反対端 91%）のいずれとも 20% 以上離れた 5 点。
    public static let defaultNormalizedPositions: [NormalizedTarget] = [
        NormalizedTarget(x: 0.25, y: 0.25),
        NormalizedTarget(x: 0.75, y: 0.25),
        NormalizedTarget(x: 0.50, y: 0.30),
        NormalizedTarget(x: 0.75, y: 0.75),
        NormalizedTarget(x: 0.25, y: 0.75),
    ]

    public static var pointsPerDisplay: Int {
        defaultNormalizedPositions.count
    }

    /// 全ディスプレイに対する検証点列を生成する。
    public static func generate(
        for displays: [DisplayInfo],
        normalizedPositions: [NormalizedTarget] = defaultNormalizedPositions
    ) -> [CalibrationTargetPoint] {
        let validDisplays = CalibrationPointGenerator.orderedDisplays(from: displays)
        let sanitizedPositions = normalizedPositions.filter {
            $0.x.isFinite && $0.y.isFinite && $0.x > 0 && $0.x < 1 && $0.y > 0 && $0.y < 1
        }
        guard !validDisplays.isEmpty, !sanitizedPositions.isEmpty else { return [] }

        let displayCount = validDisplays.count
        let perDisplay = sanitizedPositions.count
        let totalPoints = displayCount * perDisplay

        var targets: [CalibrationTargetPoint] = []
        targets.reserveCapacity(totalPoints)

        for (displayIndex, display) in validDisplays.enumerated() {
            let frame = display.frame
            for (pointIndex, norm) in sanitizedPositions.enumerated() {
                let overallIndex = displayIndex * perDisplay + pointIndex
                let quartzPoint = QuartzPoint(
                    x: frame.minX + frame.width * norm.x,
                    y: frame.minY + frame.height * norm.y
                )
                // 下段の検証点では HUD を上側へ逃がせるよう gridPosition の行を設定する。
                let row = norm.y >= 0.55 ? 2 : (norm.y <= 0.45 ? 0 : 1)
                let col = norm.x >= 0.60 ? 2 : (norm.x <= 0.40 ? 0 : 1)
                targets.append(
                    CalibrationTargetPoint(
                        displayUUID: display.uuid,
                        displayIndex: displayIndex,
                        displayCount: displayCount,
                        pointIndexInDisplay: pointIndex,
                        pointsPerDisplay: perDisplay,
                        overallIndex: overallIndex,
                        totalPoints: totalPoints,
                        gridPosition: CalibrationGridPosition(row: row, column: col),
                        point: quartzPoint
                    )
                )
            }
        }

        return targets
    }
}

// MARK: - Apple Vision 姿勢診断サマリー

/// 1 軸（yaw / pitch / roll）の取得率・変動レンジ・量子化/粗さに関する数値サマリー。
public struct VisionAxisDiagnostics: Hashable, Codable, Sendable {
    /// 観測した総フレーム数（顔検出フレーム数）。
    public let totalFrameCount: Int
    /// 有効値（非 nil・有限値）が得られたフレーム数。
    public let validCount: Int
    /// 有効取得率（0.0〜1.0）。
    public let validRate: Double
    /// 観測された最小値（ラジアン）。有効値なしなら nil。
    public let minValue: Double?
    /// 観測された最大値（ラジアン）。有効値なしなら nil。
    public let maxValue: Double?
    /// 変動レンジ `maxValue - minValue`（ラジアン）。有効値なしなら nil。
    public let range: Double?
    /// 観測されたユニーク値数（微小差 `1e-6` rad 以下を同一値とみなす）。
    public let uniqueValueCount: Int
    /// ユニーク値間の最小非ゼロ刻み幅（ラジアン）。ユニーク値が 2 未満なら nil。
    public let minimumNonZeroStep: Double?
    /// ユニーク値間の中央非ゼロ刻み幅（ラジアン）。ユニーク値が 2 未満なら nil。
    public let medianNonZeroStep: Double?
    /// 角度出力が粗く量子化されている可能性が高いか。
    public let isCoarselyQuantized: Bool

    public init(
        totalFrameCount: Int,
        validCount: Int,
        validRate: Double,
        minValue: Double?,
        maxValue: Double?,
        range: Double?,
        uniqueValueCount: Int,
        minimumNonZeroStep: Double?,
        medianNonZeroStep: Double?,
        isCoarselyQuantized: Bool
    ) {
        self.totalFrameCount = totalFrameCount
        self.validCount = validCount
        self.validRate = validRate
        self.minValue = minValue
        self.maxValue = maxValue
        self.range = range
        self.uniqueValueCount = uniqueValueCount
        self.minimumNonZeroStep = minimumNonZeroStep
        self.medianNonZeroStep = medianNonZeroStep
        self.isCoarselyQuantized = isCoarselyQuantized
    }

    /// 変動レンジ（度）。
    public var rangeDegrees: Double? {
        range.map { $0 * 180.0 / .pi }
    }

    /// 最小非ゼロ刻み幅（度）。
    public var minimumNonZeroStepDegrees: Double? {
        minimumNonZeroStep.map { $0 * 180.0 / .pi }
    }

    /// 中央非ゼロ刻み幅（度）。
    public var medianNonZeroStepDegrees: Double? {
        medianNonZeroStep.map { $0 * 180.0 / .pi }
    }
}

/// Apple Vision の `yaw` / `pitch` / `roll` および瞳検出の数値診断サマリー（生特徴量履歴は含まない）。
public struct VisionHeadPoseDiagnostics: Hashable, Codable, Sendable {
    public let totalFrameCount: Int
    public let completePoseFrameCount: Int
    public let completePoseRate: Double
    public let pupilDetectedFrameCount: Int
    public let pupilValidRate: Double
    public let yaw: VisionAxisDiagnostics
    public let pitch: VisionAxisDiagnostics
    public let roll: VisionAxisDiagnostics

    public init(
        totalFrameCount: Int,
        completePoseFrameCount: Int,
        completePoseRate: Double,
        pupilDetectedFrameCount: Int,
        pupilValidRate: Double,
        yaw: VisionAxisDiagnostics,
        pitch: VisionAxisDiagnostics,
        roll: VisionAxisDiagnostics
    ) {
        self.totalFrameCount = totalFrameCount
        self.completePoseFrameCount = completePoseFrameCount
        self.completePoseRate = completePoseRate
        self.pupilDetectedFrameCount = pupilDetectedFrameCount
        self.pupilValidRate = pupilValidRate
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
    }

    /// いずれかの軸で粗い量子化が疑われるか。
    public var hasCoarseQuantizationWarning: Bool {
        yaw.isCoarselyQuantized || pitch.isCoarselyQuantized || roll.isCoarselyQuantized
    }

    public static let empty = VisionHeadPoseDiagnosticsCollector().finalize()
}

/// 測定中のフレームから Apple Vision の `yaw` / `pitch` / `roll` 診断サマリーを集計するコレクタ。
public struct VisionHeadPoseDiagnosticsCollector: Sendable {
    /// 同一値とみなす許容差（ラジアン）。
    public static let defaultDeduplicationTolerance: Double = 1e-6
    /// 粗い量子化とみなす中央刻み幅しきい値（ラジアン、約 2.86°）。
    public static let defaultCoarseStepThreshold: Double = 0.05

    public let deduplicationTolerance: Double
    public let coarseStepThreshold: Double

    private var totalFrames: Int = 0
    private var completePoseFrames: Int = 0
    private var pupilDetectedFrames: Int = 0
    private var yaws: [Double] = []
    private var pitches: [Double] = []
    private var rolls: [Double] = []

    public init(
        deduplicationTolerance: Double = defaultDeduplicationTolerance,
        coarseStepThreshold: Double = defaultCoarseStepThreshold
    ) {
        self.deduplicationTolerance = deduplicationTolerance.isFinite && deduplicationTolerance >= 0
            ? deduplicationTolerance
            : Self.defaultDeduplicationTolerance
        self.coarseStepThreshold = coarseStepThreshold.isFinite && coarseStepThreshold > 0
            ? coarseStepThreshold
            : Self.defaultCoarseStepThreshold
    }

    public mutating func record(_ sample: FaceFeatureSample) {
        totalFrames += 1
        if sample.headPose.isComplete {
            completePoseFrames += 1
        }
        if sample.quality.hasLeftPupil || sample.quality.hasRightPupil {
            pupilDetectedFrames += 1
        }
        if let yaw = sample.headPose.yaw, yaw.isFinite {
            yaws.append(yaw)
        }
        if let pitch = sample.headPose.pitch, pitch.isFinite {
            pitches.append(pitch)
        }
        if let roll = sample.headPose.roll, roll.isFinite {
            rolls.append(roll)
        }
    }

    public mutating func reset() {
        totalFrames = 0
        completePoseFrames = 0
        pupilDetectedFrames = 0
        yaws.removeAll(keepingCapacity: true)
        pitches.removeAll(keepingCapacity: true)
        rolls.removeAll(keepingCapacity: true)
    }

    public func finalize() -> VisionHeadPoseDiagnostics {
        let completeRate = totalFrames > 0 ? Double(completePoseFrames) / Double(totalFrames) : 0
        let pupilRate = totalFrames > 0 ? Double(pupilDetectedFrames) / Double(totalFrames) : 0
        return VisionHeadPoseDiagnostics(
            totalFrameCount: totalFrames,
            completePoseFrameCount: completePoseFrames,
            completePoseRate: completeRate,
            pupilDetectedFrameCount: pupilDetectedFrames,
            pupilValidRate: pupilRate,
            yaw: summarizeAxis(values: yaws),
            pitch: summarizeAxis(values: pitches),
            roll: summarizeAxis(values: rolls)
        )
    }

    /// 既存サンプル配列から診断サマリーを一括生成するヘルパー。
    public static func summarize(
        samples: [FaceFeatureSample],
        deduplicationTolerance: Double = defaultDeduplicationTolerance,
        coarseStepThreshold: Double = defaultCoarseStepThreshold
    ) -> VisionHeadPoseDiagnostics {
        var collector = VisionHeadPoseDiagnosticsCollector(
            deduplicationTolerance: deduplicationTolerance,
            coarseStepThreshold: coarseStepThreshold
        )
        for sample in samples {
            collector.record(sample)
        }
        return collector.finalize()
    }

    private func summarizeAxis(values: [Double]) -> VisionAxisDiagnostics {
        let validCount = values.count
        let validRate = totalFrames > 0 ? Double(validCount) / Double(totalFrames) : 0
        guard !values.isEmpty else {
            return VisionAxisDiagnostics(
                totalFrameCount: totalFrames,
                validCount: 0,
                validRate: validRate,
                minValue: nil,
                maxValue: nil,
                range: nil,
                uniqueValueCount: 0,
                minimumNonZeroStep: nil,
                medianNonZeroStep: nil,
                isCoarselyQuantized: false
            )
        }

        let sorted = values.sorted()
        let minVal = sorted[0]
        let maxVal = sorted[sorted.count - 1]
        let range = maxVal - minVal

        var uniqueValues: [Double] = [sorted[0]]
        for value in sorted.dropFirst() {
            if let last = uniqueValues.last, value - last > deduplicationTolerance {
                uniqueValues.append(value)
            }
        }

        var steps: [Double] = []
        if uniqueValues.count >= 2 {
            steps.reserveCapacity(uniqueValues.count - 1)
            for idx in 1..<uniqueValues.count {
                let diff = uniqueValues[idx] - uniqueValues[idx - 1]
                if diff > deduplicationTolerance {
                    steps.append(diff)
                }
            }
        }

        let sortedSteps = steps.sorted()
        let minStep = sortedSteps.first
        let medianStep = sortedSteps.isEmpty ? nil : Self.percentile(sorted: sortedSteps, p: 0.5)

        let isCoarse: Bool
        if let medianStep, medianStep >= coarseStepThreshold {
            isCoarse = true
        } else if validCount >= 5 && uniqueValues.count <= 2 {
            isCoarse = true
        } else {
            isCoarse = false
        }

        return VisionAxisDiagnostics(
            totalFrameCount: totalFrames,
            validCount: validCount,
            validRate: validRate,
            minValue: minVal,
            maxValue: maxVal,
            range: range,
            uniqueValueCount: uniqueValues.count,
            minimumNonZeroStep: minStep,
            medianNonZeroStep: medianStep,
            isCoarselyQuantized: isCoarse
        )
    }

    private static func percentile(sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        if sorted.count == 1 { return sorted[0] }
        let clampedP = min(max(p, 0), 1)
        let position = clampedP * Double(sorted.count - 1)
        let lowerIndex = Int(floor(position))
        let upperIndex = Int(ceil(position))
        if lowerIndex == upperIndex {
            return sorted[lowerIndex]
        }
        let fraction = position - Double(lowerIndex)
        return sorted[lowerIndex] + (sorted[upperIndex] - sorted[lowerIndex]) * fraction
    }
}

// MARK: - 継続判断目安と評価レポート

/// 設計書（`docs/DESIGN.md`）の試作1継続判断目安。
public struct ValidationPassCriteria: Hashable, Codable, Sendable {
    /// 誤差中央値の画面短辺比上限（デフォルト: 1/5 = 0.20）。
    public static let defaultMaxMedianShortSideRatio: Double = 1.0 / 5.0
    /// 誤差 90 パーセンタイルの画面短辺比上限（デフォルト: 1/3 ≒ 0.333）。
    public static let defaultMaxP90ShortSideRatio: Double = 1.0 / 3.0
    /// 正しいディスプレイに推定された割合の下限（デフォルト: 90% = 0.90）。
    public static let defaultMinDisplayHitRate: Double = 0.90

    public let maxMedianShortSideRatio: Double
    public let maxP90ShortSideRatio: Double
    public let minDisplayHitRate: Double

    public init(
        maxMedianShortSideRatio: Double = defaultMaxMedianShortSideRatio,
        maxP90ShortSideRatio: Double = defaultMaxP90ShortSideRatio,
        minDisplayHitRate: Double = defaultMinDisplayHitRate
    ) {
        self.maxMedianShortSideRatio = maxMedianShortSideRatio
        self.maxP90ShortSideRatio = maxP90ShortSideRatio
        self.minDisplayHitRate = minDisplayHitRate
    }
}

/// 継続判断目安を満たさなかった理由。
public enum ValidationFailureReason: String, Hashable, Codable, Sendable {
    case medianErrorTooLarge
    case p90ErrorTooLarge
    case displayHitRateTooLow
    case insufficientValidationSamples
}

/// 1 つのモデルに対する継続判断目安の合否評価。
public struct ValidationCriteriaEvaluation: Hashable, Codable, Sendable {
    public let medianPassed: Bool
    public let p90Passed: Bool
    public let displayHitRatePassed: Bool?
    public let isMultiDisplay: Bool
    public let overallPassed: Bool
    public let shouldRecommendRecalibration: Bool
    public let failureReasons: [ValidationFailureReason]

    public init(
        medianPassed: Bool,
        p90Passed: Bool,
        displayHitRatePassed: Bool?,
        isMultiDisplay: Bool,
        overallPassed: Bool,
        shouldRecommendRecalibration: Bool,
        failureReasons: [ValidationFailureReason]
    ) {
        self.medianPassed = medianPassed
        self.p90Passed = p90Passed
        self.displayHitRatePassed = displayHitRatePassed
        self.isMultiDisplay = isMultiDisplay
        self.overallPassed = overallPassed
        self.shouldRecommendRecalibration = shouldRecommendRecalibration
        self.failureReasons = failureReasons
    }
}

/// 1 つのモデルモード（頭のみ / 瞳補正あり）の評価サマリー。
public struct ModelValidationSummary: Hashable, Codable, Sendable {
    public let mode: GazeModelMode
    public let metrics: GazeEvaluationMetrics
    public let evaluation: ValidationCriteriaEvaluation

    public init(
        mode: GazeModelMode,
        metrics: GazeEvaluationMetrics,
        evaluation: ValidationCriteriaEvaluation
    ) {
        self.mode = mode
        self.metrics = metrics
        self.evaluation = evaluation
    }
}

/// 1 つの検証点における両モデルの予測座標・誤差の数値サマリー（生特徴量は含まない）。
public struct ValidationPointComparison: Hashable, Codable, Sendable {
    public let pointIndex: Int
    public let displayUUID: String
    public let displayShortSide: Double
    public let target: QuartzPoint
    public let headOnlyPredicted: QuartzPoint?
    public let headOnlyErrorPoints: Double?
    public let headOnlyErrorShortSideRatio: Double?
    public let headOnlyDisplayHit: Bool?
    public let headAndPupilPredicted: QuartzPoint?
    public let headAndPupilErrorPoints: Double?
    public let headAndPupilErrorShortSideRatio: Double?
    public let headAndPupilDisplayHit: Bool?

    public init(
        pointIndex: Int,
        displayUUID: String,
        displayShortSide: Double,
        target: QuartzPoint,
        headOnlyPredicted: QuartzPoint?,
        headOnlyErrorPoints: Double?,
        headOnlyErrorShortSideRatio: Double?,
        headOnlyDisplayHit: Bool?,
        headAndPupilPredicted: QuartzPoint?,
        headAndPupilErrorPoints: Double?,
        headAndPupilErrorShortSideRatio: Double?,
        headAndPupilDisplayHit: Bool?
    ) {
        self.pointIndex = pointIndex
        self.displayUUID = displayUUID
        self.displayShortSide = displayShortSide
        self.target = target
        self.headOnlyPredicted = headOnlyPredicted
        self.headOnlyErrorPoints = headOnlyErrorPoints
        self.headOnlyErrorShortSideRatio = headOnlyErrorShortSideRatio
        self.headOnlyDisplayHit = headOnlyDisplayHit
        self.headAndPupilPredicted = headAndPupilPredicted
        self.headAndPupilErrorPoints = headAndPupilErrorPoints
        self.headAndPupilErrorShortSideRatio = headAndPupilErrorShortSideRatio
        self.headAndPupilDisplayHit = headAndPupilDisplayHit
    }
}

/// 頭のみモデル vs 瞳補正ありモデルの比較検証レポート（数値サマリーのみ、顔画像や生特徴量は含めない）。
public struct GazeValidationReport: Hashable, Codable, Sendable {
    public static let currentSchemaVersion: Int = 1

    public let schemaVersion: Int
    public let measuredAt: Date
    public let cameraID: CameraIdentifier
    public let displayConfiguration: DisplayConfigurationFingerprint
    public let displayCount: Int
    public let validationPointCount: Int
    public let collectedSampleCount: Int
    public let criteria: ValidationPassCriteria
    public let headOnly: ModelValidationSummary
    public let headAndPupil: ModelValidationSummary?
    public let preferredMode: GazeModelMode
    public let pointComparisons: [ValidationPointComparison]
    public let visionDiagnostics: VisionHeadPoseDiagnostics
    public let recommendedRecalibration: Bool

    public init(
        schemaVersion: Int = currentSchemaVersion,
        measuredAt: Date = Date(),
        cameraID: CameraIdentifier,
        displayConfiguration: DisplayConfigurationFingerprint,
        displayCount: Int,
        validationPointCount: Int,
        collectedSampleCount: Int,
        criteria: ValidationPassCriteria,
        headOnly: ModelValidationSummary,
        headAndPupil: ModelValidationSummary?,
        preferredMode: GazeModelMode,
        pointComparisons: [ValidationPointComparison],
        visionDiagnostics: VisionHeadPoseDiagnostics,
        recommendedRecalibration: Bool
    ) {
        self.schemaVersion = schemaVersion
        self.measuredAt = measuredAt
        self.cameraID = cameraID
        self.displayConfiguration = displayConfiguration
        self.displayCount = displayCount
        self.validationPointCount = validationPointCount
        self.collectedSampleCount = collectedSampleCount
        self.criteria = criteria
        self.headOnly = headOnly
        self.headAndPupil = headAndPupil
        self.preferredMode = preferredMode
        self.pointComparisons = pointComparisons
        self.visionDiagnostics = visionDiagnostics
        self.recommendedRecalibration = recommendedRecalibration
    }

    public func summary(for mode: GazeModelMode) -> ModelValidationSummary? {
        switch mode {
        case .headOnly:
            return headOnly
        case .headAndPupil:
            return headAndPupil
        }
    }

    public var preferredSummary: ModelValidationSummary {
        summary(for: preferredMode) ?? headOnly
    }
}

/// 検証点ズレ測定の誤差集計・モデル比較・継続判断評価を行う純粋計算エンジン。
public enum GazeValidationEvaluator {
    public static let epsilon: Double = 1e-9
    /// 各ディスプレイで最低限採取が必要な検証点数。
    public static let minimumSamplesPerDisplay: Int = 1

    /// 全検証点数に対して最低限必要なサンプル数（半分以上、最低 1 点）。
    public static func minimumRequiredSampleCount(totalValidationPointCount: Int) -> Int {
        max(1, (max(0, totalValidationPointCount) + 1) / 2)
    }

    /// 採取結果が検証に必要なサンプル数（全体で半分以上、かつ全画面で各 1 点以上）を満たすか検査し、
    /// 不足している場合は `(required, actual)` を返す。
    public static func sampleShortage(
        collection: CalibrationCollectionResult,
        displays: [DisplayInfo]
    ) -> (required: Int, actual: Int)? {
        let requiredTotal = minimumRequiredSampleCount(
            totalValidationPointCount: collection.totalTargetCount
        )
        let actualTotal = collection.collectedCount
        guard actualTotal >= requiredTotal else {
            return (required: requiredTotal, actual: actualTotal)
        }

        let orderedDisplays = CalibrationPointGenerator.orderedDisplays(from: displays)
        for display in orderedDisplays {
            let key = display.uuid.uppercased()
            let count = collection.outcomes.reduce(into: 0) { acc, outcome in
                if outcome.sample != nil && outcome.target.displayUUID.uppercased() == key {
                    acc += 1
                }
            }
            if count < minimumSamplesPerDisplay {
                return (required: minimumSamplesPerDisplay, actual: count)
            }
        }

        return nil
    }

    /// 単一モデルの評価指標を継続判断目安で合否判定する。
    public static func assess(
        metrics: GazeEvaluationMetrics,
        displayCount: Int,
        criteria: ValidationPassCriteria = ValidationPassCriteria(),
        minimumRequiredSamples: Int = 1,
        hasSamplesForAllDisplays: Bool = true
    ) -> ValidationCriteriaEvaluation {
        let isMultiDisplay = displayCount >= 2
        var failureReasons: [ValidationFailureReason] = []

        let requiredSamples = max(1, minimumRequiredSamples)
        guard metrics.sampleCount >= requiredSamples, hasSamplesForAllDisplays else {
            return ValidationCriteriaEvaluation(
                medianPassed: false,
                p90Passed: false,
                displayHitRatePassed: isMultiDisplay ? false : nil,
                isMultiDisplay: isMultiDisplay,
                overallPassed: false,
                shouldRecommendRecalibration: true,
                failureReasons: [.insufficientValidationSamples]
            )
        }

        let medianPassed: Bool
        if let medianRatio = metrics.medianShortSideRatio, medianRatio.isFinite {
            medianPassed = medianRatio <= criteria.maxMedianShortSideRatio + epsilon
        } else {
            medianPassed = false
        }
        if !medianPassed {
            failureReasons.append(.medianErrorTooLarge)
        }

        let p90Passed: Bool
        if let p90Ratio = metrics.p90ShortSideRatio, p90Ratio.isFinite {
            p90Passed = p90Ratio <= criteria.maxP90ShortSideRatio + epsilon
        } else {
            p90Passed = false
        }
        if !p90Passed {
            failureReasons.append(.p90ErrorTooLarge)
        }

        let displayHitRatePassed: Bool?
        if let hitRate = metrics.displayHitRate, hitRate.isFinite {
            let passed = hitRate + epsilon >= criteria.minDisplayHitRate
            displayHitRatePassed = passed
            if !passed {
                failureReasons.append(.displayHitRateTooLow)
            }
        } else if isMultiDisplay {
            displayHitRatePassed = false
            failureReasons.append(.displayHitRateTooLow)
        } else {
            displayHitRatePassed = nil
        }

        let overallPassed = failureReasons.isEmpty
        return ValidationCriteriaEvaluation(
            medianPassed: medianPassed,
            p90Passed: p90Passed,
            displayHitRatePassed: displayHitRatePassed,
            isMultiDisplay: isMultiDisplay,
            overallPassed: overallPassed,
            shouldRecommendRecalibration: !overallPassed,
            failureReasons: failureReasons
        )
    }

    /// 同一サンプル群に対して「頭のみモデル」と「瞳補正ありモデル」を評価し、比較レポートを生成する。
    public static func evaluate(
        samples: [GazeCalibrationSample],
        totalValidationPointCount: Int? = nil,
        displays: [DisplayInfo],
        cameraID: CameraIdentifier,
        headOnlyModel: GazeEstimationModel,
        headAndPupilModel: GazeEstimationModel?,
        visionDiagnostics: VisionHeadPoseDiagnostics,
        criteria: ValidationPassCriteria = ValidationPassCriteria(),
        measuredAt: Date = Date()
    ) -> GazeValidationReport? {
        let validDisplays = CalibrationPointGenerator.orderedDisplays(from: displays)
        guard !validDisplays.isEmpty,
              let headOnlyMetrics = headOnlyModel.evaluate(samples: samples, displays: validDisplays) else {
            return nil
        }

        let expectedValidationPointCount = max(totalValidationPointCount ?? samples.count, samples.count)
        let requiredSampleCount = minimumRequiredSampleCount(
            totalValidationPointCount: expectedValidationPointCount
        )
        let headOnlyCoveredAllDisplays = hasSamplesForAllDisplays(
            samples: samples,
            displays: validDisplays,
            model: headOnlyModel
        )

        let headOnlyEval = assess(
            metrics: headOnlyMetrics,
            displayCount: validDisplays.count,
            criteria: criteria,
            minimumRequiredSamples: requiredSampleCount,
            hasSamplesForAllDisplays: headOnlyCoveredAllDisplays
        )
        let headOnlySummary = ModelValidationSummary(
            mode: .headOnly,
            metrics: headOnlyMetrics,
            evaluation: headOnlyEval
        )

        let headAndPupilSummary: ModelValidationSummary?
        if let headAndPupilModel,
           let pupilMetrics = headAndPupilModel.evaluate(samples: samples, displays: validDisplays) {
            let pupilCoveredAllDisplays = hasSamplesForAllDisplays(
                samples: samples,
                displays: validDisplays,
                model: headAndPupilModel
            )
            let pupilEval = assess(
                metrics: pupilMetrics,
                displayCount: validDisplays.count,
                criteria: criteria,
                minimumRequiredSamples: requiredSampleCount,
                hasSamplesForAllDisplays: pupilCoveredAllDisplays
            )
            headAndPupilSummary = ModelValidationSummary(
                mode: .headAndPupil,
                metrics: pupilMetrics,
                evaluation: pupilEval
            )
        } else {
            headAndPupilSummary = nil
        }

        let pointComparisons = buildPointComparisons(
            samples: samples,
            displays: validDisplays,
            headOnlyModel: headOnlyModel,
            headAndPupilModel: headAndPupilModel
        )

        let preferredMode = selectPreferredMode(
            headOnly: headOnlySummary,
            headAndPupil: headAndPupilSummary
        )
        let activeSummary = (preferredMode == .headAndPupil ? headAndPupilSummary : headOnlySummary) ?? headOnlySummary
        let recommendedRecalibration = activeSummary.evaluation.shouldRecommendRecalibration

        return GazeValidationReport(
            measuredAt: measuredAt,
            cameraID: cameraID,
            displayConfiguration: DisplayConfigurationFingerprint(validDisplays),
            displayCount: validDisplays.count,
            validationPointCount: expectedValidationPointCount,
            collectedSampleCount: samples.count,
            criteria: criteria,
            headOnly: headOnlySummary,
            headAndPupil: headAndPupilSummary,
            preferredMode: preferredMode,
            pointComparisons: pointComparisons,
            visionDiagnostics: visionDiagnostics,
            recommendedRecalibration: recommendedRecalibration
        )
    }

    private static func hasSamplesForAllDisplays(
        samples: [GazeCalibrationSample],
        displays: [DisplayInfo],
        model: GazeEstimationModel
    ) -> Bool {
        var countsByDisplay: [String: Int] = [:]
        for item in samples {
            guard item.target.x.isFinite, item.target.y.isFinite,
                  let predicted = model.predict(from: item.sample),
                  hypot(predicted.x - item.target.x, predicted.y - item.target.y).isFinite,
                  let targetDisplay = displayContaining(point: item.target, in: displays) else {
                continue
            }
            countsByDisplay[targetDisplay.uuid.uppercased(), default: 0] += 1
        }
        return displays.allSatisfy {
            countsByDisplay[$0.uuid.uppercased(), default: 0] >= minimumSamplesPerDisplay
        }
    }

    private static func selectPreferredMode(
        headOnly: ModelValidationSummary,
        headAndPupil: ModelValidationSummary?
    ) -> GazeModelMode {
        guard let headAndPupil else { return .headOnly }
        if headAndPupil.evaluation.overallPassed != headOnly.evaluation.overallPassed {
            return headAndPupil.evaluation.overallPassed ? .headAndPupil : .headOnly
        }
        let pupilP90 = headAndPupil.metrics.p90ShortSideRatio ?? headAndPupil.metrics.p90Error
        let headP90 = headOnly.metrics.p90ShortSideRatio ?? headOnly.metrics.p90Error
        if abs(pupilP90 - headP90) > epsilon {
            return pupilP90 < headP90 ? .headAndPupil : .headOnly
        }
        let pupilMedian = headAndPupil.metrics.medianShortSideRatio ?? headAndPupil.metrics.medianError
        let headMedian = headOnly.metrics.medianShortSideRatio ?? headOnly.metrics.medianError
        if abs(pupilMedian - headMedian) > epsilon {
            return pupilMedian < headMedian ? .headAndPupil : .headOnly
        }
        return .headAndPupil
    }

    private static func buildPointComparisons(
        samples: [GazeCalibrationSample],
        displays: [DisplayInfo],
        headOnlyModel: GazeEstimationModel,
        headAndPupilModel: GazeEstimationModel?
    ) -> [ValidationPointComparison] {
        var comparisons: [ValidationPointComparison] = []
        comparisons.reserveCapacity(samples.count)

        for (index, item) in samples.enumerated() {
            let targetDisplay = displayContaining(point: item.target, in: displays)
                ?? SearchRadiusSchedule.primaryDisplay(for: item.target, in: displays)
            let displayUUID = targetDisplay?.uuid ?? "UNKNOWN"
            let shortSide = targetDisplay.map { min($0.frame.width, $0.frame.height) } ?? 0

            let headPred = headOnlyModel.predict(from: item.sample)
            let headErr = headPred.map { hypot($0.x - item.target.x, $0.y - item.target.y) }
            let headRatio = (headErr != nil && shortSide > 0) ? headErr! / shortSide : nil
            let headHit = headPred.flatMap { pred -> Bool? in
                guard let targetDisplay else { return nil }
                return displayContaining(point: pred, in: displays)?.uuid.uppercased()
                    == targetDisplay.uuid.uppercased()
            }

            let pupilPred = headAndPupilModel?.predict(from: item.sample)
            let pupilErr = pupilPred.map { hypot($0.x - item.target.x, $0.y - item.target.y) }
            let pupilRatio = (pupilErr != nil && shortSide > 0) ? pupilErr! / shortSide : nil
            let pupilHit = pupilPred.flatMap { pred -> Bool? in
                guard let targetDisplay else { return nil }
                return displayContaining(point: pred, in: displays)?.uuid.uppercased()
                    == targetDisplay.uuid.uppercased()
            }

            comparisons.append(
                ValidationPointComparison(
                    pointIndex: index,
                    displayUUID: displayUUID,
                    displayShortSide: shortSide,
                    target: item.target,
                    headOnlyPredicted: headPred,
                    headOnlyErrorPoints: headErr,
                    headOnlyErrorShortSideRatio: headRatio,
                    headOnlyDisplayHit: headHit,
                    headAndPupilPredicted: pupilPred,
                    headAndPupilErrorPoints: pupilErr,
                    headAndPupilErrorShortSideRatio: pupilRatio,
                    headAndPupilDisplayHit: pupilHit
                )
            )
        }

        return comparisons
    }

    private static func displayContaining(
        point: QuartzPoint,
        in displays: [DisplayInfo]
    ) -> DisplayInfo? {
        displays.first { display in
            let f = display.frame
            return point.x >= f.x && point.x < f.x + f.width
                && point.y >= f.y && point.y < f.y + f.height
        }
    }
}

// MARK: - JSON / CSV / テキストサマリー出力

/// 検証レポート（数値サマリーのみ）を JSON / CSV / 人間向けサマリーテキストへ出力するエクスポータ。
public enum ValidationReportExporter {
    public static func encodeJSON(_ report: GazeValidationReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return try encoder.encode(report)
    }

    public static func decodeJSON(_ data: Data) throws -> GazeValidationReport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)

            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: string) {
                return date
            }
            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            if let date = standard.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date: \(string)"
            )
        }
        return try decoder.decode(GazeValidationReport.self, from: data)
    }

    public static func writeJSON(_ report: GazeValidationReport, to url: URL) throws {
        let data = try encodeJSON(report)
        try data.write(to: url, options: .atomic)
    }

    /// 数値サマリーと検証点別の比較結果を UTF-8 CSV 文字列へ変換する。
    public static func encodeCSV(_ report: GazeValidationReport) -> String {
        var lines: [String] = []
        lines.append("section,key,model,value_1,value_2,value_3,value_4,value_5,value_6")

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        lines.append(csvRow([
            "meta",
            "summary",
            report.preferredMode.rawValue,
            isoFormatter.string(from: report.measuredAt),
            report.cameraID.uniqueID,
            String(report.displayCount),
            String(report.collectedSampleCount),
            String(report.validationPointCount),
            report.recommendedRecalibration ? "recalibrate" : "pass",
        ]))

        // モデル比較サマリー行
        let summaries = [report.headOnly] + (report.headAndPupil.map { [$0] } ?? [])
        for summary in summaries {
            let m = summary.metrics
            lines.append(csvRow([
                "model_summary",
                summary.evaluation.overallPassed ? "pass" : "fail",
                summary.mode.rawValue,
                formatDouble(m.medianError),
                formatOptionalDouble(m.medianShortSideRatio),
                formatDouble(m.p90Error),
                formatOptionalDouble(m.p90ShortSideRatio),
                formatOptionalDouble(m.displayHitRate),
                formatDouble(m.meanError),
            ]))
        }

        // Vision 姿勢診断サマリー行
        let v = report.visionDiagnostics
        lines.append(csvRow([
            "vision_overview",
            "frames",
            "all",
            String(v.totalFrameCount),
            String(v.completePoseFrameCount),
            formatDouble(v.completePoseRate),
            String(v.pupilDetectedFrameCount),
            formatDouble(v.pupilValidRate),
            v.hasCoarseQuantizationWarning ? "coarse_warning" : "ok",
        ]))

        for (axisName, axis) in [("yaw", v.yaw), ("pitch", v.pitch), ("roll", v.roll)] {
            lines.append(csvRow([
                "vision_axis",
                axisName,
                axis.isCoarselyQuantized ? "coarse" : "fine",
                formatDouble(axis.validRate),
                formatOptionalDouble(axis.range),
                formatOptionalDouble(axis.rangeDegrees),
                String(axis.uniqueValueCount),
                formatOptionalDouble(axis.minimumNonZeroStep),
                formatOptionalDouble(axis.medianNonZeroStep),
            ]))
        }

        // 各検証点の誤差比較（生特徴量なし・座標と誤差のみ）
        for point in report.pointComparisons {
            lines.append(csvRow([
                "point_error",
                String(point.pointIndex),
                point.displayUUID,
                formatDouble(point.target.x),
                formatDouble(point.target.y),
                formatOptionalDouble(point.headOnlyErrorPoints),
                formatOptionalDouble(point.headOnlyErrorShortSideRatio),
                formatOptionalDouble(point.headAndPupilErrorPoints),
                formatOptionalDouble(point.headAndPupilErrorShortSideRatio),
            ]))
        }

        return lines.joined(separator: "\n") + "\n"
    }

    public static func writeCSV(_ report: GazeValidationReport, to url: URL) throws {
        let csv = encodeCSV(report)
        try Data(csv.utf8).write(to: url, options: .atomic)
    }

    /// UI 表示・クリップボードコピー用の日本語比較サマリーテキストを生成する。
    public static func formattedSummaryText(_ report: GazeValidationReport) -> String {
        var lines: [String] = []
        lines.append("【試作1 検証点ズレ測定レポート】")
        lines.append("有効検証点: \(report.collectedSampleCount) / \(report.validationPointCount) 点（ディスプレイ数: \(report.displayCount)）")
        lines.append("")

        lines.append("■ 継続判断目安")
        lines.append(String(
            format: "  中央値 <= 短辺の %.0f%% (1/5) / 90パーセンタイル <= 短辺の %.1f%% (1/3) / 画面判定精度 >= %.0f%%",
            report.criteria.maxMedianShortSideRatio * 100.0,
            report.criteria.maxP90ShortSideRatio * 100.0,
            report.criteria.minDisplayHitRate * 100.0
        ))
        lines.append("")

        lines.append("■ モデル比較（同一検証サンプル）")
        lines.append(contentsOf: formatModelBlock(title: "頭のみモデル", summary: report.headOnly))
        if let pupil = report.headAndPupil {
            lines.append(contentsOf: formatModelBlock(title: "瞳補正ありモデル", summary: pupil))
        }

        lines.append("")
        lines.append("■ 総合判定")
        let preferredLabel = report.preferredMode == .headAndPupil ? "瞳補正あり" : "頭のみ"
        if report.recommendedRecalibration {
            lines.append("  判定: 不合格（ズレが大きいためキャリブレーションのやり直しを推奨します）")
            lines.append("  現時点の相対的に良いモデル: \(preferredLabel)")
        } else {
            lines.append("  判定: 合格（継続判断目安を満たしています）")
            lines.append("  推奨モード: \(preferredLabel)")
        }

        lines.append("")
        lines.append("■ Apple Vision 姿勢診断サマリー")
        let v = report.visionDiagnostics
        lines.append(String(
            format: "  観測フレーム: %d / 3軸完全取得率: %.1f%% / 瞳検出率: %.1f%%",
            v.totalFrameCount,
            v.completePoseRate * 100.0,
            v.pupilValidRate * 100.0
        ))
        lines.append(formatAxisLine(name: "yaw  ", axis: v.yaw))
        lines.append(formatAxisLine(name: "pitch", axis: v.pitch))
        lines.append(formatAxisLine(name: "roll ", axis: v.roll))
        if v.hasCoarseQuantizationWarning {
            lines.append("  注意: 一部角度軸で出力の量子化が粗い可能性があります（MediaPipe 検討材料）。")
        }

        return lines.joined(separator: "\n")
    }

    private static func formatModelBlock(
        title: String,
        summary: ModelValidationSummary
    ) -> [String] {
        let m = summary.metrics
        let e = summary.evaluation
        let verdict = e.overallPassed ? "合格" : "不合格"
        let medianRatioText = m.medianShortSideRatio.map { String(format: "%.1f%%", $0 * 100.0) } ?? "-"
        let p90RatioText = m.p90ShortSideRatio.map { String(format: "%.1f%%", $0 * 100.0) } ?? "-"
        let hitRateText = m.displayHitRate.map { String(format: "%.1f%%", $0 * 100.0) } ?? "-"

        var block = [
            "  [\(title)] 判定: \(verdict)",
            String(format: "    中央値誤差       : %.1f pt（短辺比 %@）[%@]", m.medianError, medianRatioText, e.medianPassed ? "OK" : "NG"),
            String(format: "    90%タイル誤差    : %.1f pt（短辺比 %@）[%@]", m.p90Error, p90RatioText, e.p90Passed ? "OK" : "NG"),
            String(format: "    平均 / 最大誤差  : %.1f pt / %.1f pt", m.meanError, m.maxError),
            "    画面判定精度     : \(hitRateText) [\(e.displayHitRatePassed.map { $0 ? "OK" : "NG" } ?? "-")]",
        ]
        if !e.failureReasons.isEmpty {
            let reasons = e.failureReasons.map(reasonLabel).joined(separator: " / ")
            block.append("    未達項目         : \(reasons)")
        }
        return block
    }

    private static func reasonLabel(_ reason: ValidationFailureReason) -> String {
        switch reason {
        case .medianErrorTooLarge:
            return "中央値が短辺1/5超過"
        case .p90ErrorTooLarge:
            return "90パーセンタイルが短辺1/3超過"
        case .displayHitRateTooLow:
            return "画面判定精度が基準未満"
        case .insufficientValidationSamples:
            return "有効サンプル不足"
        }
    }

    private static func formatAxisLine(name: String, axis: VisionAxisDiagnostics) -> String {
        let rangeText = axis.rangeDegrees.map { String(format: "%.1f°", $0) } ?? "-"
        let stepText = axis.medianNonZeroStepDegrees.map { String(format: "%.2f°", $0) } ?? "-"
        let quantText = axis.isCoarselyQuantized ? "粗い可能性" : "良好"
        return String(
            format: "  %@: 有効率 %.1f%% / レンジ %@ / ユニーク %d / 中央刻み %@（%@）",
            name,
            axis.validRate * 100.0,
            rangeText,
            axis.uniqueValueCount,
            stepText,
            quantText
        )
    }

    private static func formatDouble(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        return String(format: "%.4f", value)
    }

    private static func formatOptionalDouble(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.4f", value)
    }

    private static func csvRow(_ fields: [String]) -> String {
        fields.map(escapeCSVField).joined(separator: ",")
    }

    private static func escapeCSVField(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }
}
