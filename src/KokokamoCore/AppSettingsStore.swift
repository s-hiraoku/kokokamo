import Foundation

/// 設定永続化ストアのエラー。
public enum AppSettingsStoreError: Error, Equatable, Sendable, LocalizedError {
    case validationFailed([AppSettingsValidationError])
    case unsupportedSchemaVersion(Int)
    case encodingFailed(String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .validationFailed(let errors):
            return errors.compactMap(\.errorDescription).joined(separator: "\n")
        case .unsupportedSchemaVersion(let version):
            return "未対応の設定データ形式（バージョン \(version)）です。"
        case .encodingFailed(let detail):
            return "設定の保存に失敗しました（\(detail)）。"
        case .decodingFailed(let detail):
            return "設定の読み込みに失敗しました（\(detail)）。"
        }
    }
}

/// 永続設定ストアの抽象インターフェース。テストでは差し替える。
public protocol AppSettingsStoring: Sendable {
    func load() throws -> AppSettings
    func save(_ settings: AppSettings) throws
    func reset() throws
}

/// `UserDefaults` にスキーマバージョン付き JSON としてバリデーション済み設定を保存する標準ストア。
public final class UserDefaultsAppSettingsStore: AppSettingsStoring, @unchecked Sendable {
    public static let defaultKey = "kokokamo.appSettings.v1"
    public static let supportedSchemaVersion = 1

    private struct StorageEnvelope: Codable {
        let schemaVersion: Int
        let settings: AppSettings
    }

    private let userDefaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(
        userDefaults: UserDefaults = .standard,
        key: String = UserDefaultsAppSettingsStore.defaultKey
    ) {
        self.userDefaults = userDefaults
        self.key = key
    }

    public func load() throws -> AppSettings {
        try lock.withLock {
            guard let data = userDefaults.data(forKey: key) else {
                return .default
            }
            let envelope: StorageEnvelope
            do {
                envelope = try JSONDecoder().decode(StorageEnvelope.self, from: data)
            } catch {
                throw AppSettingsStoreError.decodingFailed(error.localizedDescription)
            }

            guard envelope.schemaVersion == Self.supportedSchemaVersion else {
                throw AppSettingsStoreError.unsupportedSchemaVersion(envelope.schemaVersion)
            }

            switch AppSettingsValidator.validate(envelope.settings) {
            case .success(let normalized):
                return normalized
            case .failure(let failure):
                throw AppSettingsStoreError.validationFailed(failure.errors)
            }
        }
    }

    public func save(_ settings: AppSettings) throws {
        try lock.withLock {
            let normalized: AppSettings
            switch AppSettingsValidator.validate(settings) {
            case .success(let valid):
                normalized = valid
            case .failure(let failure):
                throw AppSettingsStoreError.validationFailed(failure.errors)
            }

            let envelope = StorageEnvelope(
                schemaVersion: Self.supportedSchemaVersion,
                settings: normalized
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data: Data
            do {
                data = try encoder.encode(envelope)
            } catch {
                throw AppSettingsStoreError.encodingFailed(error.localizedDescription)
            }
            userDefaults.set(data, forKey: key)
        }
    }

    public func reset() throws {
        lock.withLock {
            userDefaults.removeObject(forKey: key)
        }
    }
}

/// テスト・プレビュー用のインメモリ設定ストア。`UserDefaultsAppSettingsStore` と同じバリデーションを強制する。
public final class InMemoryAppSettingsStore: AppSettingsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AppSettings

    public init(initialSettings: AppSettings = .default) {
        self.stored = initialSettings
    }

    public func load() throws -> AppSettings {
        try lock.withLock {
            switch AppSettingsValidator.validate(stored) {
            case .success(let normalized):
                return normalized
            case .failure(let failure):
                throw AppSettingsStoreError.validationFailed(failure.errors)
            }
        }
    }

    public func save(_ settings: AppSettings) throws {
        try lock.withLock {
            switch AppSettingsValidator.validate(settings) {
            case .success(let normalized):
                stored = normalized
            case .failure(let failure):
                throw AppSettingsStoreError.validationFailed(failure.errors)
            }
        }
    }

    public func reset() throws {
        lock.withLock {
            stored = .default
        }
    }
}
