import Foundation
import XCTest
@testable import KokokamoCore

final class AppSettingsAndStoreTests: XCTestCase {
    private var suiteName: String!
    private var userDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.kokokamo.tests.settings.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        userDefaults.removePersistentDomain(forName: suiteName)
        userDefaults = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - Default Values

    func testDefaultSettingsValuesMatchDesignSpec() {
        let defaults = AppSettings.default

        XCTAssertEqual(defaults.hotkey, .singleModifier(.rightOption))
        XCTAssertEqual(defaults.hotkey.displayName, "右 Option 単押し")
        XCTAssertNil(defaults.preferredCameraID)
        XCTAssertEqual(defaults.maxCandidatesPerPage, 12)
        XCTAssertEqual(defaults.searchRadiusScale, 1.0, accuracy: 1e-9)
        XCTAssertEqual(defaults.effectiveSearchRadiusShortSideRatio, 1.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(
            defaults.labelCharacters,
            ["f", "j", "d", "k", "s", "l", "a", "g", "h", "r", "u", "e"]
        )

        // 既定値そのものがバリデーションを通過すること
        let validation = AppSettingsValidator.validate(defaults)
        XCTAssertEqual(try? validation.get(), defaults)
    }

    // MARK: - Persistence Round-Trip

    func testUserDefaultsRoundTripForAllSettingsFieldsAndHotkeyVariants() throws {
        let store = UserDefaultsAppSettingsStore(userDefaults: userDefaults)

        // 初回未保存時はデフォルト値を返す
        XCTAssertEqual(try store.load(), .default)

        // 1. 修飾キー＋通常キー + カメラ指定 + カスタム上限・倍率・ラベル（大文字入力の正規化含む）
        let customLabels = ["A", "S", "D", "F", "J", "K", "L", "Q", "W", "E", "R", "U", "I", "O", "1", "2"]
        let custom = AppSettings(
            hotkey: .keyCombination(KeyCombination(keyCode: .space, modifiers: [.option, .shift])),
            preferredCameraID: CameraIdentifier(uniqueID: "usb-webcam-001"),
            maxCandidatesPerPage: 16,
            searchRadiusScale: 1.45,
            labelCharacters: customLabels
        )
        try store.save(custom)

        let reloadedStore = UserDefaultsAppSettingsStore(userDefaults: userDefaults)
        let loaded = try reloadedStore.load()
        XCTAssertEqual(loaded.hotkey, .keyCombination(KeyCombination(keyCode: .space, modifiers: [.option, .shift])))
        XCTAssertEqual(loaded.preferredCameraID, CameraIdentifier(uniqueID: "usb-webcam-001"))
        XCTAssertEqual(loaded.maxCandidatesPerPage, 16)
        XCTAssertEqual(loaded.searchRadiusScale, 1.45, accuracy: 1e-9)
        XCTAssertEqual(loaded.labelCharacters, customLabels.map { $0.lowercased() })

        // 2. 単押し修飾キー（左 Command）
        var leftCmd = loaded
        leftCmd.hotkey = .singleModifier(.leftCommand)
        leftCmd.preferredCameraID = nil
        try store.save(leftCmd)
        XCTAssertEqual(try reloadedStore.load().hotkey, .singleModifier(.leftCommand))
        XCTAssertNil(try reloadedStore.load().preferredCameraID)

        // 3. F13〜F19 単体
        var f19 = leftCmd
        f19.hotkey = .functionKey(.f19)
        try store.save(f19)
        XCTAssertEqual(try reloadedStore.load().hotkey, .functionKey(.f19))

        // 4. リセット後はデフォルトへ戻る
        try store.reset()
        XCTAssertEqual(try reloadedStore.load(), .default)
    }

    func testStoreRefusesInvalidSettingsAndPreservesLastValidSettings() throws {
        let store = UserDefaultsAppSettingsStore(userDefaults: userDefaults)
        let valid = AppSettings(
            hotkey: .functionKey(.f14),
            preferredCameraID: CameraIdentifier(uniqueID: "cam-a"),
            maxCandidatesPerPage: 8,
            searchRadiusScale: 1.2,
            labelCharacters: ["a", "s", "d", "f", "j", "k", "l", "g"]
        )
        try store.save(valid)

        var invalid = valid
        invalid.labelCharacters = ["a", "a", "d", "f", "j", "k", "l", "g"] // 重複あり

        XCTAssertThrowsError(try store.save(invalid)) { error in
            guard case AppSettingsStoreError.validationFailed(let reasons) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(reasons.contains(.duplicateLabelCharacter("a")))
        }

        // 直前の有効な設定が壊れず保持されていること
        XCTAssertEqual(try store.load(), valid)
    }

    func testInMemoryStoreRejectsInvalidInitialSettingsOnLoad() {
        let store = InMemoryAppSettingsStore(initialSettings: AppSettings(maxCandidatesPerPage: 3))

        XCTAssertThrowsError(try store.load()) { error in
            guard case AppSettingsStoreError.validationFailed = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testStoreRejectsCorruptedJSONAndUnsupportedSchemaVersion() throws {
        let key = UserDefaultsAppSettingsStore.defaultKey
        let store = UserDefaultsAppSettingsStore(userDefaults: userDefaults, key: key)

        // 壊れた JSON
        userDefaults.set(Data("not-json".utf8), forKey: key)
        XCTAssertThrowsError(try store.load()) { error in
            guard case AppSettingsStoreError.decodingFailed = error else {
                return XCTFail("Expected decodingFailed, got \(error)")
            }
        }

        // 未対応のスキーマバージョン
        let futurePayload: [String: Any] = [
            "schemaVersion": 99,
            "settings": [
                "hotkey": ["functionKey": ["_0": "f13"]],
                "maxCandidatesPerPage": 12,
                "searchRadiusScale": 1.0,
                "labelCharacters": AppSettings.defaultLabelCharacters,
            ],
        ]
        let encoded = try JSONSerialization.data(withJSONObject: futurePayload)
        userDefaults.set(encoded, forKey: key)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? AppSettingsStoreError, .unsupportedSchemaVersion(99))
        }
    }

    // MARK: - Label Validation

    func testLabelValidationRejectsDuplicatesIncludingCaseVariants() {
        let duplicateLower = AppSettingsValidator.validateLabelCharacters(
            ["f", "j", "d", "k", "f", "l", "a", "g", "h", "r", "u", "e"],
            maxCandidatesPerPage: 12
        )
        if case .failure(let failure) = duplicateLower {
            XCTAssertTrue(failure.errors.contains(.duplicateLabelCharacter("f")))
            XCTAssertTrue(failure.errors.contains(.insufficientLabelCharacters(actual: 11, required: 12)))
        } else {
            XCTFail("Duplicate labels must fail validation")
        }

        let duplicateCase = AppSettingsValidator.validateLabelCharacters(
            ["f", "F", "d", "k", "s", "l", "a", "g", "h", "r", "u", "e", "i"],
            maxCandidatesPerPage: 12
        )
        if case .failure(let failure) = duplicateCase {
            XCTAssertTrue(failure.errors.contains(.duplicateLabelCharacter("f")))
        } else {
            XCTFail("Case-insensitive duplicate labels must fail validation")
        }
    }

    func testLabelValidationRequiresAtLeastMaxCandidatesPerPageCharacters() {
        let tooFew = AppSettingsValidator.validateLabelCharacters(
            ["f", "j", "d", "k", "s", "l", "a", "g", "h", "r", "u"],
            maxCandidatesPerPage: 12
        )
        XCTAssertEqual(
            tooFew,
            .failure(AppSettingsValidationFailure(errors: [
                .insufficientLabelCharacters(actual: 11, required: 12),
            ]))
        )

        let exact = AppSettingsValidator.validateLabelCharacters(
            ["f", "j", "d", "k", "s", "l", "a", "g", "h", "r", "u", "e"],
            maxCandidatesPerPage: 12
        )
        XCTAssertEqual(try? exact.get().count, 12)

        let moreThanLimit = AppSettingsValidator.validateLabelCharacters(
            ["f", "j", "d", "k", "s", "l", "a", "g", "h", "r", "u", "e", "i", "o"],
            maxCandidatesPerPage: 12
        )
        XCTAssertEqual(try? moreThanLimit.get().count, 14)
    }

    func testLabelValidationRejectsReservedKeysControlCharsAndNonAlphanumeric() {
        let withTabAndEsc = AppSettingsValidator.validateLabelCharacters(
            ["f", "j", "d", "k", "\t", "\u{1b}", "Tab", "Esc", "a", "g", "h", "r", "u", "e", "i", "o"],
            maxCandidatesPerPage: 12
        )
        if case .failure(let failure) = withTabAndEsc {
            XCTAssertTrue(failure.errors.contains(.reservedLabelKey("Tab")))
            XCTAssertTrue(failure.errors.contains(.reservedLabelKey("Esc")))
        } else {
            XCTFail("Reserved keys must be rejected")
        }

        let withControlChars = AppSettingsValidator.validateLabelCharacters(
            ["f", "j", "d", "k", "s", "l", "a", "g", "h", "r", "u", "e", "\n"],
            maxCandidatesPerPage: 12
        )
        if case .failure(let failure) = withControlChars {
            XCTAssertTrue(failure.errors.contains(.controlCharacterInLabel))
        } else {
            XCTFail("Control characters must be rejected")
        }

        let withUnsupported = AppSettingsValidator.validateLabelCharacters(
            ["f", "j", "d", "k", "s", "l", "a", "g", "h", "r", "u", "e", "あ", "!"],
            maxCandidatesPerPage: 12
        )
        if case .failure(let failure) = withUnsupported {
            XCTAssertTrue(failure.errors.contains(.unsupportedLabelCharacter("あ")))
            XCTAssertTrue(failure.errors.contains(.unsupportedLabelCharacter("!")))
        } else {
            XCTFail("Unsupported characters must be rejected")
        }
    }

    func testParseLabelInputHandlesSpacedCompactAndReservedTokens() {
        XCTAssertEqual(
            AppSettingsValidator.parseLabelInput("f j d k s l a g h r u e"),
            ["f", "j", "d", "k", "s", "l", "a", "g", "h", "r", "u", "e"]
        )
        XCTAssertEqual(
            AppSettingsValidator.parseLabelInput("fjdkslaghrue"),
            ["f", "j", "d", "k", "s", "l", "a", "g", "h", "r", "u", "e"]
        )
        XCTAssertEqual(
            AppSettingsValidator.parseLabelInput("f j Tab Esc \t \u{1b}"),
            ["f", "j", "Tab", "Esc", "\t", "\u{1b}"]
        )
    }

    // MARK: - Candidate Limit, Search Radius Scale, Camera ID & Hotkey Validation

    func testMaxCandidatesPerPageSearchRadiusScaleAndCameraIDValidationBounds() {
        XCTAssertFalse(AppSettingsValidator.validateMaxCandidatesPerPage(3).isEmpty)
        XCTAssertTrue(AppSettingsValidator.validateMaxCandidatesPerPage(4).isEmpty)
        XCTAssertTrue(AppSettingsValidator.validateMaxCandidatesPerPage(12).isEmpty)
        XCTAssertTrue(AppSettingsValidator.validateMaxCandidatesPerPage(26).isEmpty)
        XCTAssertFalse(AppSettingsValidator.validateMaxCandidatesPerPage(27).isEmpty)

        XCTAssertFalse(AppSettingsValidator.validateSearchRadiusScale(0.49).isEmpty)
        XCTAssertTrue(AppSettingsValidator.validateSearchRadiusScale(0.5).isEmpty)
        XCTAssertTrue(AppSettingsValidator.validateSearchRadiusScale(1.0).isEmpty)
        XCTAssertTrue(AppSettingsValidator.validateSearchRadiusScale(2.0).isEmpty)
        XCTAssertFalse(AppSettingsValidator.validateSearchRadiusScale(2.01).isEmpty)
        XCTAssertFalse(AppSettingsValidator.validateSearchRadiusScale(.nan).isEmpty)
        XCTAssertFalse(AppSettingsValidator.validateSearchRadiusScale(.infinity).isEmpty)

        var emptyCam = AppSettings.default
        emptyCam.preferredCameraID = CameraIdentifier(uniqueID: "   ")
        if case .failure(let failure) = AppSettingsValidator.validate(emptyCam) {
            XCTAssertTrue(failure.errors.contains(.emptyCameraIdentifier))
        } else {
            XCTFail("Whitespace-only camera ID must be rejected")
        }
    }

    func testHotkeyValidationAcceptsValidFormsAndRejectsInvalidCombinations() {
        for modifier in ModifierKey.allCases {
            XCTAssertNotNil(try? AppSettingsValidator.validateHotkey(.singleModifier(modifier)).get())
        }
        for functionKey in FunctionKey.allCases {
            XCTAssertNotNil(try? AppSettingsValidator.validateHotkey(.functionKey(functionKey)).get())
        }

        let validCombo = Hotkey.keyCombination(KeyCombination(keyCode: .ansiK, modifiers: [.command, .shift]))
        XCTAssertEqual(try? AppSettingsValidator.validateHotkey(validCombo).get(), validCombo)

        let noModifierCombo = Hotkey.keyCombination(KeyCombination(keyCode: .ansiK, modifiers: []))
        XCTAssertEqual(
            AppSettingsValidator.validateHotkey(noModifierCombo),
            .failure(AppSettingsValidationFailure(errors: [.invalidHotkeyCombination]))
        )

        let capsLockOnlyCombo = Hotkey.keyCombination(KeyCombination(keyCode: .ansiK, modifiers: [.capsLock]))
        XCTAssertEqual(
            AppSettingsValidator.validateHotkey(capsLockOnlyCombo),
            .failure(AppSettingsValidationFailure(errors: [.invalidHotkeyCombination]))
        )

        let modifierAsTriggerKey = Hotkey.keyCombination(KeyCombination(keyCode: .rightOption, modifiers: [.command]))
        XCTAssertEqual(
            AppSettingsValidator.validateHotkey(modifierAsTriggerKey),
            .failure(AppSettingsValidationFailure(errors: [.invalidHotkeyCombination]))
        )

        let capsLockAsTriggerKey = Hotkey.keyCombination(KeyCombination(keyCode: .capsLock, modifiers: [.command]))
        XCTAssertEqual(
            AppSettingsValidator.validateHotkey(capsLockAsTriggerKey),
            .failure(AppSettingsValidationFailure(errors: [.invalidHotkeyCombination]))
        )
    }

    // MARK: - Hotkey Recorder State Machine

    func testHotkeyRecorderCapturesSingleModifierCombinationFunctionKeyAndCancel() {
        var recorder = HotkeyRecorderStateMachine()

        // 1. 単押し修飾キー（右 Option）
        recorder.beginRecording()
        XCTAssertTrue(recorder.isRecording)
        XCTAssertEqual(
            recorder.handleFlagsChanged(
                keyCode: .rightOption,
                modifiers: [.option],
                deviceFlags: ModifierKey.rightOption.deviceFlagMask
            ),
            .inProgress(activeModifiers: [.option])
        )
        XCTAssertEqual(
            recorder.handleFlagsChanged(
                keyCode: .rightOption,
                modifiers: [],
                deviceFlags: 0
            ),
            .recorded(.singleModifier(.rightOption))
        )
        XCTAssertFalse(recorder.isRecording)

        // 2. 修飾キー＋通常キーの組み合わせ（⌥ + Space）
        recorder.beginRecording()
        _ = recorder.handleFlagsChanged(
            keyCode: .leftOption,
            modifiers: [.option],
            deviceFlags: ModifierKey.leftOption.deviceFlagMask
        )
        XCTAssertEqual(
            recorder.handleKeyDown(keyCode: .space, modifiers: [.option]),
            .recorded(.keyCombination(KeyCombination(keyCode: .space, modifiers: [.option])))
        )
        XCTAssertFalse(recorder.isRecording)

        // 3. F13〜F19 単体
        recorder.beginRecording()
        XCTAssertEqual(
            recorder.handleKeyDown(keyCode: .f16, modifiers: [.function]),
            .recorded(.functionKey(.f16))
        )
        XCTAssertFalse(recorder.isRecording)

        // 4. 通常キー単体は拒否して記録継続、Esc でキャンセル
        recorder.beginRecording()
        if case .rejected = recorder.handleKeyDown(keyCode: .ansiA, modifiers: []) {
            XCTAssertTrue(recorder.isRecording)
        } else {
            XCTFail("Bare letter key must be rejected")
        }
        XCTAssertEqual(
            recorder.handleKeyDown(keyCode: .escape, modifiers: []),
            .cancelled
        )
        XCTAssertFalse(recorder.isRecording)
    }
}
