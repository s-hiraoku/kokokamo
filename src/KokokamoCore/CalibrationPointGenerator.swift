import Foundation

/// 3×3 キャリブレーション格子上の位置（左上原点、行 0..2 / 列 0..2）。
public struct CalibrationGridPosition: Hashable, Codable, Sendable {
    public let row: Int
    public let column: Int

    public init(row: Int, column: Int) {
        self.row = row
        self.column = column
    }

    public var isCenter: Bool {
        row == 1 && column == 1
    }

    public static let center = CalibrationGridPosition(row: 1, column: 1)

    /// 3×3 の全 9 格子位置（行優先）。
    public static let allGridPositions: [CalibrationGridPosition] = {
        var positions: [CalibrationGridPosition] = []
        positions.reserveCapacity(9)
        for row in 0..<3 {
            for column in 0..<3 {
                positions.append(CalibrationGridPosition(row: row, column: column))
            }
        }
        return positions
    }()
}

/// キャリブレーション中にユーザーへ提示する 1 つの注視点。
public struct CalibrationTargetPoint: Hashable, Codable, Sendable {
    /// 対象ディスプレイの永続 UUID。
    public let displayUUID: String
    /// セッション内でのディスプレイ順（0 始まり）。
    public let displayIndex: Int
    /// セッション対象の全ディスプレイ数。
    public let displayCount: Int
    /// 当該ディスプレイ内での点順（0 始まり、0 が必ず中央）。
    public let pointIndexInDisplay: Int
    /// 1 ディスプレイあたりの点数（常に 9）。
    public let pointsPerDisplay: Int
    /// 全ディスプレイを通した点順（0 始まり）。
    public let overallIndex: Int
    /// 全ディスプレイ合計の点数。
    public let totalPoints: Int
    /// 3×3 格子上の位置。
    public let gridPosition: CalibrationGridPosition
    /// Quartz グローバル座標系での注視点座標（ポイント単位）。
    public let point: QuartzPoint

    public init(
        displayUUID: String,
        displayIndex: Int,
        displayCount: Int,
        pointIndexInDisplay: Int,
        pointsPerDisplay: Int,
        overallIndex: Int,
        totalPoints: Int,
        gridPosition: CalibrationGridPosition,
        point: QuartzPoint
    ) {
        self.displayUUID = displayUUID
        self.displayIndex = displayIndex
        self.displayCount = displayCount
        self.pointIndexInDisplay = pointIndexInDisplay
        self.pointsPerDisplay = pointsPerDisplay
        self.overallIndex = overallIndex
        self.totalPoints = totalPoints
        self.gridPosition = gridPosition
        self.point = point
    }

    /// UI 表示用の 1 始まり画面番号。
    public var displayNumber: Int { displayIndex + 1 }
    /// UI 表示用の 1 始まり画面内点番号。
    public var pointNumberInDisplay: Int { pointIndexInDisplay + 1 }
    /// UI 表示用の 1 始まり全体点番号。
    public var overallNumber: Int { overallIndex + 1 }
}

/// マルチディスプレイ対応の 3×3 キャリブレーション点生成器。
///
/// 各ディスプレイに対して画面端から内側（デフォルト各辺 9% マージン）の 3×3 の 9 点を
/// Quartz グローバル座標で生成する。各画面とも中央点 `(1, 1)` を先頭に配置し、
/// 残りの 8 点をランダム順に並べる。
public enum CalibrationPointGenerator {
    /// 各辺からの内側マージン比率（デフォルト 9%、仕様目安 8〜10% の中央値）。
    public static let defaultMarginFraction: Double = 0.09
    public static let minimumMarginFraction: Double = 0.01
    public static let maximumMarginFraction: Double = 0.45
    public static let gridDimension: Int = 3
    public static let pointsPerDisplay: Int = gridDimension * gridDimension

    /// 有効なディスプレイを安定した提示順（メイン画面を先頭、その後は座標昇順）に並べる。
    public static func orderedDisplays(from displays: [DisplayInfo]) -> [DisplayInfo] {
        displays
            .filter { !$0.frame.isEmpty }
            .sorted { lhs, rhs in
                if lhs.isMain != rhs.isMain {
                    return lhs.isMain
                }
                if lhs.frame.x != rhs.frame.x {
                    return lhs.frame.x < rhs.frame.x
                }
                if lhs.frame.y != rhs.frame.y {
                    return lhs.frame.y < rhs.frame.y
                }
                return lhs.uuid.uppercased() < rhs.uuid.uppercased()
            }
    }

    /// システム乱数生成器を使って全ディスプレイ分の 9 点キャリブレーション列を生成する。
    public static func generate(
        for displays: [DisplayInfo],
        marginFraction: Double = defaultMarginFraction
    ) -> [CalibrationTargetPoint] {
        var rng = SystemRandomNumberGenerator()
        return generate(for: displays, marginFraction: marginFraction, using: &rng)
    }

    /// 任意の乱数生成器を使って全ディスプレイ分の 9 点キャリブレーション列を生成する（テストで決定的実行可能）。
    public static func generate<RNG: RandomNumberGenerator>(
        for displays: [DisplayInfo],
        marginFraction: Double = defaultMarginFraction,
        using rng: inout RNG
    ) -> [CalibrationTargetPoint] {
        let validDisplays = orderedDisplays(from: displays)
        guard !validDisplays.isEmpty else { return [] }

        let clampedMargin = sanitizeMarginFraction(marginFraction)
        let displayCount = validDisplays.count
        let totalPoints = displayCount * pointsPerDisplay
        let outerPositions = CalibrationGridPosition.allGridPositions.filter { !$0.isCenter }

        var targets: [CalibrationTargetPoint] = []
        targets.reserveCapacity(totalPoints)

        for (displayIndex, display) in validDisplays.enumerated() {
            let frame = display.frame
            let marginX = frame.width * clampedMargin
            let marginY = frame.height * clampedMargin

            let xs = [
                frame.minX + marginX,
                frame.minX + frame.width * 0.5,
                frame.maxX - marginX,
            ]
            let ys = [
                frame.minY + marginY,
                frame.minY + frame.height * 0.5,
                frame.maxY - marginY,
            ]

            var shuffledOuter = outerPositions
            shuffledOuter.shuffle(using: &rng)
            let orderedPositions = [CalibrationGridPosition.center] + shuffledOuter

            for (pointIndex, gridPos) in orderedPositions.enumerated() {
                let overallIndex = displayIndex * pointsPerDisplay + pointIndex
                let quartzPoint = QuartzPoint(
                    x: xs[gridPos.column],
                    y: ys[gridPos.row]
                )
                targets.append(
                    CalibrationTargetPoint(
                        displayUUID: display.uuid,
                        displayIndex: displayIndex,
                        displayCount: displayCount,
                        pointIndexInDisplay: pointIndex,
                        pointsPerDisplay: pointsPerDisplay,
                        overallIndex: overallIndex,
                        totalPoints: totalPoints,
                        gridPosition: gridPos,
                        point: quartzPoint
                    )
                )
            }
        }

        return targets
    }

    private static func sanitizeMarginFraction(_ raw: Double) -> Double {
        guard raw.isFinite else { return defaultMarginFraction }
        return min(max(raw, minimumMarginFraction), maximumMarginFraction)
    }
}
