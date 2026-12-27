import CoreGraphics
import Foundation

/// macOS の仮想キーコード（物理キー基準・`Carbon.HIToolbox` の `kVK_*` に準拠）。
///
/// IME の状態（日本語入力オン等）やキーボード配列の表示文字に左右されない物理キー判定に用いる。
public struct PhysicalKeyCode: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    // MARK: - Letters (ANSI virtual key codes)

    public static let ansiA = PhysicalKeyCode(rawValue: 0x00)
    public static let ansiS = PhysicalKeyCode(rawValue: 0x01)
    public static let ansiD = PhysicalKeyCode(rawValue: 0x02)
    public static let ansiF = PhysicalKeyCode(rawValue: 0x03)
    public static let ansiH = PhysicalKeyCode(rawValue: 0x04)
    public static let ansiG = PhysicalKeyCode(rawValue: 0x05)
    public static let ansiZ = PhysicalKeyCode(rawValue: 0x06)
    public static let ansiX = PhysicalKeyCode(rawValue: 0x07)
    public static let ansiC = PhysicalKeyCode(rawValue: 0x08)
    public static let ansiV = PhysicalKeyCode(rawValue: 0x09)
    public static let ansiB = PhysicalKeyCode(rawValue: 0x0B)
    public static let ansiQ = PhysicalKeyCode(rawValue: 0x0C)
    public static let ansiW = PhysicalKeyCode(rawValue: 0x0D)
    public static let ansiE = PhysicalKeyCode(rawValue: 0x0E)
    public static let ansiR = PhysicalKeyCode(rawValue: 0x0F)
    public static let ansiY = PhysicalKeyCode(rawValue: 0x10)
    public static let ansiT = PhysicalKeyCode(rawValue: 0x11)
    public static let ansiO = PhysicalKeyCode(rawValue: 0x1F)
    public static let ansiU = PhysicalKeyCode(rawValue: 0x20)
    public static let ansiI = PhysicalKeyCode(rawValue: 0x22)
    public static let ansiP = PhysicalKeyCode(rawValue: 0x23)
    public static let ansiL = PhysicalKeyCode(rawValue: 0x25)
    public static let ansiJ = PhysicalKeyCode(rawValue: 0x26)
    public static let ansiK = PhysicalKeyCode(rawValue: 0x28)
    public static let ansiN = PhysicalKeyCode(rawValue: 0x2D)
    public static let ansiM = PhysicalKeyCode(rawValue: 0x2E)

    // MARK: - Digits

    public static let ansi1 = PhysicalKeyCode(rawValue: 0x12)
    public static let ansi2 = PhysicalKeyCode(rawValue: 0x13)
    public static let ansi3 = PhysicalKeyCode(rawValue: 0x14)
    public static let ansi4 = PhysicalKeyCode(rawValue: 0x15)
    public static let ansi6 = PhysicalKeyCode(rawValue: 0x16)
    public static let ansi5 = PhysicalKeyCode(rawValue: 0x17)
    public static let ansi9 = PhysicalKeyCode(rawValue: 0x19)
    public static let ansi7 = PhysicalKeyCode(rawValue: 0x1A)
    public static let ansi8 = PhysicalKeyCode(rawValue: 0x1C)
    public static let ansi0 = PhysicalKeyCode(rawValue: 0x1D)

    // MARK: - Control & Navigation Keys

    public static let returnKey = PhysicalKeyCode(rawValue: 0x24)
    public static let tab = PhysicalKeyCode(rawValue: 0x30)
    public static let space = PhysicalKeyCode(rawValue: 0x31)
    public static let delete = PhysicalKeyCode(rawValue: 0x33)
    public static let escape = PhysicalKeyCode(rawValue: 0x35)
    public static let forwardDelete = PhysicalKeyCode(rawValue: 0x75)
    public static let leftArrow = PhysicalKeyCode(rawValue: 0x7B)
    public static let rightArrow = PhysicalKeyCode(rawValue: 0x7C)
    public static let downArrow = PhysicalKeyCode(rawValue: 0x7D)
    public static let upArrow = PhysicalKeyCode(rawValue: 0x7E)

    // MARK: - Modifier Keys

    public static let rightCommand = PhysicalKeyCode(rawValue: 0x36)
    public static let leftCommand = PhysicalKeyCode(rawValue: 0x37)
    public static let leftShift = PhysicalKeyCode(rawValue: 0x38)
    public static let capsLock = PhysicalKeyCode(rawValue: 0x39)
    public static let leftOption = PhysicalKeyCode(rawValue: 0x3A)
    public static let leftControl = PhysicalKeyCode(rawValue: 0x3B)
    public static let rightShift = PhysicalKeyCode(rawValue: 0x3C)
    public static let rightOption = PhysicalKeyCode(rawValue: 0x3D)
    public static let rightControl = PhysicalKeyCode(rawValue: 0x3E)
    public static let function = PhysicalKeyCode(rawValue: 0x3F)

    // MARK: - Function Keys (F13 - F19)

    public static let f13 = PhysicalKeyCode(rawValue: 0x69)
    public static let f14 = PhysicalKeyCode(rawValue: 0x6B)
    public static let f15 = PhysicalKeyCode(rawValue: 0x71)
    public static let f16 = PhysicalKeyCode(rawValue: 0x6A)
    public static let f17 = PhysicalKeyCode(rawValue: 0x40)
    public static let f18 = PhysicalKeyCode(rawValue: 0x4F)
    public static let f19 = PhysicalKeyCode(rawValue: 0x50)

    // MARK: - Label Mapping

    private static let characterToKeyCode: [Character: PhysicalKeyCode] = [
        "a": .ansiA, "b": .ansiB, "c": .ansiC, "d": .ansiD, "e": .ansiE,
        "f": .ansiF, "g": .ansiG, "h": .ansiH, "i": .ansiI, "j": .ansiJ,
        "k": .ansiK, "l": .ansiL, "m": .ansiM, "n": .ansiN, "o": .ansiO,
        "p": .ansiP, "q": .ansiQ, "r": .ansiR, "s": .ansiS, "t": .ansiT,
        "u": .ansiU, "v": .ansiV, "w": .ansiW, "x": .ansiX, "y": .ansiY,
        "z": .ansiZ,
        "0": .ansi0, "1": .ansi1, "2": .ansi2, "3": .ansi3, "4": .ansi4,
        "5": .ansi5, "6": .ansi6, "7": .ansi7, "8": .ansi8, "9": .ansi9,
    ]

    private static let keyCodeToCharacter: [PhysicalKeyCode: Character] = Dictionary(
        uniqueKeysWithValues: characterToKeyCode.map { ($1, $0) }
    )

    /// 英数字ラベル文字（大文字・小文字を区別しない）から対応する物理キーコードを引く。
    public init?(labelCharacter: Character) {
        guard let normalized = String(labelCharacter).lowercased().first,
              String(labelCharacter).count == 1,
              let code = Self.characterToKeyCode[normalized] else {
            return nil
        }
        self = code
    }

    /// 1文字のラベル文字列から対応する物理キーコードを引く。
    public init?(label: String) {
        guard label.count == 1, let first = label.first else {
            return nil
        }
        self.init(labelCharacter: first)
    }

    /// 英数字ラベル文字に対応する物理キーであれば小文字の ASCII 文字を返す。
    public var labelCharacter: Character? {
        Self.keyCodeToCharacter[self]
    }

    /// ラベル割り当てから除外すべき予約キー（Esc・Tab・修飾キー等）かどうか。
    public var isReservedLabelKey: Bool {
        if self == .escape || self == .tab || self == .capsLock || self == .function {
            return true
        }
        return ModifierKey(keyCode: self) != nil
    }

    /// 組み合わせホットキーの選択肢として提示する標準キー一覧。
    public static let combinableKeyOptions: [PhysicalKeyCode] = [
        .space, .returnKey,
        .ansiA, .ansiB, .ansiC, .ansiD, .ansiE, .ansiF, .ansiG, .ansiH, .ansiI,
        .ansiJ, .ansiK, .ansiL, .ansiM, .ansiN, .ansiO, .ansiP, .ansiQ, .ansiR,
        .ansiS, .ansiT, .ansiU, .ansiV, .ansiW, .ansiX, .ansiY, .ansiZ,
        .ansi0, .ansi1, .ansi2, .ansi3, .ansi4, .ansi5, .ansi6, .ansi7, .ansi8, .ansi9,
        .f13, .f14, .f15, .f16, .f17, .f18, .f19,
        .leftArrow, .rightArrow, .upArrow, .downArrow,
    ]

    /// UI 表示用のキー名。
    public var displayName: String {
        if let ch = labelCharacter {
            return String(ch).uppercased()
        }
        if let fn = FunctionKey(keyCode: self) {
            return fn.displayName
        }
        if let mod = ModifierKey(keyCode: self) {
            return mod.displayName
        }
        switch self {
        case .returnKey: return "Return"
        case .tab: return "Tab"
        case .space: return "Space"
        case .delete: return "Delete"
        case .escape: return "Esc"
        case .forwardDelete: return "Forward Delete"
        case .leftArrow: return "←"
        case .rightArrow: return "→"
        case .downArrow: return "↓"
        case .upArrow: return "↑"
        case .capsLock: return "Caps Lock"
        case .function: return "Fn"
        default:
            return String(format: "Key(0x%02X)", rawValue)
        }
    }
}

/// 論理修飾キーフラグ（テスト容易性と `Sendable` / `Codable` 対応のための値型）。
public struct ModifierFlags: OptionSet, Hashable, Sendable, Codable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    public static let command = ModifierFlags(rawValue: 1 << 0)
    public static let option = ModifierFlags(rawValue: 1 << 1)
    public static let control = ModifierFlags(rawValue: 1 << 2)
    public static let shift = ModifierFlags(rawValue: 1 << 3)
    public static let capsLock = ModifierFlags(rawValue: 1 << 4)
    public static let function = ModifierFlags(rawValue: 1 << 5)

    /// ホットキーやショートカットの判定で比較する主要 4 修飾キー。
    ///
    /// CapsLock や Function キー（macOS がファンクションキー・矢印キーへ自動付与する `maskSecondaryFn`）は除外する。
    public static let primaryMask: ModifierFlags = [.command, .option, .control, .shift]

    public var primaryModifiers: ModifierFlags {
        intersection(.primaryMask)
    }

    /// macOS 標準順（⌃⌥⇧⌘）の修飾キー記号文字列。
    public var symbolString: String {
        var result = ""
        if contains(.control) { result += "⌃" }
        if contains(.option) { result += "⌥" }
        if contains(.shift) { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }

    public init(cgEventFlags: CGEventFlags) {
        var flags: ModifierFlags = []
        if cgEventFlags.contains(.maskCommand) { flags.insert(.command) }
        if cgEventFlags.contains(.maskAlternate) { flags.insert(.option) }
        if cgEventFlags.contains(.maskControl) { flags.insert(.control) }
        if cgEventFlags.contains(.maskShift) { flags.insert(.shift) }
        if cgEventFlags.contains(.maskAlphaShift) { flags.insert(.capsLock) }
        if cgEventFlags.contains(.maskSecondaryFn) { flags.insert(.function) }
        self = flags
    }
}

/// 単押しホットキーとして指定可能な左右修飾キー。
public enum ModifierKey: String, CaseIterable, Hashable, Sendable, Codable {
    case leftOption
    case rightOption
    case leftCommand
    case rightCommand
    case leftControl
    case rightControl
    case leftShift
    case rightShift

    /// IOKit `IOLLEvent.h` の `NX_DEVICEL*` / `NX_DEVICER*` 全マスクの論理和。
    public static let allDeviceFlagMasks: UInt64 = 0x0000_207F

    public var keyCode: PhysicalKeyCode {
        switch self {
        case .leftOption: return .leftOption
        case .rightOption: return .rightOption
        case .leftCommand: return .leftCommand
        case .rightCommand: return .rightCommand
        case .leftControl: return .leftControl
        case .rightControl: return .rightControl
        case .leftShift: return .leftShift
        case .rightShift: return .rightShift
        }
    }

    public var modifierFlag: ModifierFlags {
        switch self {
        case .leftOption, .rightOption: return .option
        case .leftCommand, .rightCommand: return .command
        case .leftControl, .rightControl: return .control
        case .leftShift, .rightShift: return .shift
        }
    }

    /// `CGEventFlags` 下位ビットの左右識別マスク（`NX_DEVICEL*` / `NX_DEVICER*`）。
    public var deviceFlagMask: UInt64 {
        switch self {
        case .leftControl: return 0x0000_0001
        case .leftShift: return 0x0000_0002
        case .rightShift: return 0x0000_0004
        case .leftCommand: return 0x0000_0008
        case .rightCommand: return 0x0000_0010
        case .leftOption: return 0x0000_0020
        case .rightOption: return 0x0000_0040
        case .rightControl: return 0x0000_2000
        }
    }

    public var oppositeSide: ModifierKey {
        switch self {
        case .leftOption: return .rightOption
        case .rightOption: return .leftOption
        case .leftCommand: return .rightCommand
        case .rightCommand: return .leftCommand
        case .leftControl: return .rightControl
        case .rightControl: return .leftControl
        case .leftShift: return .rightShift
        case .rightShift: return .leftShift
        }
    }

    public var familyDeviceFlagMask: UInt64 {
        deviceFlagMask | oppositeSide.deviceFlagMask
    }

    /// UI 表示用の名称。
    public var displayName: String {
        switch self {
        case .leftOption: return "左 Option"
        case .rightOption: return "右 Option"
        case .leftCommand: return "左 Command"
        case .rightCommand: return "右 Command"
        case .leftControl: return "左 Control"
        case .rightControl: return "右 Control"
        case .leftShift: return "左 Shift"
        case .rightShift: return "右 Shift"
        }
    }

    /// 修飾キー記号。
    public var symbol: String {
        switch self {
        case .leftOption, .rightOption: return "⌥"
        case .leftCommand, .rightCommand: return "⌘"
        case .leftControl, .rightControl: return "⌃"
        case .leftShift, .rightShift: return "⇧"
        }
    }

    public init?(keyCode: PhysicalKeyCode) {
        switch keyCode {
        case .leftOption: self = .leftOption
        case .rightOption: self = .rightOption
        case .leftCommand: self = .leftCommand
        case .rightCommand: self = .rightCommand
        case .leftControl: self = .leftControl
        case .rightControl: self = .rightControl
        case .leftShift: self = .leftShift
        case .rightShift: self = .rightShift
        default: return nil
        }
    }

    /// `CGEventFlags` から左右修飾キーのデバイス依存ビットだけを抽出する。
    public static func extractDeviceFlags(from cgEventFlags: CGEventFlags) -> UInt64 {
        cgEventFlags.rawValue & allDeviceFlagMasks
    }
}

/// 単体ホットキーとして指定可能なファンクションキー（`F13`〜`F19`）。
public enum FunctionKey: String, CaseIterable, Hashable, Sendable, Codable {
    case f13
    case f14
    case f15
    case f16
    case f17
    case f18
    case f19

    public var keyCode: PhysicalKeyCode {
        switch self {
        case .f13: return .f13
        case .f14: return .f14
        case .f15: return .f15
        case .f16: return .f16
        case .f17: return .f17
        case .f18: return .f18
        case .f19: return .f19
        }
    }

    public init?(keyCode: PhysicalKeyCode) {
        switch keyCode {
        case .f13: self = .f13
        case .f14: self = .f14
        case .f15: self = .f15
        case .f16: self = .f16
        case .f17: self = .f17
        case .f18: self = .f18
        case .f19: self = .f19
        default: return nil
        }
    }

    /// UI 表示用の名称。
    public var displayName: String {
        rawValue.uppercased()
    }
}

/// 修飾キー＋通常キーの組み合わせホットキー。
public struct KeyCombination: Hashable, Sendable, Codable {
    public let keyCode: PhysicalKeyCode
    public let modifiers: ModifierFlags

    public init(keyCode: PhysicalKeyCode, modifiers: ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.primaryModifiers
    }

    /// 1つ以上の主要修飾キーを含み、対象キー自身が修飾キー・CapsLock・Fn でない場合に有効とする。
    public var isValid: Bool {
        !modifiers.primaryModifiers.isEmpty
            && ModifierKey(keyCode: keyCode) == nil
            && keyCode != .capsLock
            && keyCode != .function
    }

    /// 主要修飾キーのみに正規化したコピーを返す。
    public var normalized: KeyCombination {
        KeyCombination(keyCode: keyCode, modifiers: modifiers.primaryModifiers)
    }

    /// UI 表示用のショートカット表記（例: `⌥Space`, `⌘⇧K`）。
    public var displayName: String {
        "\(modifiers.primaryModifiers.symbolString)\(keyCode.displayName)"
    }
}

/// 候補表示のトグルに用いるホットキーの統一モデル。
public enum Hotkey: Hashable, Sendable, Codable {
    /// 単押し修飾キー（左右 Option / Command / Control / Shift）。
    case singleModifier(ModifierKey)
    /// 修飾キー＋通常キーの組み合わせ。
    case keyCombination(KeyCombination)
    /// 単体ファンクションキー（`F13`〜`F19`）。
    case functionKey(FunctionKey)

    /// デフォルトホットキー（右 Option 単押し）。
    public static let `default`: Hotkey = .singleModifier(.rightOption)

    /// ホットキー設定として有効かどうか。
    public var isValid: Bool {
        switch self {
        case .singleModifier, .functionKey:
            return true
        case .keyCombination(let combination):
            return combination.isValid
        }
    }

    /// UI・メニューバー表示用の名称。
    public var displayName: String {
        switch self {
        case .singleModifier(let key):
            return "\(key.displayName) 単押し"
        case .keyCombination(let combination):
            return combination.displayName
        case .functionKey(let functionKey):
            return functionKey.displayName
        }
    }
}

/// 候補1件と物理キーラベルの割り当て。
public struct CandidateLabelBinding: Hashable, Sendable {
    public let keyCode: PhysicalKeyCode
    public let label: String
    public let candidateIndex: Int

    public init(keyCode: PhysicalKeyCode, label: String, candidateIndex: Int) {
        self.keyCode = keyCode
        self.label = label
        self.candidateIndex = candidateIndex
    }
}

/// 候補ラベルの既定セットと物理キー割り当て生成ヘルパー。
public enum CandidateLabelCatalog {
    /// ホームポジション優先の英字 12 文字（JIS／US 配列差の影響を受けにくい文字）。
    public static let defaultLabels: [String] = [
        "f", "j", "d", "k", "s", "l", "a", "g", "h", "r", "u", "e",
    ]

    /// 指定ラベル列から候補数ぶんの物理キー割り当てを生成する。
    /// 無効・予約・重複キーは除外する。
    public static func makeBindings(
        labels: [String] = defaultLabels,
        candidateCount: Int,
        startIndex: Int = 0
    ) -> [CandidateLabelBinding] {
        guard candidateCount > 0 else { return [] }

        var seenKeyCodes: Set<PhysicalKeyCode> = []
        var bindings: [CandidateLabelBinding] = []
        bindings.reserveCapacity(min(labels.count, candidateCount))

        for label in labels {
            guard bindings.count < candidateCount else { break }
            guard let keyCode = PhysicalKeyCode(label: label),
                  !keyCode.isReservedLabelKey,
                  seenKeyCodes.insert(keyCode).inserted else {
                continue
            }
            bindings.append(CandidateLabelBinding(
                keyCode: keyCode,
                label: label.lowercased(),
                candidateIndex: startIndex + bindings.count
            ))
        }
        return bindings
    }
}
