import Foundation

/// 推定座標（Quartz グローバル座標）の時間方向平滑化フィルタの共通インターフェース。
public protocol GazeTemporalFiltering: Sendable {
    var lastOutput: QuartzPoint? { get }
    mutating func filter(_ point: QuartzPoint, at timestamp: TimeInterval) -> QuartzPoint
    mutating func reset()
}

/// One Euro Filter のパラメータ設定。
///
/// 静止時は低いカットオフ周波数（`minCutoff`）でジッターを強く抑え、
/// 視線移動時は速度に応じてカットオフ周波数を上げる（`beta`）ことで追従遅延を抑える。
public struct OneEuroFilterConfiguration: Hashable, Codable, Sendable {
    /// 静止時の最小カットオフ周波数（Hz）。小さいほど平滑化が強い。
    public let minCutoff: Double
    /// 速度係数（1 / ポイント）。大きいほど素早い移動への追従が速い。
    public let beta: Double
    /// 速度（微分値）推定用のカットオフ周波数（Hz）。
    public let derivativeCutoff: Double
    /// この秒数以上フレーム間隔が空いた場合、未検出復帰とみなしてフィルタ状態を自動初期化する。`nil` で無効。
    public let resetAfterGap: TimeInterval?

    public init(
        minCutoff: Double = 1.0,
        beta: Double = 0.002,
        derivativeCutoff: Double = 1.0,
        resetAfterGap: TimeInterval? = FaceTrackingStateMachine.defaultNoFaceTimeout
    ) {
        self.minCutoff = minCutoff.isFinite && minCutoff > 0 ? minCutoff : 1.0
        self.beta = beta.isFinite && beta >= 0 ? beta : 0.0
        self.derivativeCutoff = derivativeCutoff.isFinite && derivativeCutoff > 0 ? derivativeCutoff : 1.0
        if let resetAfterGap, resetAfterGap.isFinite, resetAfterGap > 0 {
            self.resetAfterGap = resetAfterGap
        } else {
            self.resetAfterGap = nil
        }
    }
}

/// Quartz 座標（2 次元）向けの One Euro Filter。
public struct OneEuroPointFilter: GazeTemporalFiltering, Equatable, Sendable {
    public let configuration: OneEuroFilterConfiguration
    public private(set) var lastOutput: QuartzPoint?

    private var lastTimestamp: TimeInterval?
    private var lastDerivativeX: Double = 0
    private var lastDerivativeY: Double = 0

    public init(configuration: OneEuroFilterConfiguration = OneEuroFilterConfiguration()) {
        self.configuration = configuration
    }

    public mutating func filter(_ point: QuartzPoint, at timestamp: TimeInterval) -> QuartzPoint {
        guard point.x.isFinite, point.y.isFinite, timestamp.isFinite else {
            return lastOutput ?? point
        }

        guard let previousPoint = lastOutput, let previousTimestamp = lastTimestamp else {
            initialize(with: point, at: timestamp)
            return point
        }

        let dt = timestamp - previousTimestamp
        if dt < 0 {
            initialize(with: point, at: timestamp)
            return point
        }
        if let gap = configuration.resetAfterGap, dt >= gap {
            initialize(with: point, at: timestamp)
            return point
        }
        if dt == 0 {
            return previousPoint
        }

        let rawDx = (point.x - previousPoint.x) / dt
        let rawDy = (point.y - previousPoint.y) / dt

        let alphaD = Self.smoothingFactor(cutoff: configuration.derivativeCutoff, dt: dt)
        let smoothedDx = Self.lowPass(current: rawDx, previous: lastDerivativeX, alpha: alphaD)
        let smoothedDy = Self.lowPass(current: rawDy, previous: lastDerivativeY, alpha: alphaD)

        let cutoffX = configuration.minCutoff + configuration.beta * abs(smoothedDx)
        let cutoffY = configuration.minCutoff + configuration.beta * abs(smoothedDy)

        let alphaX = Self.smoothingFactor(cutoff: cutoffX, dt: dt)
        let alphaY = Self.smoothingFactor(cutoff: cutoffY, dt: dt)

        let filteredX = Self.lowPass(current: point.x, previous: previousPoint.x, alpha: alphaX)
        let filteredY = Self.lowPass(current: point.y, previous: previousPoint.y, alpha: alphaY)

        let output = QuartzPoint(x: filteredX, y: filteredY)
        lastOutput = output
        lastTimestamp = timestamp
        lastDerivativeX = smoothedDx
        lastDerivativeY = smoothedDy
        return output
    }

    public mutating func reset() {
        lastOutput = nil
        lastTimestamp = nil
        lastDerivativeX = 0
        lastDerivativeY = 0
    }

    private mutating func initialize(with point: QuartzPoint, at timestamp: TimeInterval) {
        lastOutput = point
        lastTimestamp = timestamp
        lastDerivativeX = 0
        lastDerivativeY = 0
    }

    private static func smoothingFactor(cutoff: Double, dt: TimeInterval) -> Double {
        let twoPiFcDt = 2.0 * Double.pi * cutoff * dt
        return twoPiFcDt / (1.0 + twoPiFcDt)
    }

    private static func lowPass(current: Double, previous: Double, alpha: Double) -> Double {
        alpha * current + (1.0 - alpha) * previous
    }
}

/// Quartz 座標（2 次元）向けの指数移動平均（EMA）フィルタ。
public struct ExponentialMovingAverageFilter: GazeTemporalFiltering, Equatable, Sendable {
    /// 新しい観測値に与える重み（`(0, 1]`）。小さいほど平滑化が強い。
    public let alpha: Double
    /// この秒数以上フレーム間隔が空いた場合、未検出復帰とみなしてフィルタ状態を自動初期化する。`nil` で無効。
    public let resetAfterGap: TimeInterval?
    public private(set) var lastOutput: QuartzPoint?

    private var lastTimestamp: TimeInterval?

    public init(
        alpha: Double = 0.3,
        resetAfterGap: TimeInterval? = FaceTrackingStateMachine.defaultNoFaceTimeout
    ) {
        if alpha.isFinite, alpha > 0, alpha <= 1 {
            self.alpha = alpha
        } else {
            self.alpha = 0.3
        }
        if let resetAfterGap, resetAfterGap.isFinite, resetAfterGap > 0 {
            self.resetAfterGap = resetAfterGap
        } else {
            self.resetAfterGap = nil
        }
    }

    public mutating func filter(_ point: QuartzPoint, at timestamp: TimeInterval) -> QuartzPoint {
        guard point.x.isFinite, point.y.isFinite, timestamp.isFinite else {
            return lastOutput ?? point
        }

        guard let previousPoint = lastOutput, let previousTimestamp = lastTimestamp else {
            lastOutput = point
            lastTimestamp = timestamp
            return point
        }

        let dt = timestamp - previousTimestamp
        if dt < 0 {
            lastOutput = point
            lastTimestamp = timestamp
            return point
        }
        if let gap = resetAfterGap, dt >= gap {
            lastOutput = point
            lastTimestamp = timestamp
            return point
        }

        let output = QuartzPoint(
            x: alpha * point.x + (1.0 - alpha) * previousPoint.x,
            y: alpha * point.y + (1.0 - alpha) * previousPoint.y
        )
        lastOutput = output
        lastTimestamp = timestamp
        return output
    }

    public mutating func reset() {
        lastOutput = nil
        lastTimestamp = nil
    }
}

/// 1 フレーム分の視線推定結果（生推定と平滑化後）。
public struct GazeEstimationOutput: Equatable, Sendable {
    public let rawPoint: QuartzPoint
    public let smoothedPoint: QuartzPoint
    public let timestamp: TimeInterval

    public init(
        rawPoint: QuartzPoint,
        smoothedPoint: QuartzPoint,
        timestamp: TimeInterval
    ) {
        self.rawPoint = rawPoint
        self.smoothedPoint = smoothedPoint
        self.timestamp = timestamp
    }
}

/// 学習済みモデルと時間平滑化フィルタを統合し、`FaceTrackingState` から視線座標を推定する。
///
/// 顔未検出（`.noFace`）やモデル切替・明示的リセット時にフィルタ状態を確実に初期化する。
public struct GazeEstimator: Sendable {
    public private(set) var model: GazeEstimationModel?
    private var filter: any GazeTemporalFiltering

    public var lastSmoothedPoint: QuartzPoint? {
        filter.lastOutput
    }

    public init(
        model: GazeEstimationModel? = nil,
        filter: any GazeTemporalFiltering = OneEuroPointFilter()
    ) {
        self.model = model
        self.filter = filter
    }

    /// モデルを差し替え、旧モデルの平滑化履歴が残らないようフィルタを初期化する。
    public mutating func setModel(_ model: GazeEstimationModel?) {
        self.model = model
        filter.reset()
    }

    /// 永続ストアの照合結果を反映する。未キャリブレーション時はモデルを解除しフィルタを初期化する。
    @discardableResult
    public mutating func applyCalibration(_ lookupResult: CalibrationLookupResult) throws -> Bool {
        switch lookupResult {
        case .calibrated(let record):
            setModel(try record.makeModel())
            return true
        case .uncalibrated:
            setModel(nil)
            return false
        }
    }

    /// フィルタ状態を明示的に初期化する。
    public mutating func resetFilter() {
        filter.reset()
    }

    /// 顔追跡状態を処理して視線座標を返す。`.noFace` を受け取った時点でフィルタを初期化する。
    public mutating func process(_ trackingState: FaceTrackingState) -> GazeEstimationOutput? {
        switch trackingState {
        case .noFace:
            filter.reset()
            return nil
        case .tracking(let sample):
            guard let model, let raw = model.predict(from: sample) else {
                return nil
            }
            let smoothed = filter.filter(raw, at: sample.timestamp)
            return GazeEstimationOutput(
                rawPoint: raw,
                smoothedPoint: smoothed,
                timestamp: sample.timestamp
            )
        }
    }
}
