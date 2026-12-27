import Foundation
import XCTest
@testable import KokokamoCore

final class InputControlStateMachineTests: XCTestCase {
    private let pageOneBindings = CandidateLabelCatalog.makeBindings(candidateCount: 3, startIndex: 0)
    // f (0), j (1), d (2)

    private let pageTwoBindings = CandidateLabelCatalog.makeBindings(candidateCount: 2, startIndex: 3)
    // f (3), j (4)

    // MARK: - Label Selection & Consumption

    func testAssignedPhysicalLabelKeySelectsCandidateClosesAndConsumesDownRepeatAndUp() {
        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: pageOneBindings)

        let select = machine.handle(.keyDown(
            keyCode: .ansiJ,
            modifiers: [],
            isAutoRepeat: false,
            timestamp: 10.0
        ))
        XCTAssertEqual(select.disposition, .consume)
        XCTAssertEqual(select.actions, [
            .selectCandidate(CandidateLabelBinding(keyCode: .ansiJ, label: "j", candidateIndex: 1)),
        ])
        XCTAssertFalse(machine.isCandidateModeActive)

        // 直後に同じキーがオートリピートや keyUp になっても前面アプリへ漏らさない
        let repeatAfterClose = machine.handle(.keyDown(
            keyCode: .ansiJ,
            modifiers: [],
            isAutoRepeat: true,
            timestamp: 10.3
        ))
        XCTAssertEqual(repeatAfterClose, .consume)

        let upAfterClose = machine.handle(.keyUp(keyCode: .ansiJ, modifiers: [], timestamp: 10.4))
        XCTAssertEqual(upAfterClose, .consume)

        // 閉じた後の新しいキー入力は通常どおり前面アプリへ通る
        let normalNextKey = machine.handle(.keyDown(keyCode: .ansiJ, modifiers: [], timestamp: 11.0))
        XCTAssertEqual(normalNextKey, .passThrough)
    }

    func testAssignedLabelKeyMatchesEvenWhenCapsLockIsOn() {
        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: pageOneBindings)

        let select = machine.handle(.keyDown(
            keyCode: .ansiF,
            modifiers: [.capsLock],
            timestamp: 10.0
        ))
        XCTAssertEqual(select.disposition, .consume)
        XCTAssertEqual(select.actions, [
            .selectCandidate(CandidateLabelBinding(keyCode: .ansiF, label: "f", candidateIndex: 0)),
        ])
    }

    func testModifierPlusLabelKeyTreatedAsUnassignedShortcutClosesAndPassesThrough() {
        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: pageOneBindings)

        // Cmd+F はラベル "f" ではなくアプリの検索ショートカットとして通す
        let cmdF = machine.handle(.keyDown(keyCode: .ansiF, modifiers: [.command], timestamp: 10.0))
        XCTAssertEqual(cmdF.disposition, .passThrough)
        XCTAssertEqual(cmdF.actions, [.closeCandidates(.unassignedKey)])
        XCTAssertFalse(machine.isCandidateModeActive)
    }

    // MARK: - Unassigned Keys Close & Pass Through

    func testUnassignedNormalKeyClosesAndPassesThroughToFrontmostApp() {
        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: pageOneBindings)

        // k は既定ラベル文字群に含まれるが、現在ページ（3件: f/j/d）には未割当
        let unassignedK = machine.handle(.keyDown(keyCode: .ansiK, modifiers: [], timestamp: 10.0))
        XCTAssertEqual(unassignedK.disposition, .passThrough)
        XCTAssertEqual(unassignedK.actions, [.closeCandidates(.unassignedKey)])
        XCTAssertFalse(machine.isCandidateModeActive)

        // keyUp もそのまま通す
        let keyUpK = machine.handle(.keyUp(keyCode: .ansiK, modifiers: [], timestamp: 10.05))
        XCTAssertEqual(keyUpK, .passThrough)
    }

    // MARK: - Esc, Tab, Shift+Tab

    func testEscapeClosesAndConsumesButCommandOptionEscapePassesThrough() {
        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: pageOneBindings)

        let esc = machine.handle(.keyDown(keyCode: .escape, modifiers: [], timestamp: 10.0))
        XCTAssertEqual(esc.disposition, .consume)
        XCTAssertEqual(esc.actions, [.closeCandidates(.escapeKey)])
        XCTAssertFalse(machine.isCandidateModeActive)
        XCTAssertEqual(machine.handle(.keyUp(keyCode: .escape, modifiers: [], timestamp: 10.05)), .consume)

        // Cmd+Option+Esc（強制終了ショートカット）は閉じてそのまま通す
        machine.activateCandidateMode(bindings: pageOneBindings)
        let forceQuit = machine.handle(.keyDown(
            keyCode: .escape,
            modifiers: [.command, .option],
            timestamp: 11.0
        ))
        XCTAssertEqual(forceQuit.disposition, .passThrough)
        XCTAssertEqual(forceQuit.actions, [.closeCandidates(.unassignedKey)])
    }

    func testTabAndShiftTabSwitchPagesWhileKeepingCandidateModeActiveAndConsumingEvents() {
        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: pageOneBindings)

        // Tab -> 次ページ（アクティブ維持・消費）
        let tabDown = machine.handle(.keyDown(keyCode: .tab, modifiers: [], timestamp: 10.0))
        XCTAssertEqual(tabDown.disposition, .consume)
        XCTAssertEqual(tabDown.actions, [.switchPage(.next)])
        XCTAssertTrue(machine.isCandidateModeActive)

        // オートリピートは消費しつつ暴走切替しない
        let tabRepeat = machine.handle(.keyDown(keyCode: .tab, modifiers: [], isAutoRepeat: true, timestamp: 10.2))
        XCTAssertEqual(tabRepeat, .consume)
        XCTAssertEqual(machine.handle(.keyUp(keyCode: .tab, modifiers: [], timestamp: 10.25)), .consume)

        // ページ更新後、2ページ目のラベルが有効になり、未割当となった d は閉じる＆スルーになる
        machine.updateCandidateBindings(pageTwoBindings)

        // Shift 押下だけでは閉じず、Shift+Tab で前ページへ切替
        let shiftDown = machine.handle(.flagsChanged(keyCode: .leftShift, modifiers: [.shift], timestamp: 11.0))
        XCTAssertEqual(shiftDown, .passThrough)
        XCTAssertTrue(machine.isCandidateModeActive)

        let shiftTab = machine.handle(.keyDown(keyCode: .tab, modifiers: [.shift], timestamp: 11.05))
        XCTAssertEqual(shiftTab.disposition, .consume)
        XCTAssertEqual(shiftTab.actions, [.switchPage(.previous)])
        XCTAssertTrue(machine.isCandidateModeActive)

        XCTAssertEqual(machine.handle(.keyUp(keyCode: .tab, modifiers: [.shift], timestamp: 11.1)), .consume)
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: .leftShift, modifiers: [], timestamp: 11.15)), .passThrough)

        // 2ページ目の "f" (candidateIndex 3) を選択
        let selectPageTwoF = machine.handle(.keyDown(keyCode: .ansiF, modifiers: [], timestamp: 12.0))
        XCTAssertEqual(selectPageTwoF.disposition, .consume)
        XCTAssertEqual(selectPageTwoF.actions, [
            .selectCandidate(CandidateLabelBinding(keyCode: .ansiF, label: "f", candidateIndex: 3)),
        ])
    }

    func testCommandTabClosesAndPassesThroughForAppSwitcher() {
        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: pageOneBindings)

        let cmdTab = machine.handle(.keyDown(keyCode: .tab, modifiers: [.command], timestamp: 10.0))
        XCTAssertEqual(cmdTab.disposition, .passThrough)
        XCTAssertEqual(cmdTab.actions, [.closeCandidates(.unassignedKey)])
        XCTAssertFalse(machine.isCandidateModeActive)
    }

    // MARK: - Hotkey Re-Press While Active

    func testSingleModifierHotkeyRepressWhileActiveConsumesPressAndReleaseAndCloses() {
        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: pageOneBindings)

        let press = machine.handle(.flagsChanged(
            keyCode: .rightOption,
            modifiers: [.option],
            deviceFlags: ModifierKey.rightOption.deviceFlagMask,
            timestamp: 10.0
        ))
        XCTAssertEqual(press, .consume)
        XCTAssertTrue(machine.isCandidateModeActive)

        let release = machine.handle(.flagsChanged(
            keyCode: .rightOption,
            modifiers: [],
            deviceFlags: 0,
            timestamp: 10.12
        ))
        XCTAssertEqual(release.disposition, .consume)
        XCTAssertEqual(release.actions, [.closeCandidates(.hotkey)])
        XCTAssertFalse(machine.isCandidateModeActive)
    }

    func testSingleModifierLongPressWhileActiveDoesNotCloseAndConsumesMatchingRelease() {
        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: pageOneBindings)

        let press = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 10.0))
        XCTAssertEqual(press, .consume)

        let lateRelease = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 10.6))
        XCTAssertEqual(lateRelease.disposition, .consume)
        XCTAssertEqual(lateRelease.actions, [])
        XCTAssertTrue(machine.isCandidateModeActive)
    }

    func testSingleModifierLeftShiftHotkeyStillAllowsShiftTabPreviousPageWhileActive() {
        var machine = InputControlStateMachine(
            configuration: InputControlConfiguration(hotkey: .singleModifier(.leftShift))
        )
        machine.activateCandidateMode(bindings: pageOneBindings)

        let shiftDown = machine.handle(.flagsChanged(keyCode: .leftShift, modifiers: [.shift], timestamp: 10.0))
        XCTAssertEqual(shiftDown, .consume)

        let shiftTab = machine.handle(.keyDown(keyCode: .tab, modifiers: [.shift], timestamp: 10.05))
        XCTAssertEqual(shiftTab.disposition, .consume)
        XCTAssertEqual(shiftTab.actions, [.switchPage(.previous)])
        XCTAssertTrue(machine.isCandidateModeActive)

        XCTAssertEqual(machine.handle(.keyUp(keyCode: .tab, modifiers: [.shift], timestamp: 10.08)), .consume)

        // Tab を併用したため Left Shift を離しても閉じず、消費済み押下と対になる離上のみ消費する
        let shiftUp = machine.handle(.flagsChanged(keyCode: .leftShift, modifiers: [], timestamp: 10.12))
        XCTAssertEqual(shiftUp.disposition, .consume)
        XCTAssertEqual(shiftUp.actions, [])
        XCTAssertTrue(machine.isCandidateModeActive)
    }

    func testKeyCombinationAndFunctionKeyHotkeyRepressWhileActiveClosesAndConsumes() {
        var comboMachine = InputControlStateMachine(
            configuration: InputControlConfiguration(
                hotkey: .keyCombination(KeyCombination(keyCode: .space, modifiers: [.option]))
            )
        )
        comboMachine.activateCandidateMode(bindings: pageOneBindings)
        let comboClose = comboMachine.handle(.keyDown(keyCode: .space, modifiers: [.option], timestamp: 1.0))
        XCTAssertEqual(comboClose.disposition, .consume)
        XCTAssertEqual(comboClose.actions, [.closeCandidates(.hotkey)])
        XCTAssertFalse(comboMachine.isCandidateModeActive)
        XCTAssertEqual(comboMachine.handle(.keyUp(keyCode: .space, modifiers: [.option], timestamp: 1.05)), .consume)

        var fnMachine = InputControlStateMachine(
            configuration: InputControlConfiguration(hotkey: .functionKey(.f15))
        )
        fnMachine.activateCandidateMode(bindings: pageOneBindings)
        let fnClose = fnMachine.handle(.keyDown(keyCode: .f15, modifiers: [.function], timestamp: 2.0))
        XCTAssertEqual(fnClose.disposition, .consume)
        XCTAssertEqual(fnClose.actions, [.closeCandidates(.hotkey)])
        XCTAssertFalse(fnMachine.isCandidateModeActive)
        XCTAssertEqual(fnMachine.handle(.keyUp(keyCode: .f15, modifiers: [.function], timestamp: 2.05)), .consume)
    }

    // MARK: - External Events & Tap Disabled

    func testMouseInteractionAndFrontmostApplicationChangeCloseCandidatesAndPassThrough() {
        for kind in [MouseInteractionKind.leftDown, .rightDown, .otherDown, .scrollWheel] {
            var machine = InputControlStateMachine()
            machine.activateCandidateMode(bindings: pageOneBindings)

            let decision = machine.handle(.mouseInteraction(kind: kind, timestamp: 10.0))
            XCTAssertEqual(decision.disposition, .passThrough)
            XCTAssertEqual(decision.actions, [.closeCandidates(.mouseInteraction)])
            XCTAssertFalse(machine.isCandidateModeActive)
        }

        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: pageOneBindings)
        let appChanged = machine.handle(.frontmostApplicationChanged)
        XCTAssertEqual(appChanged.disposition, .passThrough)
        XCTAssertEqual(appChanged.actions, [.closeCandidates(.frontmostApplicationChanged)])
        XCTAssertFalse(machine.isCandidateModeActive)
    }

    func testTapDisabledEventsNotifyUpperLayerAndCloseCandidatesOnPermissionRevocation() {
        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: pageOneBindings)

        let timeout = machine.handle(.tapDisabledByTimeout)
        XCTAssertEqual(timeout.disposition, .passThrough)
        XCTAssertEqual(timeout.actions, [.tapRecoveredFromTimeout])
        XCTAssertTrue(machine.isCandidateModeActive)

        let revoked = machine.handle(.tapDisabledByUserInput)
        XCTAssertEqual(revoked.disposition, .passThrough)
        XCTAssertEqual(revoked.actions, [
            .closeCandidates(.eventTapDisabled),
            .tapPermissionRevoked,
        ])
        XCTAssertFalse(machine.isCandidateModeActive)
    }

    // MARK: - Held Keys

    func testSingleModifierTapDoesNotFireWhileNormalKeyIsHeld() {
        for isActive in [false, true] {
            var machine = InputControlStateMachine()
            if isActive {
                machine.activateCandidateMode(bindings: pageOneBindings)
            }
            // 未割当キーは候補を閉じるため、候補表示中は表示を保つ Tab を使う。
            let held: PhysicalKeyCode = isActive ? .tab : .space
            _ = machine.handle(.keyDown(keyCode: held, modifiers: [], timestamp: 1.0))
            let press = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 1.05))
            _ = machine.handle(.keyUp(keyCode: held, modifiers: [.option], timestamp: 1.10))
            let release = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 1.15))

            XCTAssertEqual(press, .passThrough)
            XCTAssertEqual(release, .passThrough)
            XCTAssertEqual(machine.isCandidateModeActive, isActive)

            // 通常キーを離した後の単押しは再び発火する。
            _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 2.0))
            let next = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 2.1))
            XCTAssertEqual(next.actions, [isActive ? .closeCandidates(.hotkey) : .toggleOpenRequested])
        }
    }

    func testTapDisabledEventsForgetHeldKeysSoHotkeyRecovers() {
        for event in [InputEvent.tapDisabledByTimeout, .tapDisabledByUserInput] {
            var machine = InputControlStateMachine()
            _ = machine.handle(.keyDown(keyCode: .space, modifiers: [], timestamp: 1.0))
            _ = machine.handle(event)

            _ = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [.option], timestamp: 2.0))
            let release = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 2.1))
            XCTAssertEqual(release.actions, [.toggleOpenRequested])
        }
    }

    func testAutoRepeatOfKeyHeldBeforeActivationDoesNotSelectCandidate() {
        var machine = InputControlStateMachine()
        _ = machine.handle(.keyDown(keyCode: .ansiF, modifiers: [], timestamp: 1.0))
        machine.activateCandidateMode(bindings: pageOneBindings)

        let repeated = machine.handle(.keyDown(keyCode: .ansiF, modifiers: [], isAutoRepeat: true, timestamp: 1.5))
        XCTAssertEqual(repeated, .passThrough)
        XCTAssertTrue(machine.isCandidateModeActive)
        XCTAssertEqual(machine.handle(.keyUp(keyCode: .ansiF, modifiers: [], timestamp: 1.6)), .passThrough)

        let fresh = machine.handle(.keyDown(keyCode: .ansiF, modifiers: [], timestamp: 2.0))
        XCTAssertEqual(fresh.disposition, .consume)
        XCTAssertFalse(machine.isCandidateModeActive)
    }

    func testHotkeyRepressSpanningSearchCompletionClosesCandidatesAndPassesRelease() {
        var machine = InputControlStateMachine()
        machine.beginPendingSearch()

        let press = machine.handle(.flagsChanged(
            keyCode: .rightOption,
            modifiers: [.option],
            deviceFlags: ModifierKey.rightOption.deviceFlagMask,
            timestamp: 1.0
        ))
        XCTAssertEqual(press.disposition, .passThrough)

        machine.activateCandidateMode(bindings: pageOneBindings)

        let release = machine.handle(.flagsChanged(keyCode: .rightOption, modifiers: [], timestamp: 1.1))
        XCTAssertEqual(release.disposition, .passThrough)
        XCTAssertEqual(release.actions, [.closeCandidates(.hotkey)])
        XCTAssertFalse(machine.isCandidateModeActive)
    }

    func testReservedKeysInBindingsAreIgnored() {
        var machine = InputControlStateMachine()
        machine.activateCandidateMode(bindings: [
            CandidateLabelBinding(keyCode: .escape, label: "esc", candidateIndex: 0),
            CandidateLabelBinding(keyCode: .tab, label: "tab", candidateIndex: 1),
            CandidateLabelBinding(keyCode: .ansiF, label: "f", candidateIndex: 2),
        ])

        let tab = machine.handle(.keyDown(keyCode: .tab, modifiers: [], timestamp: 1.0))
        XCTAssertEqual(tab.actions, [.switchPage(.next)])

        let esc = machine.handle(.keyDown(keyCode: .escape, modifiers: [], timestamp: 2.0))
        XCTAssertEqual(esc.actions, [.closeCandidates(.escapeKey)])
    }
}
