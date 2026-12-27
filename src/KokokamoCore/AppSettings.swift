import Foundation

/// アプリ全体で永続化するユーザー設定モデル。
public struct AppSettings: Equatable, Hashable, Codable, Sendable {
    public static let defaultMaxCandidatesPerPage: Int = CandidateSessionConfiguration.defaultMaxCandidatesPerPage
    public static let minMaxCandidatesPerPage: Int = 4
    public static let maxMaxCandidatesPerPage: Int = 26

    /// 既定の検索範囲倍率（1.0 = 画面短辺の 1/3 相当）。
    public static let defaultSearchRadiusScale: Double = 1.0
    public static let minSearchRadiusScale: Double = 0.5
    public static let maxSearchRadiusScale: Double = 2.0

    public static let defaultLabelCharacters: [String] = CandidateLabelCatalog.defaultLabels

    /// 候補表示トグル用のホットキー（デフォルト: 右 Option 単押し）。
    public var hotkey: Hotkey
    /// 優先使用するカメラ識別子（`nil` で内蔵カメラ優先の自動選択）。
    public var preferredCameraID: CameraIdentifier?
    /// 候補の 1 ページあたり表示上限（デフォルト: 12、許容範囲: 4〜26）。
    public var maxCandidatesPerPage: Int
    /// 検索範囲の広さ倍率（デフォルト: 1.0 = 画面短辺 1/3 相当、許容範囲: 0.5〜2.0）。
    public var searchRadiusScale: Double
    /// 近い候補から順に割り当てるラベル文字（デフォルト: `f j d k s l a g h r u e`）。
    public var labelCharacters: [String]

    public static let `default` = AppSettings()

    public init(
        hotkey: Hotkey = .default,
        preferredCameraID: CameraIdentifier? = nil,
        maxCandidatesPerPage: Int = AppSettings.defaultMaxCandidatesPerPage,
        searchRadiusScale: Double = AppSettings.defaultSearchRadiusScale,
        labelCharacters: [String] = AppSettings.defaultLabelCharacters
    ) {
        self.hotkey = hotkey
        self.preferredCameraID = preferredCameraID
        self.maxCandidatesPerPage = maxCandidatesPerPage
        self.searchRadiusScale = searchRadiusScale
        self.labelCharacters = labelCharacters
    }

    /// 現在の倍率に対応する実効の画面短辺比率（倍率 1.0 で 1/3）。
    public var effectiveSearchRadiusShortSideRatio: Double {
        (1.0 / 3.0) * searchRadiusScale
    }
}

/// 設定値のバリデーションエラー。
public enum AppSettingsValidationError: Error, Equatable, Hashable, Sendable, LocalizedError {
    case invalidHotkeyCombination
    case emptyCameraIdentifier
    case maxCandidatesPerPageOutOfRange(actual: Int, min: Int, max: Int)
    case searchRadiusScaleOutOfRange(actual: Double, min: Double, max: Double)
    case reservedLabelKey(String)
    case controlCharacterInLabel
    case unsupportedLabelCharacter(String)
    case duplicateLabelCharacter(String)
    case insufficientLabelCharacters(actual: Int, required: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidHotkeyCombination:
            return "組み合わせホットキーには ⌘ / ⌥ / ⌃ / ⇧ のいずれか 1 つ以上と通常キーを指定してください。"
        case .emptyCameraIdentifier:
            return "カメラ識別子が空です。"
        case let .maxCandidatesPerPageOutOfRange(actual, min, max):
            return "1ページの表示上限は \(min)〜\(max) の範囲で指定してください（現在: \(actual)）。"
        case let .searchRadiusScaleOutOfRange(_, min, max):
            return String(
                format: "検索範囲の広さは %.1f×〜%.1f× の範囲で指定してください。",
                min,
                max
            )
        case .reservedLabelKey(let key):
            return "予約キー「\(key)」はラベル文字に使用できません（Esc・Tab 等は除外されます）。"
        case .controlCharacterInLabel:
            return "制御文字（改行・タブ・Esc 等）はラベル文字に使用できません。"
        case .unsupportedLabelCharacter(let token):
            return "「\(token)」はラベル文字に使用できません。半角英数字（a〜z, 0〜9）を指定してください。"
        case .duplicateLabelCharacter(let character):
            return "ラベル文字「\(character)」が重複しています。すべて異なる文字を指定してください。"
        case let .insufficientLabelCharacters(actual, required):
            return "ラベル文字は1ページ表示上限（\(required)文字）以上必要です（現在: \(actual)文字）。"
        }
    }
}

/// 複数のバリデーションエラーをまとめて返すエラー型。
public struct AppSettingsValidationFailure: Error, Equatable, Hashable, Sendable, LocalizedError {
    public let errors: [AppSettingsValidationError]

    public init(errors: [AppSettingsValidationError]) {
        self.errors = errors
    }

    public var errorDescription: String? {
        errors.compactMap(\.errorDescription).joined(separator: "\n")
    }
}

/// `AppSettings` および個別項目のバリデータ・正規化ユーティリティ。
public enum AppSettingsValidator {
    /// 設定全体を検証し、問題なければ正規化済み（ラベル小文字化・修飾キー正規化）の設定を返す。
    public static func validate(_ settings: AppSettings) -> Result<AppSettings, AppSettingsValidationFailure> {
        var errors: [AppSettingsValidationError] = []

        let normalizedHotkey: Hotkey
        switch validateHotkey(settings.hotkey) {
        case .success(let validHotkey):
            normalizedHotkey = validHotkey
        case .failure(let failure):
            errors.append(contentsOf: failure.errors)
            normalizedHotkey = settings.hotkey
        }

        let normalizedCameraID: CameraIdentifier?
        if let cameraID = settings.preferredCameraID {
            let trimmed = cameraID.uniqueID.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                errors.append(.emptyCameraIdentifier)
                normalizedCameraID = nil
            } else {
                normalizedCameraID = CameraIdentifier(uniqueID: trimmed)
            }
        } else {
            normalizedCameraID = nil
        }

        let limitErrors = validateMaxCandidatesPerPage(settings.maxCandidatesPerPage)
        errors.append(contentsOf: limitErrors)

        let scaleErrors = validateSearchRadiusScale(settings.searchRadiusScale)
        errors.append(contentsOf: scaleErrors)

        let requiredLabelCount = min(
            max(settings.maxCandidatesPerPage, AppSettings.minMaxCandidatesPerPage),
            AppSettings.maxMaxCandidatesPerPage
        )
        let normalizedLabels: [String]
        switch validateLabelCharacters(
            settings.labelCharacters,
            maxCandidatesPerPage: limitErrors.isEmpty ? settings.maxCandidatesPerPage : requiredLabelCount
        ) {
        case .success(let validLabels):
            normalizedLabels = validLabels
        case .failure(let failure):
            errors.append(contentsOf: failure.errors)
            normalizedLabels = settings.labelCharacters
        }

        if !errors.isEmpty {
            return .failure(AppSettingsValidationFailure(errors: errors))
        }

        return .success(
            AppSettings(
                hotkey: normalizedHotkey,
                preferredCameraID: normalizedCameraID,
                maxCandidatesPerPage: settings.maxCandidatesPerPage,
                searchRadiusScale: settings.searchRadiusScale,
                labelCharacters: normalizedLabels
            )
        )
    }

    public static func validateHotkey(_ hotkey: Hotkey) -> Result<Hotkey, AppSettingsValidationFailure> {
        switch hotkey {
        case .singleModifier, .functionKey:
            return .success(hotkey)
        case .keyCombination(let combination):
            guard combination.isValid else {
                return .failure(AppSettingsValidationFailure(errors: [.invalidHotkeyCombination]))
            }
            return .success(.keyCombination(combination.normalized))
        }
    }

    public static func validateMaxCandidatesPerPage(_ count: Int) -> [AppSettingsValidationError] {
        guard count >= AppSettings.minMaxCandidatesPerPage,
              count <= AppSettings.maxMaxCandidatesPerPage else {
            return [
                .maxCandidatesPerPageOutOfRange(
                    actual: count,
                    min: AppSettings.minMaxCandidatesPerPage,
                    max: AppSettings.maxMaxCandidatesPerPage
                )
            ]
        }
        return []
    }

    public static func validateSearchRadiusScale(_ scale: Double) -> [AppSettingsValidationError] {
        guard scale.isFinite,
              scale >= AppSettings.minSearchRadiusScale,
              scale <= AppSettings.maxSearchRadiusScale else {
            return [
                .searchRadiusScaleOutOfRange(
                    actual: scale,
                    min: AppSettings.minSearchRadiusScale,
                    max: AppSettings.maxSearchRadiusScale
                )
            ]
        }
        return []
    }

    /// ラベル文字配列を検証する。
    /// - 重複文字を禁止（物理キーコード・大文字小文字同一視で判定）
    /// - 1 ページ表示上限数以上の文字数を必須とする
    /// - `Esc`・`Tab` 等の予約キーや制御文字・非英数字を除外
    public static func validateLabelCharacters(
        _ labels: [String],
        maxCandidatesPerPage: Int
    ) -> Result<[String], AppSettingsValidationFailure> {
        var errors: [AppSettingsValidationError] = []
        var seenKeyCodes: Set<PhysicalKeyCode> = []
        var normalized: [String] = []
        normalized.reserveCapacity(labels.count)

        for rawToken in labels {
            let lowered = rawToken.lowercased()
            if rawToken == "\t" || lowered == "tab" {
                errors.append(.reservedLabelKey("Tab"))
                continue
            }
            if rawToken == "\u{1b}" || lowered == "esc" || lowered == "escape" {
                errors.append(.reservedLabelKey("Esc"))
                continue
            }
            if rawToken.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                errors.append(.controlCharacterInLabel)
                continue
            }
            if rawToken.isEmpty || rawToken.allSatisfy({ $0 == " " }) {
                errors.append(.unsupportedLabelCharacter(rawToken.isEmpty ? "(空)" : "Space"))
                continue
            }
            guard rawToken.count == 1, let keyCode = PhysicalKeyCode(label: rawToken) else {
                errors.append(.unsupportedLabelCharacter(rawToken))
                continue
            }
            if keyCode.isReservedLabelKey {
                errors.append(.reservedLabelKey(keyCode.displayName))
                continue
            }
            if !seenKeyCodes.insert(keyCode).inserted {
                errors.append(.duplicateLabelCharacter(lowered))
                continue
            }
            normalized.append(lowered)
        }

        let requiredCount = max(1, maxCandidatesPerPage)
        if normalized.count < requiredCount {
            errors.append(.insufficientLabelCharacters(actual: normalized.count, required: requiredCount))
        }

        if !errors.isEmpty {
            return .failure(AppSettingsValidationFailure(errors: errors))
        }
        return .success(normalized)
    }

    /// テキスト欄の生文字列をラベルトークン列へ分解する。
    ///
    /// - 半角スペース（`" "`）のみを区切り文字として扱う。
    /// - タブ（`\t`）・Esc（`\u{1b}`）・改行等の制御文字は除去せず単一トークンとして残し、バリデータで明示的に拒否する。
    /// - スペース区切りの `"Esc"` / `"Escape"` / `"Tab"` も予約キーとして検出できるようトークンを維持する。
    /// - 連続入力（例: `"fjdkslaghrue"`）は 1 文字ずつ分解する。
    public static func parseLabelInput(_ rawText: String) -> [String] {
        guard !rawText.isEmpty else { return [] }
        let chunks = rawText.split(separator: " ", omittingEmptySubsequences: true)
        var tokens: [String] = []
        tokens.reserveCapacity(rawText.count)

        for chunk in chunks {
            let word = String(chunk)
            let lowered = word.lowercased()
            if lowered == "esc" || lowered == "escape" || lowered == "tab" {
                tokens.append(word)
                continue
            }
            for ch in word {
                tokens.append(String(ch))
            }
        }
        return tokens
    }

    /// ラベル文字配列をテキスト欄表示用のスペース区切り文字列へ整形する。
    public static func formatLabelInput(_ labels: [String]) -> String {
        labels.joined(separator: " ")
    }
}

/// ホットキー記録ステートマシンの 1 イベント処理結果。
public enum HotkeyRecorderResult: Equatable, Sendable {
    case ignored
    case inProgress(activeModifiers: ModifierFlags)
    case recorded(Hotkey)
    case cancelled
    case rejected(String)
}

/// 設定画面の「キー入力を記録」機能用の純粋ステートマシン。
///
/// - 単押し修飾キー（左右 Option / Command / Control / Shift）の押下→離上
/// - 修飾キー＋通常キーの組み合わせ
/// - `F13`〜`F19` の単体押下
/// - `Esc` 単押しによる記録キャンセル
public struct HotkeyRecorderStateMachine: Equatable, Sendable {
    public private(set) var isRecording: Bool = false

    private var pendingSingleModifier: ModifierKey?
    private var isPendingModifierInvalidated: Bool = false
    private var pressedModifiers: Set<ModifierKey> = []

    public init() {}

    public mutating func beginRecording() {
        isRecording = true
        pendingSingleModifier = nil
        isPendingModifierInvalidated = false
        pressedModifiers = []
    }

    public mutating func cancelRecording() {
        isRecording = false
        pendingSingleModifier = nil
        isPendingModifierInvalidated = false
        pressedModifiers = []
    }

    public mutating func handleKeyDown(
        keyCode: PhysicalKeyCode,
        modifiers: ModifierFlags
    ) -> HotkeyRecorderResult {
        guard isRecording else { return .ignored }

        if pendingSingleModifier != nil {
            isPendingModifierInvalidated = true
        }

        let primary = modifiers.primaryModifiers

        // 修飾キーなしの Esc は記録キャンセル。
        if keyCode == .escape && primary.isEmpty {
            cancelRecording()
            return .cancelled
        }

        // F13〜F19 単体。
        if let functionKey = FunctionKey(keyCode: keyCode), primary.isEmpty {
            cancelRecording()
            return .recorded(.functionKey(functionKey))
        }

        // 修飾キー＋通常キーの組み合わせ。
        if !primary.isEmpty {
            let combination = KeyCombination(keyCode: keyCode, modifiers: primary)
            if combination.isValid {
                cancelRecording()
                return .recorded(.keyCombination(combination))
            }
            return .rejected("修飾キーと通常キーの組み合わせを指定してください。")
        }

        return .rejected("通常キー単体は設定できません。修飾キーと組み合わせるか、単押し修飾キーまたは F13〜F19 を押してください。")
    }

    public mutating func handleFlagsChanged(
        keyCode: PhysicalKeyCode,
        modifiers: ModifierFlags,
        deviceFlags: UInt64 = 0
    ) -> HotkeyRecorderResult {
        guard isRecording else { return .ignored }

        let maskedDeviceFlags = deviceFlags & ModifierKey.allDeviceFlagMasks
        let primary = modifiers.primaryModifiers

        guard let changedModifier = ModifierKey(keyCode: keyCode) else {
            if pendingSingleModifier != nil {
                isPendingModifierInvalidated = true
            }
            return .inProgress(activeModifiers: primary)
        }

        let isDown: Bool
        if (maskedDeviceFlags & changedModifier.familyDeviceFlagMask) != 0 {
            isDown = (maskedDeviceFlags & changedModifier.deviceFlagMask) != 0
        } else if modifiers.contains(changedModifier.modifierFlag) {
            if pressedModifiers.contains(changedModifier) && pressedModifiers.contains(changedModifier.oppositeSide) {
                isDown = false
            } else {
                isDown = true
            }
        } else {
            isDown = false
        }

        if isDown {
            pressedModifiers.insert(changedModifier)
            let otherPrimary = primary.subtracting(changedModifier.modifierFlag)
            let otherDevice = maskedDeviceFlags & ~changedModifier.deviceFlagMask
            let otherTracked = pressedModifiers.subtracting([changedModifier])

            if otherPrimary.isEmpty && otherDevice == 0 && otherTracked.isEmpty {
                pendingSingleModifier = changedModifier
                isPendingModifierInvalidated = false
            } else {
                isPendingModifierInvalidated = true
            }
            return .inProgress(activeModifiers: primary)
        } else {
            pressedModifiers.remove(changedModifier)
            if let pending = pendingSingleModifier, pending == changedModifier {
                let wasValid = !isPendingModifierInvalidated
                pendingSingleModifier = nil
                isPendingModifierInvalidated = false
                if wasValid {
                    cancelRecording()
                    return .recorded(.singleModifier(changedModifier))
                }
            }
            return .inProgress(activeModifiers: primary)
        }
    }
}
