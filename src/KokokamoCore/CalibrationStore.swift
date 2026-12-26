import Foundation

/// キャリブレーションデータの永続保存キー（カメラ識別子 × 画面構成スナップショット）。
public struct CalibrationKey: Hashable, Codable, Sendable {
    public let cameraID: CameraIdentifier
    public let displayConfiguration: DisplayConfigurationFingerprint

    public init(
        cameraID: CameraIdentifier,
        displayConfiguration: DisplayConfigurationFingerprint
    ) {
        self.cameraID = cameraID
        self.displayConfiguration = displayConfiguration
    }

    public init(cameraID: CameraIdentifier, displays: [DisplayInfo]) {
        self.init(
            cameraID: cameraID,
            displayConfiguration: DisplayConfigurationFingerprint(displays)
        )
    }
}

/// 永続化するキャリブレーションのメタデータ。生の特徴量履歴や映像・画像は一切保持しない。
public struct CalibrationMetadata: Hashable, Codable, Sendable {
    public let createdAt: Date
    public let modelMode: GazeModelMode
    public let calibrationPointCount: Int
    public let validationMetrics: GazeEvaluationMetrics?
    /// 比較検証用（頭のみモデル）の検証誤差指標。
    public let headOnlyValidationMetrics: GazeEvaluationMetrics?
    /// 検証点測定を実施した日時。
    public let validationMeasuredAt: Date?

    public init(
        createdAt: Date = Date(),
        modelMode: GazeModelMode,
        calibrationPointCount: Int,
        validationMetrics: GazeEvaluationMetrics? = nil,
        headOnlyValidationMetrics: GazeEvaluationMetrics? = nil,
        validationMeasuredAt: Date? = nil
    ) {
        self.createdAt = createdAt
        self.modelMode = modelMode
        self.calibrationPointCount = calibrationPointCount
        self.validationMetrics = validationMetrics
        self.headOnlyValidationMetrics = headOnlyValidationMetrics
        self.validationMeasuredAt = validationMeasuredAt
    }

    /// 指定した推定モードに対応する検証誤差指標を返す。
    public func validationMetrics(for mode: GazeModelMode) -> GazeEvaluationMetrics? {
        switch mode {
        case .headOnly:
            if let headOnlyValidationMetrics {
                return headOnlyValidationMetrics
            }
            return modelMode == .headOnly ? validationMetrics : nil
        case .headAndPupil:
            return modelMode == .headAndPupil ? validationMetrics : nil
        }
    }

    /// 指定した推定モードに対応する候補表示範囲の計算材料（`UIElementSearchRequest.validationErrorMargin`）を返す。
    public func recommendedSearchErrorMargin(for mode: GazeModelMode) -> Double? {
        validationMetrics(for: mode)?.recommendedSearchErrorMargin
    }

    /// 候補表示範囲の計算材料（`UIElementSearchRequest.validationErrorMargin`）として参照する測定ズレ（主モデル基準）。
    public var recommendedSearchErrorMargin: Double? {
        recommendedSearchErrorMargin(for: modelMode)
    }

    /// 測定された検証誤差でメタデータを更新したコピーを返す。
    public func updatingValidationMetrics(
        _ validationMetrics: GazeEvaluationMetrics?,
        headOnlyValidationMetrics: GazeEvaluationMetrics? = nil,
        measuredAt: Date? = Date()
    ) -> CalibrationMetadata {
        CalibrationMetadata(
            createdAt: createdAt,
            modelMode: modelMode,
            calibrationPointCount: calibrationPointCount,
            validationMetrics: validationMetrics,
            headOnlyValidationMetrics: headOnlyValidationMetrics ?? self.headOnlyValidationMetrics,
            validationMeasuredAt: measuredAt
        )
    }
}

/// 1 つのカメラ × 画面構成に対応する保存済みキャリブレーションデータ。
public struct CalibrationRecord: Hashable, Codable, Sendable {
    public static let currentSchemaVersion: Int = 1

    public let schemaVersion: Int
    public let key: CalibrationKey
    public let modelParameters: GazeModelParameters
    /// 比較検証用（頭のみモデル）のパラメータ。`modelParameters` が `.headAndPupil` のときに併せて保存する。
    public let headOnlyModelParameters: GazeModelParameters?
    public let metadata: CalibrationMetadata

    public init(
        schemaVersion: Int = currentSchemaVersion,
        key: CalibrationKey,
        modelParameters: GazeModelParameters,
        headOnlyModelParameters: GazeModelParameters? = nil,
        metadata: CalibrationMetadata
    ) {
        self.schemaVersion = schemaVersion
        self.key = key
        self.modelParameters = modelParameters
        self.headOnlyModelParameters = headOnlyModelParameters
        self.metadata = metadata
    }

    /// 学習済みモデルとメタデータからレコードを組み立てる。
    public init(
        key: CalibrationKey,
        model: GazeEstimationModel,
        headOnlyModel: GazeEstimationModel? = nil,
        calibrationPointCount: Int,
        validationMetrics: GazeEvaluationMetrics? = nil,
        headOnlyValidationMetrics: GazeEvaluationMetrics? = nil,
        validationMeasuredAt: Date? = nil,
        createdAt: Date = Date()
    ) {
        self.init(
            schemaVersion: Self.currentSchemaVersion,
            key: key,
            modelParameters: model.parameters,
            headOnlyModelParameters: headOnlyModel?.parameters,
            metadata: CalibrationMetadata(
                createdAt: createdAt,
                modelMode: model.mode,
                calibrationPointCount: calibrationPointCount,
                validationMetrics: validationMetrics,
                headOnlyValidationMetrics: headOnlyValidationMetrics,
                validationMeasuredAt: validationMeasuredAt
            )
        )
    }

    /// 測定された検証誤差をメタデータへ反映した新しいレコードを返す。
    public func updatingValidationMetrics(
        _ validationMetrics: GazeEvaluationMetrics?,
        headOnlyValidationMetrics: GazeEvaluationMetrics? = nil,
        measuredAt: Date? = Date()
    ) -> CalibrationRecord {
        CalibrationRecord(
            schemaVersion: schemaVersion,
            key: key,
            modelParameters: modelParameters,
            headOnlyModelParameters: headOnlyModelParameters,
            metadata: metadata.updatingValidationMetrics(
                validationMetrics,
                headOnlyValidationMetrics: headOnlyValidationMetrics,
                measuredAt: measuredAt
            )
        )
    }

    /// 保存済みパラメータから推論用モデルを復元する。
    public func makeModel() throws -> GazeEstimationModel {
        try GazeEstimationModel(parameters: modelParameters)
    }

    /// 比較検証用の頭のみモデルを復元する。主モデル自体が `.headOnly` の場合はそれを返す。
    public func makeHeadOnlyModel() throws -> GazeEstimationModel? {
        if let headOnlyModelParameters {
            return try GazeEstimationModel(parameters: headOnlyModelParameters)
        }
        if modelParameters.mode == .headOnly {
            return try GazeEstimationModel(parameters: modelParameters)
        }
        return nil
    }
}

/// キャリブレーションデータの照合結果。
public enum CalibrationLookupResult: Equatable, Sendable {
    /// 現在のカメラ × 画面構成に一致する保存済みキャリブレーションが見つかった。
    case calibrated(CalibrationRecord)
    /// 一致するキャリブレーションが存在しない未キャリブレーション状態。
    case uncalibrated

    public var record: CalibrationRecord? {
        if case .calibrated(let record) = self {
            return record
        }
        return nil
    }

    public var isCalibrated: Bool {
        record != nil
    }
}

/// キャリブレーション永続化のエラー。
public enum CalibrationStoreError: Error, Equatable, Sendable {
    case invalidModelParameters
    case unsupportedSchemaVersion(Int)
    case encodingFailed(String)
    case decodingFailed(String)
    case ioFailed(String)
}

/// キャリブレーションデータの永続ストアインターフェース。
public protocol CalibrationStoring: Sendable {
    func save(_ record: CalibrationRecord) throws
    func load(for key: CalibrationKey) throws -> CalibrationLookupResult
    func allRecords() throws -> [CalibrationRecord]
    @discardableResult
    func delete(for key: CalibrationKey) throws -> Bool
    func deleteAll() throws
}

public extension CalibrationStoring {
    func load(
        cameraID: CameraIdentifier,
        displays: [DisplayInfo]
    ) throws -> CalibrationLookupResult {
        try load(for: CalibrationKey(cameraID: cameraID, displays: displays))
    }
}

/// `Application Support/kokokamo/` 配下に JSON 形式でキャリブレーションを保存するストア。
///
/// 保存対象は学習済み変換パラメータとメタデータのみとし、顔写真・映像・特徴量の生履歴は保存しない。
public final class JSONCalibrationStore: CalibrationStoring, @unchecked Sendable {
    public static let applicationDirectoryName = "kokokamo"
    public static let defaultFileName = "calibrations.json"
    public static let supportedSchemaVersion = 1

    private struct StorageEnvelope: Codable {
        let schemaVersion: Int
        let records: [CalibrationRecord]
    }

    public let directoryURL: URL
    public let fileURL: URL
    private let lock = NSLock()

    /// テストや任意保存先向けのイニシャライザ。
    public init(directoryURL: URL, fileName: String = defaultFileName) {
        self.directoryURL = directoryURL
        self.fileURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
    }

    /// デフォルトの保存先（`Application Support/kokokamo/`）を返す。
    public static func defaultDirectoryURL(fileManager: FileManager = .default) -> URL {
        let baseURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return baseURL.appendingPathComponent(applicationDirectoryName, isDirectory: true)
    }

    /// デフォルトの保存先を使うストアを作成する。
    public static func makeDefault(fileManager: FileManager = .default) -> JSONCalibrationStore {
        JSONCalibrationStore(directoryURL: defaultDirectoryURL(fileManager: fileManager))
    }

    public func save(_ record: CalibrationRecord) throws {
        try lock.withLock {
            guard Self.hasValidParameters(record) else {
                throw CalibrationStoreError.invalidModelParameters
            }
            guard record.schemaVersion == Self.supportedSchemaVersion else {
                throw CalibrationStoreError.unsupportedSchemaVersion(record.schemaVersion)
            }

            var records = try loadAllRecordsIfPresent()
            if let index = records.firstIndex(where: { $0.key == record.key }) {
                records[index] = record
            } else {
                records.append(record)
            }

            try persist(records: records)
        }
    }

    public func load(for key: CalibrationKey) throws -> CalibrationLookupResult {
        try lock.withLock {
            let records = try loadAllRecordsIfPresent()
            guard let matched = records.first(where: { $0.key == key }) else {
                return .uncalibrated
            }
            guard Self.hasValidParameters(matched) else {
                throw CalibrationStoreError.invalidModelParameters
            }
            return .calibrated(matched)
        }
    }

    public func allRecords() throws -> [CalibrationRecord] {
        try lock.withLock {
            try loadAllRecordsIfPresent()
        }
    }

    @discardableResult
    public func delete(for key: CalibrationKey) throws -> Bool {
        try lock.withLock {
            var records = try loadAllRecordsIfPresent()
            let beforeCount = records.count
            records.removeAll { $0.key == key }
            guard records.count != beforeCount else {
                return false
            }

            if records.isEmpty {
                try removeFileIfPresent()
            } else {
                try persist(records: records)
            }
            return true
        }
    }

    public func deleteAll() throws {
        try lock.withLock {
            try removeFileIfPresent()
        }
    }

    // MARK: - Private

    private func loadAllRecordsIfPresent() throws -> [CalibrationRecord] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw CalibrationStoreError.ioFailed(error.localizedDescription)
        }

        let envelope: StorageEnvelope
        do {
            envelope = try Self.makeDecoder().decode(StorageEnvelope.self, from: data)
        } catch {
            throw CalibrationStoreError.decodingFailed(error.localizedDescription)
        }

        guard envelope.schemaVersion == Self.supportedSchemaVersion else {
            throw CalibrationStoreError.unsupportedSchemaVersion(envelope.schemaVersion)
        }
        for record in envelope.records {
            guard record.schemaVersion == Self.supportedSchemaVersion else {
                throw CalibrationStoreError.unsupportedSchemaVersion(record.schemaVersion)
            }
            guard Self.hasValidParameters(record) else {
                throw CalibrationStoreError.invalidModelParameters
            }
        }
        return envelope.records
    }

    private static func hasValidParameters(_ record: CalibrationRecord) -> Bool {
        guard record.modelParameters.isValid,
              record.metadata.modelMode == record.modelParameters.mode else {
            return false
        }
        if let headOnly = record.headOnlyModelParameters {
            guard headOnly.isValid, headOnly.mode == .headOnly else {
                return false
            }
        }
        return true
    }

    private func persist(records: [CalibrationRecord]) throws {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
        } catch {
            throw CalibrationStoreError.ioFailed(error.localizedDescription)
        }

        let envelope = StorageEnvelope(
            schemaVersion: Self.supportedSchemaVersion,
            records: records
        )

        let data: Data
        do {
            data = try Self.makeEncoder().encode(envelope)
        } catch {
            throw CalibrationStoreError.encodingFailed(error.localizedDescription)
        }

        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw CalibrationStoreError.ioFailed(error.localizedDescription)
        }
    }

    private func removeFileIfPresent() throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        do {
            try fileManager.removeItem(at: fileURL)
        } catch {
            throw CalibrationStoreError.ioFailed(error.localizedDescription)
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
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
        return decoder
    }
}
