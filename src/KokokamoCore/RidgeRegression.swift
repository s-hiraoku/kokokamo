import Foundation

/// 対称正定値行列の Cholesky 分解と、特徴量標準化＋異方性 L2 正則化付きリッジ回帰。
enum RidgeRegression {
    struct FittedModel: Equatable, Sendable {
        let featureMeans: [Double]
        let featureScales: [Double]
        let weights: [Double]
        let bias: Double
    }

    enum SolverError: Error, Equatable, Sendable {
        case emptyDataset
        case inconsistentFeatureCount
        case invalidPenaltyCount
        case invalidPenaltyValue
        case nonFiniteInput
        case numericalInstability
    }

    /// ゼロ分散とみなす標準偏差の下限。これ未満の特徴量は定数扱いとし、重みを 0 に固定する。
    static let minimumStandardDeviation: Double = 1e-6

    /// 特徴量行列 `features`（N × P）と目的変数 `targets`（N）から、
    /// 各特徴量ごとの正則化係数 `penalties`（P）を用いてリッジ回帰モデルを学習する。
    ///
    /// - 特徴量は平均 0・標準偏差 1 に標準化してから解く（定数特徴量は 0 固定）。
    /// - 切片（バイアス）には正則化をかけない。
    /// - `minimumScales`（P）を指定すると、定数でない特徴量の標準偏差をその値以上に切り上げる。
    static func fit(
        features: [[Double]],
        targets: [Double],
        penalties: [Double],
        minimumScales: [Double]? = nil
    ) throws -> FittedModel {
        let sampleCount = features.count
        guard sampleCount > 0, targets.count == sampleCount else {
            throw SolverError.emptyDataset
        }

        let featureCount = penalties.count
        guard featureCount > 0 else {
            throw SolverError.invalidPenaltyCount
        }
        for penalty in penalties {
            guard penalty.isFinite, penalty > 0 else {
                throw SolverError.invalidPenaltyValue
            }
        }
        let scaleFloors = minimumScales ?? [Double](repeating: 0, count: featureCount)
        guard scaleFloors.count == featureCount else {
            throw SolverError.inconsistentFeatureCount
        }
        for row in features {
            guard row.count == featureCount else {
                throw SolverError.inconsistentFeatureCount
            }
            for value in row where !value.isFinite {
                throw SolverError.nonFiniteInput
            }
        }
        for target in targets where !target.isFinite {
            throw SolverError.nonFiniteInput
        }

        let n = Double(sampleCount)

        // 1. 各特徴量の平均と標準偏差を計算する。
        var means = [Double](repeating: 0, count: featureCount)
        for row in features {
            for j in 0..<featureCount {
                means[j] += row[j]
            }
        }
        for j in 0..<featureCount {
            means[j] /= n
        }

        var scales = [Double](repeating: 0, count: featureCount)
        for row in features {
            for j in 0..<featureCount {
                let diff = row[j] - means[j]
                scales[j] += diff * diff
            }
        }
        for j in 0..<featureCount {
            let std = sqrt(scales[j] / n)
            scales[j] = std >= minimumStandardDeviation ? max(std, scaleFloors[j]) : 0
        }

        // 2. 標準化済み設計行列 Z を構築する。
        var standardized = [[Double]](
            repeating: [Double](repeating: 0, count: featureCount),
            count: sampleCount
        )
        for i in 0..<sampleCount {
            for j in 0..<featureCount where scales[j] > 0 {
                standardized[i][j] = (features[i][j] - means[j]) / scales[j]
            }
        }

        // 3. 切片は標準化後の特徴量平均が 0 のため、目的変数の標本平均と一致する。
        let bias = targets.reduce(0, +) / n

        // 4. 正規方程式 (Z^T Z + diag(penalties)) w = Z^T (y - bias) を組み立てる。
        var normalMatrix = [Double](repeating: 0, count: featureCount * featureCount)
        var rhs = [Double](repeating: 0, count: featureCount)

        for i in 0..<sampleCount {
            let row = standardized[i]
            let centeredTarget = targets[i] - bias
            for r in 0..<featureCount {
                let zr = row[r]
                if zr == 0 { continue }
                rhs[r] += zr * centeredTarget
                let rowOffset = r * featureCount
                for c in 0...r {
                    normalMatrix[rowOffset + c] += zr * row[c]
                }
            }
        }

        // 対称成分を埋め、対角に正則化ペナルティを加える。
        for r in 0..<featureCount {
            normalMatrix[r * featureCount + r] += penalties[r]
            for c in 0..<r {
                normalMatrix[c * featureCount + r] = normalMatrix[r * featureCount + c]
            }
        }

        let weights = try solveSymmetricPositiveDefinite(
            matrix: normalMatrix,
            dimension: featureCount,
            rhs: rhs
        )

        guard bias.isFinite, weights.allSatisfy(\.isFinite) else {
            throw SolverError.numericalInstability
        }

        return FittedModel(
            featureMeans: means,
            featureScales: scales,
            weights: weights,
            bias: bias
        )
    }

    /// 対称正定値行列 A (dimension × dimension) について A x = b を Cholesky 分解で解く。
    static func solveSymmetricPositiveDefinite(
        matrix: [Double],
        dimension n: Int,
        rhs: [Double]
    ) throws -> [Double] {
        guard n > 0, matrix.count == n * n, rhs.count == n else {
            throw SolverError.numericalInstability
        }

        var lower = [Double](repeating: 0, count: n * n)

        // A = L L^T
        for i in 0..<n {
            for j in 0...i {
                var sum = matrix[i * n + j]
                for k in 0..<j {
                    sum -= lower[i * n + k] * lower[j * n + k]
                }

                if i == j {
                    guard sum.isFinite, sum > 1e-15 else {
                        throw SolverError.numericalInstability
                    }
                    lower[i * n + j] = sqrt(sum)
                } else {
                    let diag = lower[j * n + j]
                    guard diag.isFinite, diag > 1e-15 else {
                        throw SolverError.numericalInstability
                    }
                    lower[i * n + j] = sum / diag
                }
            }
        }

        // 前進代入: L y = b
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var sum = rhs[i]
            for k in 0..<i {
                sum -= lower[i * n + k] * y[k]
            }
            let value = sum / lower[i * n + i]
            guard value.isFinite else {
                throw SolverError.numericalInstability
            }
            y[i] = value
        }

        // 後退代入: L^T x = y
        var x = [Double](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = y[i]
            for k in (i + 1)..<n {
                sum -= lower[k * n + i] * x[k]
            }
            let value = sum / lower[i * n + i]
            guard value.isFinite else {
                throw SolverError.numericalInstability
            }
            x[i] = value
        }

        return x
    }
}
