import Foundation

/// 複数顔が検出された場合に、最も大きくかつ中央に近い1名を選ぶロジック。
public enum PrimaryFaceSelector {
    /// 顔バウンディングボックスに対する採用スコア。
    ///
    /// 面積に中央近接度 `1 - distanceFromCenter` を掛け合わせる。
    /// 正規化座標空間 `[0, 1]^2` の中心 `(0.5, 0.5)` からの最大距離は `sqrt(0.5) ≒ 0.7071` のため、
    /// 画面端でも中央近接度は正の値を保ち、面積の比較が破綻しない。
    public static func score(for boundingBox: NormalizedRect) -> Double {
        let area = boundingBox.area
        guard area > 0 else { return 0 }
        let center = boundingBox.center
        let distanceFromCenter = hypot(center.x - 0.5, center.y - 0.5)
        guard distanceFromCenter.isFinite else { return 0 }
        let centrality = max(0.0, 1.0 - distanceFromCenter)
        return area * centrality
    }

    /// 候補一覧から主対象となる1名を選ぶ。有効な顔がなければ nil。
    public static func selectPrimary(from samples: [FaceFeatureSample]) -> FaceFeatureSample? {
        var bestSample: FaceFeatureSample?
        var bestScore: Double = 0

        for sample in samples {
            let currentScore = score(for: sample.boundingBox)
            guard currentScore > 0 else { continue }

            if let existing = bestSample {
                if currentScore > bestScore ||
                    (currentScore == bestScore && sample.confidence > existing.confidence) {
                    bestSample = sample
                    bestScore = currentScore
                }
            } else {
                bestSample = sample
                bestScore = currentScore
            }
        }

        return bestSample
    }
}

/// 顔追跡の状態。
public enum FaceTrackingState: Equatable, Sendable {
    /// 顔を検出し追跡中（短い欠損中は直近サンプルを維持）。
    case tracking(FaceFeatureSample)
    /// 一定時間以上、顔が検出できない推定不能状態。
    case noFace
}

/// 顔追跡状態の更新結果。
public struct FaceTrackingUpdate: Equatable, Sendable {
    public let state: FaceTrackingState
    /// 呼び出し元へ通知すべき変化があったかどうか（新しいサンプル受信または `.noFace` 遷移）。
    public let shouldNotify: Bool
    /// 今回の更新で `.noFace` へ遷移したかどうか。
    public let didTransitionToNoFace: Bool

    public init(
        state: FaceTrackingState,
        shouldNotify: Bool,
        didTransitionToNoFace: Bool
    ) {
        self.state = state
        self.shouldNotify = shouldNotify
        self.didTransitionToNoFace = didTransitionToNoFace
    }
}

/// 顔の未検出タイムアウト（デフォルト 500ms）を管理する状態機械。
///
/// 顔が検出できない状態が `noFaceTimeout` 以上連続した場合に `.noFace` へ遷移する。
/// タイムアウト未満の一瞬の欠損は直近の `.tracking` 状態を維持する。
public struct FaceTrackingStateMachine: Sendable {
    public static let defaultNoFaceTimeout: TimeInterval = 0.5

    public let noFaceTimeout: TimeInterval
    public private(set) var state: FaceTrackingState = .noFace
    private var missingSince: TimeInterval?

    public init(noFaceTimeout: TimeInterval = defaultNoFaceTimeout) {
        self.noFaceTimeout = max(0, noFaceTimeout)
    }

    /// フレーム解析結果（主対象1名または未検出）を反映する。
    @discardableResult
    public mutating func ingest(
        sample: FaceFeatureSample?,
        at timestamp: TimeInterval
    ) -> FaceTrackingUpdate {
        if let sample {
            missingSince = nil
            state = .tracking(sample)
            return FaceTrackingUpdate(
                state: state,
                shouldNotify: true,
                didTransitionToNoFace: false
            )
        }

        switch state {
        case .noFace:
            return FaceTrackingUpdate(
                state: .noFace,
                shouldNotify: false,
                didTransitionToNoFace: false
            )
        case .tracking:
            let start = missingSince ?? timestamp
            missingSince = start
            let elapsed = max(0, timestamp - start)
            if elapsed >= noFaceTimeout {
                missingSince = nil
                state = .noFace
                return FaceTrackingUpdate(
                    state: .noFace,
                    shouldNotify: true,
                    didTransitionToNoFace: true
                )
            }
            return FaceTrackingUpdate(
                state: state,
                shouldNotify: false,
                didTransitionToNoFace: false
            )
        }
    }

    /// 一時停止・停止・カメラ切替時に状態を初期化する。
    @discardableResult
    public mutating func reset() -> FaceTrackingUpdate {
        let wasTracking: Bool
        if case .tracking = state {
            wasTracking = true
        } else {
            wasTracking = false
        }
        missingSince = nil
        state = .noFace
        return FaceTrackingUpdate(
            state: .noFace,
            shouldNotify: wasTracking,
            didTransitionToNoFace: wasTracking
        )
    }
}

/// フレーム処理の最大 FPS を制限するスロットラ。
///
/// ハードウェア側で低 FPS を設定できない Web カメラでも、Vision 解析の頻度を
/// 目標 FPS（目安 10〜15fps）以下に抑える。
public struct FrameRateLimiter: Sendable {
    public let targetFPS: Double
    public var minInterval: TimeInterval { 1.0 / targetFPS }
    private var lastAcceptedTimestamp: TimeInterval?
    private static let epsilon: TimeInterval = 1e-6

    public init(targetFPS: Double = 15.0) {
        self.targetFPS = targetFPS.isFinite && targetFPS > 0 ? targetFPS : 15.0
    }

    public mutating func shouldProcess(timestamp: TimeInterval) -> Bool {
        guard timestamp.isFinite else { return false }
        guard let last = lastAcceptedTimestamp else {
            lastAcceptedTimestamp = timestamp
            return true
        }
        if timestamp < last {
            lastAcceptedTimestamp = timestamp
            return true
        }
        if timestamp - last + Self.epsilon >= minInterval {
            lastAcceptedTimestamp = timestamp
            return true
        }
        return false
    }

    public mutating func reset() {
        lastAcceptedTimestamp = nil
    }
}
