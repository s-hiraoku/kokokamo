import Foundation
import XCTest
@testable import KokokamoCore

final class HotkeyDetectionTests: XCTestCase {
    // MARK: - Default & Single Modifier Hotkey

    func testDefaultHotkeyIsRightOptionSingleModifier() {
        XCTAssertEqual(Hotkey.default, .singleModifier(.rightOption))
        XCTAssertEqual(ModifierKey.rightOption.keyCode, .rightOption)
        XCTAssertEqual(PhysicalKeyCode.rightOption.rawValue, 0x3D)
    }

    func testRightOptionShortTapTriggersToggleAndPassesThroughWhenInactive() {
        var machine = InputControlStateMachine()

        let press = machine.handle(.flagsChanged(
            keyCode: .rightOption,
            modifiers: [.option],
            deviceFlags: ModifierKey.rightOption.deviceFlagMask,
            timestamp: 10.0
        ))
        XCTAssertEqual(press, .passThrough)

        let release = machine.handle(.flagsChanged(
            keyCode: .rightOption,
            modifiers: [],
            deviceFlags: 0,
            timestamp: 10.15
        ))
        XCTAssertEqual(release.disposition, .passThrough)
        XCTAssertEqual(release.actions, [.toggleOpenRequested])
    }

    func testSingleModifierTapAtExactThresholdTriggersAndOverThresholdDoesNot() {
        var machine = InputControlStateMachine(
            configuration: InputControlConfiguration(
                hotkey: .singleModifier(.rightOption),
                singleModifierMaxTapDuration: 0.4
            )
        )

        // ちょうど 400ms -> 発火する
        _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 1.0))
        let exact = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 1.4))
        XCTAssertEqual(exact.actions, [.toggleOpenRequested])

        // 401ms（長押し）-> 発火しない
        _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 2.0))
        let longPress = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 2.401))
        XCTAssertEqual(longPress.actions, [])

        // タイムスタンプ逆転 -> 発火しない
        _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 5.0))
        let negative = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 4.9))
        XCTAssertEqual(negative.actions, [])
    }

    func testSingleModifierDoesNotTriggerWhenCombinedWithOtherKeys() {
        var machine = InputControlStateMachine()

        // Option + Space
        _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 1.0))
        let spaceDown = machine.handle(.keyDown(keyCode: .space, modifiers: [.option], timestamp: 1.05))
        let spaceUp = machine.handle(.keyUp(keyCode: .space, modifiers: [.option], timestamp: 1.08))
        let optUp = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 1.12))

        XCTAssertEqual(spaceDown, .passThrough)
        XCTAssertEqual(spaceUp, .passThrough)
        XCTAssertEqual(optUp.actions, [])

        // Option + Arrow
        _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 2.0))
        _ = machine.handle(.keyDown(keyCode: .leftArrow, modifiers: [.option, .function], timestamp: 2.05))
        _ = machine.handle(.keyUp(keyCode: .leftArrow, modifiers: [.option, .function], timestamp: 2.08))
        let optUp2 = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 2.12))
        XCTAssertEqual(optUp2.actions, [])
    }

    func testSingleModifierDoesNotTriggerWhenCombinedWithOtherModifiersOrOppositeSide() {
        var machine = InputControlStateMachine()

        // 左 Option 単押しは右 Option 設定では発火しない
        _ = machine.handle(.flagsChanged(
            keyCode: .leftOption,
            modifiers: [.option],
            deviceFlags: ModifierKey.leftOption.deviceFlagMask,
            timestamp: 1.0
        ))
        let leftRelease = machine.handle(.flagsChanged(
            keyCode: .leftOption,
            modifiers: [],
            deviceFlags: 0,
            timestamp: 1.1
        ))
        XCTAssertEqual(leftRelease.actions, [])

        // 右 Option 押下中に Shift を併用 -> 発火しない
        _ = machine.handle(.flagsChanged(
            keyCode: .rightOption,
            modifiers: [.option],
            deviceFlags: ModifierKey.rightOption.deviceFlagMask,
            timestamp: 2.0
        ))
        _ = machine.handle(.flagsChanged(
            keyCode: .leftShift,
            modifiers: [.option, .shift],
            deviceFlags: ModifierKey.rightOption.deviceFlagMask | ModifierKey.leftShift.deviceFlagMask,
            timestamp: 2.05
        ))
        _ = machine.handle(.flagsChanged(
            keyCode: .leftShift,
            modifiers: [.option],
            deviceFlags: ModifierKey.rightOption.deviceFlagMask,
            timestamp: 2.08
        ))
        let rightAfterShift = machine.handle(.flagsChanged(
            keyCode: .rightOption,
            modifiers: [],
            deviceFlags: 0,
            timestamp: 2.12
        ))
        XCTAssertEqual(rightAfterShift.actions, [])

        // 左 Option を押したまま右 Option を短押し（デバイス依存フラグあり）-> 発火しない
        _ = machine.handle(.flagsChanged(
            keyCode: .leftOption,
            modifiers: [.option],
            deviceFlags: ModifierKey.leftOption.deviceFlagMask,
            timestamp: 3.0
        ))
        _ = machine.handle(.flagsChanged(
            keyCode: .rightOption,
            modifiers: [.option],
            deviceFlags: ModifierKey.leftOption.deviceFlagMask | ModifierKey.rightOption.deviceFlagMask,
            timestamp: 3.05
        ))
        let rightWhileLeftHeld = machine.handle(.flagsChanged(
            keyCode: .rightOption,
            modifiers: [.option],
            deviceFlags: ModifierKey.leftOption.deviceFlagMask,
            timestamp: 3.10
        ))
        XCTAssertEqual(rightWhileLeftHeld.actions, [])
        _ = machine.handle(.flagsChanged(
            keyCode: .leftOption,
            modifiers: [],
            deviceFlags: 0,
            timestamp: 3.15
        ))

        // 左 Option を押したまま右 Option を短押し（デバイス依存フラグなし）-> 発火しない
        _ = machine.handle(.flagsChanged(keyCode: .leftOption, modifiers: [.option], timestamp: 4.0))
        _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 4.05))
        let rightWithoutDeviceFlags = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 4.10))
        XCTAssertEqual(rightWithoutDeviceFlags.actions, [])
        _ = machine.handle(.flagsChanged(keyCode: .leftOption, modifiers: [], timestamp: 4.15))
    }

    func testSingleModifierCancelsOnMouseClickOrScrollDuringHold() {
        var machine = InputControlStateMachine()

        _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 1.0))
        _ = machine.handle(.mouseInteraction(kind: .leftDown, timestamp: 1.05))
        let releaseAfterClick = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 1.10))
        XCTAssertEqual(releaseAfterClick.actions, [])

        _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 2.0))
        _ = machine.handle(.mouseInteraction(kind: .scrollWheel, timestamp: 2.05))
        let releaseAfterScroll = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 2.10))
        XCTAssertEqual(releaseAfterScroll.actions, [])
    }

    func testSingleModifierWorksWithCapsLockEnabledButCancelsIfCapsLockPressedDuringTap() {
        var machine = InputControlStateMachine()

        // CapsLock が元々オンでも右 Option 単押しは発火する
        _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option, .capsLock], timestamp: 1.0))
        let releaseWithCaps = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.capsLock], timestamp: 1.1))
        XCTAssertEqual(releaseWithCaps.actions, [.toggleOpenRequested])

        // 押下中に CapsLock を押した場合は無効化
        _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 2.0))
        _ = machine.handle(.flagsChanged(keyCode: .capsLock, modifiers: [.option, .capsLock], timestamp: 2.05))
        let releaseAfterCaps = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.capsLock], timestamp: 2.1))
        XCTAssertEqual(releaseAfterCaps.actions, [])
    }

    func testAllEightSingleModifierKeysAreSupportedIndependently() {
        for modifier in ModifierKey.allCases {
            var machine = InputControlStateMachine(
                configuration: InputControlConfiguration(hotkey: .singleModifier(modifier))
            )

            // 反対側は発火しない
            _ = machine.handle(.flagsChanged(
                keyCode: modifier.oppositeSide.keyCode,
                modifiers: modifier.modifierFlag,
                deviceFlags: modifier.oppositeSide.deviceFlagMask,
                timestamp: 1.0
            ))
            let oppositeRelease = machine.handle(.flagsChanged(
                keyCode: modifier.oppositeSide.keyCode,
                modifiers: [],
                deviceFlags: 0,
                timestamp: 1.1
            ))
            XCTAssertEqual(oppositeRelease.actions, [], "Opposite side should not trigger for \(modifier)")

            // 対象側は短押しで発火する
            _ = machine.handle(.flagsChanged(
                keyCode: modifier.keyCode,
                modifiers: modifier.modifierFlag,
                deviceFlags: modifier.deviceFlagMask,
                timestamp: 2.0
            ))
            let targetRelease = machine.handle(.flagsChanged(
                keyCode: modifier.keyCode,
                modifiers: [],
                deviceFlags: 0,
                timestamp: 2.1
            ))
            XCTAssertEqual(targetRelease.actions, [.toggleOpenRequested], "Target should trigger for \(modifier)")
        }
    }

    // MARK: - Key Combination Hotkey

    func testKeyCombinationHotkeyTriggersConsumesDownRepeatAndUpAndRequiresExactModifiers() {
        let combo = KeyCombination(keyCode: .space, modifiers: [.command, .shift])
        XCTAssertTrue(combo.isValid)

        var machine = InputControlStateMachine(
            configuration: InputControlConfiguration(hotkey: .keyCombination(combo))
        )

        // 修飾キー不足は発火しない
        let missingShift = machine.handle(.keyDown(keyCode: .space, modifiers: [.command], timestamp: 1.0))
        XCTAssertEqual(missingShift, .passThrough)

        // 余分な修飾キーも発火しない
        let extraOption = machine.handle(.keyDown(keyCode: .space, modifiers: [.command, .shift, .option], timestamp: 1.1))
        XCTAssertEqual(extraOption, .passThrough)

        // 完全一致（CapsLock オンでも許可）で発火＋消費
        let exact = machine.handle(.keyDown(
            keyCode: .space,
            modifiers: [.command, .shift, .capsLock],
            isAutoRepeat: false,
            timestamp: 1.2
        ))
        XCTAssertEqual(exact.disposition, .consume)
        XCTAssertEqual(exact.actions, [.toggleOpenRequested])

        // オートリピートは消費しつつ再発火しない
        let repeatDown = machine.handle(.keyDown(
            keyCode: .space,
            modifiers: [.command, .shift],
            isAutoRepeat: true,
            timestamp: 1.5
        ))
        XCTAssertEqual(repeatDown.disposition, .consume)
        XCTAssertEqual(repeatDown.actions, [])

        // 対になる keyUp も消費する
        let up = machine.handle(.keyUp(keyCode: .space, modifiers: [.command, .shift], timestamp: 1.6))
        XCTAssertEqual(up.disposition, .consume)
        XCTAssertEqual(up.actions, [])
    }

    func testInvalidKeyCombinationDoesNotTrigger() {
        let noModifier = KeyCombination(keyCode: .space, modifiers: [])
        XCTAssertFalse(noModifier.isValid)

        let modifierAsMainKey = KeyCombination(keyCode: .rightOption, modifiers: [.command])
        XCTAssertFalse(modifierAsMainKey.isValid)

        var machine = InputControlStateMachine(
            configuration: InputControlConfiguration(hotkey: .keyCombination(noModifier))
        )
        let decision = machine.handle(.keyDown(keyCode: .space, modifiers: [], timestamp: 1.0))
        XCTAssertEqual(decision, .passThrough)
    }

    // MARK: - Standalone Function Keys (F13 - F19)

    func testAllFunctionKeysF13ThroughF19TriggerAndConsumeEvenWithSecondaryFnFlag() {
        XCTAssertEqual(FunctionKey.allCases, [.f13, .f14, .f15, .f16, .f17, .f18, .f19])

        for functionKey in FunctionKey.allCases {
            var machine = InputControlStateMachine(
                configuration: InputControlConfiguration(hotkey: .functionKey(functionKey))
            )

            // 修飾キー併用（Shift+F13 等）は単体ファンクションキーとして発火しない
            let modified = machine.handle(.keyDown(
                keyCode: functionKey.keyCode,
                modifiers: [.shift, .function],
                timestamp: 1.0
            ))
            XCTAssertEqual(modified, .passThrough, "Modified \(functionKey) should not trigger")

            // 単体押し（macOS が自動付与する .function フラグ付き）は発火＋消費
            let down = machine.handle(.keyDown(
                keyCode: functionKey.keyCode,
                modifiers: [.function],
                isAutoRepeat: false,
                timestamp: 2.0
            ))
            XCTAssertEqual(down.disposition, .consume, "\(functionKey) should be consumed")
            XCTAssertEqual(down.actions, [.toggleOpenRequested], "\(functionKey) should trigger")

            let repeatDown = machine.handle(.keyDown(
                keyCode: functionKey.keyCode,
                modifiers: [.function],
                isAutoRepeat: true,
                timestamp: 2.3
            ))
            XCTAssertEqual(repeatDown.disposition, .consume)
            XCTAssertEqual(repeatDown.actions, [])

            let up = machine.handle(.keyUp(
                keyCode: functionKey.keyCode,
                modifiers: [.function],
                timestamp: 2.4
            ))
            XCTAssertEqual(up.disposition, .consume)
            XCTAssertEqual(up.actions, [])
        }
    }

    // MARK: - Codable & Label Catalog

    func testHotkeyCodableRoundTripForAllVariants() throws {
        let samples: [Hotkey] = [
            .singleModifier(.rightOption),
            .keyCombination(KeyCombination(keyCode: .ansiK, modifiers: [.command, .option])),
            .functionKey(.f19),
        ]

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for sample in samples {
            let data = try encoder.encode(sample)
            let decoded = try decoder.decode(Hotkey.self, from: data)
            XCTAssertEqual(decoded, sample)
        }
    }

    func testCandidateLabelCatalogBuildsPhysicalKeyBindingsAndFiltersInvalidOrDuplicateLabels() {
        let defaults = CandidateLabelCatalog.makeBindings(candidateCount: 12)
        XCTAssertEqual(defaults.count, 12)
        XCTAssertEqual(defaults.map(\.label), CandidateLabelCatalog.defaultLabels)
        XCTAssertEqual(defaults.first, CandidateLabelBinding(keyCode: .ansiF, label: "f", candidateIndex: 0))
        XCTAssertEqual(defaults.last, CandidateLabelBinding(keyCode: .ansiE, label: "e", candidateIndex: 11))

        // 重複・大文字・無効文字を除外して連番を割り当てる
        let custom = CandidateLabelCatalog.makeBindings(
            labels: ["F", "f", "ab", "\t", "j", "d"],
            candidateCount: 3,
            startIndex: 12
        )
        XCTAssertEqual(custom, [
            CandidateLabelBinding(keyCode: .ansiF, label: "f", candidateIndex: 12),
            CandidateLabelBinding(keyCode: .ansiJ, label: "j", candidateIndex: 13),
            CandidateLabelBinding(keyCode: .ansiD, label: "d", candidateIndex: 14),
        ])
    }
}
