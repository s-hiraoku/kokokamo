import Foundation

/// 視線推定モデルで使用する特徴量モード。試作1での比較検証に使う。
public enum GazeModelMode: String, Hashable, Codable, CaseIterable, Sendable {
    /// 頭の向き（yaw/pitch/roll）＋顔位置・大きさのみを使用。
    case headOnly
    /// 頭・顔特徴量に加え、強い正則化をかけた瞳の相対位置を補正項として使用。
    case headAndPupil
}

/// 画面端の非線形性を表現する 2 次項（yaw^2, pitch^2, yaw*pitch）の適用方針。
public enum NonlinearTermsPolicy: Hashable, Codable, Sendable {
    /// 非線形項を使わず線形項のみを使う。
    case disabled
    /// サンプル数が `minimumSamples` 以上ある場合（例: マルチディスプレイ構成）のみ適用する。
    case automatic(minimumSamples: Int = 15)
    /// サンプル数にかかわらず強い正則化下で非線形項を適用する。
    case enabled

    public func shouldEnable(forSampleCount count: Int) -> Bool {
        switch self {
        case .disabled:
            return false
        case .automatic(let minimumSamples):
            return count >= max(1, minimumSamples)
        case .enabled:
            return true
        }
    }
}

/// 正則化付き視線推定モデルの学習設定。
public struct GazeModelConfiguration: Hashable, Codable, Sendable {
    public static let defaultHeadRegularization: Double = 0.5
    public static let defaultPupilRegularization: Double = 15.0
    public static let defaultNonlinearRegularization: Double = 10.0
    public static let defaultAutomaticNonlinearMinimumSamples: Int = 15

    public let mode: GazeModelMode
    /// 頭・顔特徴量（主信号）の L2 正則化係数。
    public let headRegularization: Double
    /// 瞳の相対位置（補助信号）の L2 正則化係数。主信号より強くし、瞳ノイズで暴れないようにする。
    public let pupilRegularization: Double
    /// 非線形 2 次項の L2 正則化係数。過学習を防ぐため主信号より強くする。
    public let nonlinearRegularization: Double
    /// 非線形 2 次項の切り替え方針。
    public let nonlinearTerms: NonlinearTermsPolicy

    public init(
        mode: GazeModelMode = .headAndPupil,
        headRegularization: Double = defaultHeadRegularization,
        pupilRegularization: Double = defaultPupilRegularization,
        nonlinearRegularization: Double = defaultNonlinearRegularization,
        nonlinearTerms: NonlinearTermsPolicy = .automatic(minimumSamples: defaultAutomaticNonlinearMinimumSamples)
    ) {
        self.mode = mode
        self.headRegularization = headRegularization
        self.pupilRegularization = pupilRegularization
        self.nonlinearRegularization = nonlinearRegularization
        self.nonlinearTerms = nonlinearTerms
    }
}

/// キャリブレーションまたは検証用の 1 サンプル（特徴量と正解の Quartz グローバル座標）。
public struct GazeCalibrationSample: Hashable, Sendable {
    public let sample: FaceFeatureSample
    public let target: QuartzPoint

    public init(sample: FaceFeatureSample, target: QuartzPoint) {
        self.sample = sample
        self.target = target
    }
}

/// 学習済みの視線推定モデルパラメータ。永続化対象であり、生の特徴量履歴や画像は一切含まない。
public struct GazeModelParameters: Hashable, Codable, Sendable {
    /// 使用したモデルモード。
    public let mode: GazeModelMode
    /// 2 次非線形項（標準化 yaw/pitch の 2 次・交差項）を有効にしているか。
    public let usesNonlinearTerms: Bool
    /// 特徴量ごとの平均値（標準化に使用）。
    public let featureMeans: [Double]
    /// 特徴量ごとの標準偏差（0 の特徴量は定数扱いで推論時の寄与を 0 に固定）。
    public let featureScales: [Double]
    /// Quartz X 座標予測用の重みベクトル。
    public let weightsX: [Double]
    /// Quartz X 座標予測用の切片。
    public let biasX: Double
    /// Quartz Y 座標予測用の重みベクトル。
    public let weightsY: [Double]
    /// Quartz Y 座標予測用の切片。
    public let biasY: Double
    /// 学習時に使用した正則化係数（再現・比較検証用メタデータ）。
    public let headRegularization: Double
    public let pupilRegularization: Double
    public let nonlinearRegularization: Double

    public init(
        mode: GazeModelMode,
        usesNonlinearTerms: Bool,
        featureMeans: [Double],
        featureScales: [Double],
        weightsX: [Double],
        biasX: Double,
        weightsY: [Double],
        biasY: Double,
        headRegularization: Double,
        pupilRegularization: Double,
        nonlinearRegularization: Double
    ) {
        self.mode = mode
        self.usesNonlinearTerms = usesNonlinearTerms
        self.featureMeans = featureMeans
        self.featureScales = featureScales
        self.weightsX = weightsX
        self.biasX = biasX
        self.weightsY = weightsY
        self.biasY = biasY
        self.headRegularization = headRegularization
        self.pupilRegularization = pupilRegularization
        self.nonlinearRegularization = nonlinearRegularization
    }

    /// モードと非線形項の有無から決まる期待特徴量次元。
    public var expectedFeatureCount: Int {
        Self.featureCount(mode: mode, usesNonlinearTerms: usesNonlinearTerms)
    }

    public static func featureCount(mode: GazeModelMode, usesNonlinearTerms: Bool) -> Int {
        let baseCount = mode == .headOnly ? 7 : 9
        return baseCount + (usesNonlinearTerms ? 3 : 0)
    }

    /// パラメータの次元や有限性が整合しているか検証する。
    public var isValid: Bool {
        let expected = expectedFeatureCount
        guard featureMeans.count == expected,
              featureScales.count == expected,
              weightsX.count == expected,
              weightsY.count == expected else {
            return false
        }
        guard biasX.isFinite, biasY.isFinite,
              headRegularization.isFinite, headRegularization > 0,
              pupilRegularization.isFinite, pupilRegularization > 0,
              nonlinearRegularization.isFinite, nonlinearRegularization > 0 else {
            return false
        }
        return featureMeans.allSatisfy(\.isFinite)
            && featureScales.allSatisfy { $0.isFinite && $0 >= 0 }
            && weightsX.allSatisfy(\.isFinite)
            && weightsY.allSatisfy(\.isFinite)
    }
}

/// 検証点に対する推定誤差の要約指標。
public struct GazeEvaluationMetrics: Hashable, Codable, Sendable {
    public let sampleCount: Int
    /// ユークリッド距離誤差の平均（ポイント）。
    public let meanError: Double
    /// ユークリッド距離誤差の中央値（ポイント）。
    public let medianError: Double
    /// ユークリッド距離誤差の 90 パーセンタイル（ポイント）。
    public let p90Error: Double
    /// ユークリッド距離誤差の最大値（ポイント）。
    public let maxError: Double
    /// 推定点が正解と同じ画面の内側に入った割合（0.0〜1.0）。画面外の推定は命中にしない。画面情報なしの場合は nil。
    public let displayHitRate: Double?
    /// 各検証点の誤差を該当ディスプレイ短辺で割った比の中央値。画面情報なしの場合は nil。
    public let medianShortSideRatio: Double?
    /// 各検証点の誤差を該当ディスプレイ短辺で割った比の 90 パーセンタイル。画面情報なしの場合は nil。
    public let p90ShortSideRatio: Double?

    public init(
        sampleCount: Int,
        meanError: Double,
        medianError: Double,
        p90Error: Double,
        maxError: Double,
        displayHitRate: Double? = nil,
        medianShortSideRatio: Double? = nil,
        p90ShortSideRatio: Double? = nil
    ) {
        self.sampleCount = sampleCount
        self.meanError = meanError
        self.medianError = medianError
        self.p90Error = p90Error
        self.maxError = maxError
        self.displayHitRate = displayHitRate
        self.medianShortSideRatio = medianShortSideRatio
        self.p90ShortSideRatio = p90ShortSideRatio
    }

    /// 候補表示範囲の安全側下限半径（`UIElementSearchRequest.validationErrorMargin`）として参照できる測定ズレ（p90 誤差）。
    public var recommendedSearchErrorMargin: Double? {
        guard p90Error.isFinite, p90Error > 0 else { return nil }
        return p90Error
    }
}

/// 視線推定モデルの学習・初期化エラー。
public enum GazeModelError: Error, Equatable, Sendable {
    case insufficientSamples(required: Int, actual: Int)
    case invalidRegularization
    case incompleteHeadPose(sampleIndex: Int)
    case nonFiniteSample(sampleIndex: Int)
    case invalidParameters
    case numericalInstability
}

/// 正則化付きリッジ回帰による視線推定モデル。
///
/// 特徴量レイアウト:
/// - `[0..6]` 頭・顔特徴量: `yaw, pitch, roll, faceCenter.x, faceCenter.y, faceSize.width, faceSize.height`
/// - `[7..8]` 瞳特徴量（`headAndPupil` のみ）: `binocularPupil.x, binocularPupil.y`
/// - 末尾 3 次元（`usesNonlinearTerms == true` のみ）: `z_yaw^2, z_pitch^2, z_yaw * z_pitch`
///   （`z_yaw`, `z_pitch` は頭特徴量の平均・標準偏差で標準化した値）
public struct GazeEstimationModel: Hashable, Sendable {
    public static let minimumTrainingSamples: Int = 3

    private static let headFeatureCount = 7
    private static let pupilFeatureCount = 2
    private static let nonlinearFeatureCount = 3
    private static let defaultPupilFallback = 0.5
    /// 瞳の相対位置の計測ノイズを考慮した標準化スケールの下限。
    /// 学習時の分散が小さい場合に、推論時の除算で瞳ノイズが増幅されるのを防ぐ。
    private static let minimumPupilScale = 0.02

    public let parameters: GazeModelParameters

    public var mode: GazeModelMode { parameters.mode }
    public var usesNonlinearTerms: Bool { parameters.usesNonlinearTerms }

    public init(parameters: GazeModelParameters) throws {
        guard parameters.isValid else {
            throw GazeModelError.invalidParameters
        }
        self.parameters = parameters
    }

    /// キャリブレーション点群から視線推定モデルを学習する。
    public static func train(
        samples: [GazeCalibrationSample],
        configuration: GazeModelConfiguration = GazeModelConfiguration()
    ) throws -> GazeEstimationModel {
        guard samples.count >= minimumTrainingSamples else {
            throw GazeModelError.insufficientSamples(
                required: minimumTrainingSamples,
                actual: samples.count
            )
        }
        guard configuration.headRegularization.isFinite, configuration.headRegularization > 0,
              configuration.pupilRegularization.isFinite, configuration.pupilRegularization > 0,
              configuration.nonlinearRegularization.isFinite, configuration.nonlinearRegularization > 0 else {
            throw GazeModelError.invalidRegularization
        }

        var headRows: [[Double]] = []
        headRows.reserveCapacity(samples.count)
        var rawPupils: [NormalizedPoint?] = []
        rawPupils.reserveCapacity(samples.count)
        var targetsX: [Double] = []
        targetsX.reserveCapacity(samples.count)
        var targetsY: [Double] = []
        targetsY.reserveCapacity(samples.count)

        for (index, item) in samples.enumerated() {
            guard item.target.x.isFinite, item.target.y.isFinite else {
                throw GazeModelError.nonFiniteSample(sampleIndex: index)
            }
            guard let headFeatures = extractHeadFeatures(from: item.sample) else {
                if !item.sample.headPose.isComplete {
                    throw GazeModelError.incompleteHeadPose(sampleIndex: index)
                }
                throw GazeModelError.nonFiniteSample(sampleIndex: index)
            }
            headRows.append(headFeatures)
            if configuration.mode == .headAndPupil {
                rawPupils.append(extractBinocularPupil(from: item.sample))
            }
            targetsX.append(item.target.x)
            targetsY.append(item.target.y)
        }

        // 瞳特徴量の欠損は観測済みサンプルの平均（全て欠損なら 0.5）で補完する。
        let fallbackPupil: NormalizedPoint = {
            let valid = rawPupils.compactMap { $0 }
            guard !valid.isEmpty else {
                return NormalizedPoint(x: defaultPupilFallback, y: defaultPupilFallback)
            }
            let meanX = valid.reduce(0.0) { $0 + $1.x } / Double(valid.count)
            let meanY = valid.reduce(0.0) { $0 + $1.y } / Double(valid.count)
            return NormalizedPoint(x: meanX, y: meanY)
        }()

        let usesNonlinear = configuration.nonlinearTerms.shouldEnable(forSampleCount: samples.count)

        // 非線形項は標準化済み yaw/pitch から生成し、1次項との過度な多重共線性を避ける。
        let (yawMean, yawScale) = meanAndScale(values: headRows.map { $0[0] })
        let (pitchMean, pitchScale) = meanAndScale(values: headRows.map { $0[1] })

        var designMatrix: [[Double]] = []
        designMatrix.reserveCapacity(samples.count)

        for i in 0..<samples.count {
            var row = headRows[i]
            if configuration.mode == .headAndPupil {
                let pupil = rawPupils[i] ?? fallbackPupil
                row.append(pupil.x)
                row.append(pupil.y)
            }
            if usesNonlinear {
                let zYaw = yawScale > 0 ? (headRows[i][0] - yawMean) / yawScale : 0
                let zPitch = pitchScale > 0 ? (headRows[i][1] - pitchMean) / pitchScale : 0
                row.append(zYaw * zYaw)
                row.append(zPitch * zPitch)
                row.append(zYaw * zPitch)
            }
            designMatrix.append(row)
        }

        var penalties = [Double](repeating: configuration.headRegularization, count: headFeatureCount)
        if configuration.mode == .headAndPupil {
            penalties.append(
                contentsOf: repeatElement(configuration.pupilRegularization, count: pupilFeatureCount)
            )
        }
        if usesNonlinear {
            penalties.append(
                contentsOf: repeatElement(configuration.nonlinearRegularization, count: nonlinearFeatureCount)
            )
        }

        var minimumScales = [Double](repeating: 0, count: penalties.count)
        if configuration.mode == .headAndPupil {
            for j in headFeatureCount..<(headFeatureCount + pupilFeatureCount) {
                minimumScales[j] = minimumPupilScale
            }
        }

        let fittedX: RidgeRegression.FittedModel
        let fittedY: RidgeRegression.FittedModel
        do {
            fittedX = try RidgeRegression.fit(
                features: designMatrix,
                targets: targetsX,
                penalties: penalties,
                minimumScales: minimumScales
            )
            fittedY = try RidgeRegression.fit(
                features: designMatrix,
                targets: targetsY,
                penalties: penalties,
                minimumScales: minimumScales
            )
        } catch {
            throw GazeModelError.numericalInstability
        }

        let params = GazeModelParameters(
            mode: configuration.mode,
            usesNonlinearTerms: usesNonlinear,
            featureMeans: fittedX.featureMeans,
            featureScales: fittedX.featureScales,
            weightsX: fittedX.weights,
            biasX: fittedX.bias,
            weightsY: fittedY.weights,
            biasY: fittedY.bias,
            headRegularization: configuration.headRegularization,
            pupilRegularization: configuration.pupilRegularization,
            nonlinearRegularization: configuration.nonlinearRegularization
        )

        return try GazeEstimationModel(parameters: params)
    }

    /// 1 フレームの特徴量から Quartz グローバル座標を推論する。
    ///
    /// 頭の向き（yaw/pitch/roll）が欠損している場合や非有限値が含まれる場合は `nil` を返す。
    /// `headAndPupil` モードで瞳が一時的に未検出の場合は学習時平均で補完し、頭特徴量ベースへ安全にフォールバックする。
    public func predict(from sample: FaceFeatureSample) -> QuartzPoint? {
        guard let headFeatures = Self.extractHeadFeatures(from: sample) else {
            return nil
        }

        let means = parameters.featureMeans
        let scales = parameters.featureScales

        var rawVector = headFeatures
        if parameters.mode == .headAndPupil {
            if let pupil = Self.extractBinocularPupil(from: sample) {
                rawVector.append(pupil.x)
                rawVector.append(pupil.y)
            } else {
                // 瞳未検出時は学習時平均（標準化後に 0）を補完し、瞳項の寄与を 0 にする。
                rawVector.append(means[Self.headFeatureCount])
                rawVector.append(means[Self.headFeatureCount + 1])
            }
        }

        if parameters.usesNonlinearTerms {
            let zYaw = scales[0] > 0 ? (headFeatures[0] - means[0]) / scales[0] : 0
            let zPitch = scales[1] > 0 ? (headFeatures[1] - means[1]) / scales[1] : 0
            rawVector.append(zYaw * zYaw)
            rawVector.append(zPitch * zPitch)
            rawVector.append(zYaw * zPitch)
        }

        var predictedX = parameters.biasX
        var predictedY = parameters.biasY

        for j in 0..<rawVector.count {
            let scale = scales[j]
            guard scale > 0 else { continue }
            let standardized = (rawVector[j] - means[j]) / scale
            predictedX += standardized * parameters.weightsX[j]
            predictedY += standardized * parameters.weightsY[j]
        }

        guard predictedX.isFinite, predictedY.isFinite else {
            return nil
        }
        return QuartzPoint(x: predictedX, y: predictedY)
    }

    /// 検証点群に対する推定誤差指標を計算する。推論不能なサンプルを除き、有効サンプルが 0 件なら `nil`。
    public func evaluate(
        samples: [GazeCalibrationSample],
        displays: [DisplayInfo]? = nil
    ) -> GazeEvaluationMetrics? {
        var errors: [Double] = []
        errors.reserveCapacity(samples.count)
        var shortSideRatios: [Double] = []
        shortSideRatios.reserveCapacity(samples.count)
        var displayChecks = 0
        var displayHits = 0

        for item in samples {
            guard item.target.x.isFinite, item.target.y.isFinite,
                  let predicted = predict(from: item.sample) else {
                continue
            }
            let distance = hypot(predicted.x - item.target.x, predicted.y - item.target.y)
            guard distance.isFinite else { continue }
            errors.append(distance)

            if let displays, !displays.isEmpty,
               let targetDisplay = Self.displayContaining(point: item.target, in: displays) {
                let shortSide = min(targetDisplay.frame.width, targetDisplay.frame.height)
                if shortSide.isFinite, shortSide > 0 {
                    shortSideRatios.append(distance / shortSide)
                }
                displayChecks += 1
                let predictedDisplay = Self.displayContaining(point: predicted, in: displays)
                if predictedDisplay?.uuid.uppercased() == targetDisplay.uuid.uppercased() {
                    displayHits += 1
                }
            }
        }

        guard !errors.isEmpty else { return nil }
        let sorted = errors.sorted()
        let mean = sorted.reduce(0, +) / Double(sorted.count)
        let median = Self.percentile(sorted: sorted, p: 0.5)
        let p90 = Self.percentile(sorted: sorted, p: 0.9)
        let maxError = sorted[sorted.count - 1]
        let hitRate = displayChecks > 0 ? Double(displayHits) / Double(displayChecks) : nil
        let sortedRatios = shortSideRatios.sorted()
        let medianRatio = sortedRatios.isEmpty ? nil : Self.percentile(sorted: sortedRatios, p: 0.5)
        let p90Ratio = sortedRatios.isEmpty ? nil : Self.percentile(sorted: sortedRatios, p: 0.9)

        return GazeEvaluationMetrics(
            sampleCount: sorted.count,
            meanError: mean,
            medianError: median,
            p90Error: p90,
            maxError: maxError,
            displayHitRate: hitRate,
            medianShortSideRatio: medianRatio,
            p90ShortSideRatio: p90Ratio
        )
    }

    // MARK: - Feature Extraction Helpers

    private static func extractHeadFeatures(from sample: FaceFeatureSample) -> [Double]? {
        guard let yaw = sample.headPose.yaw,
              let pitch = sample.headPose.pitch,
              let roll = sample.headPose.roll else {
            return nil
        }
        let center = sample.faceCenter
        let size = sample.faceSize
        let values = [yaw, pitch, roll, center.x, center.y, size.width, size.height]
        guard values.allSatisfy(\.isFinite) else {
            return nil
        }
        return values
    }

    private static func extractBinocularPupil(from sample: FaceFeatureSample) -> NormalizedPoint? {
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

    private static func sanitize(_ point: NormalizedPoint?) -> NormalizedPoint? {
        guard let point, point.x.isFinite, point.y.isFinite else { return nil }
        return point
    }

    private static func meanAndScale(values: [Double]) -> (mean: Double, scale: Double) {
        guard !values.isEmpty else { return (0, 0) }
        let n = Double(values.count)
        let mean = values.reduce(0, +) / n
        let variance = values.reduce(0.0) { partial, value in
            let diff = value - mean
            return partial + diff * diff
        } / n
        let std = sqrt(variance)
        return (mean, std >= RidgeRegression.minimumStandardDeviation ? std : 0)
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
