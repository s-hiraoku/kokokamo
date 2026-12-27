import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import KokokamoCore

final class SystemEventTapAndEngineTests: XCTestCase {
    // MARK: - Test Doubles

    private final class MockEventTapDriver: CGEventTapDriving {
        final class FakeHandle {
            var isEnabled = false
            var isInvalidated = false
        }

        var shouldFailCreate = false
        var failReenable = false
        private(set) var lastLocation: CGEventTapLocation?
        private(set) var lastPlace: CGEventTapPlacement?
        private(set) var lastOptions: CGEventTapOptions?
        private(set) var lastMask: CGEventMask?
        private(set) var enableCalls: [Bool] = []
        private(set) var activeHandle: FakeHandle?
        private var callback: ((CGEventType, CGEvent) -> Unmanaged<CGEvent>?)?

        func createTap(
            location: CGEventTapLocation,
            place: CGEventTapPlacement,
            options: CGEventTapOptions,
            eventsOfInterest: CGEventMask,
            callback: @escaping (CGEventType, CGEvent) -> Unmanaged<CGEvent>?
        ) -> AnyObject? {
            lastLocation = location
            lastPlace = place
            lastOptions = options
            lastMask = eventsOfInterest

            if shouldFailCreate {
                return nil
            }
            let handle = FakeHandle()
            activeHandle = handle
            self.callback = callback
            return handle
        }

        func setTapEnabled(_ handle: AnyObject, enabled: Bool) {
            guard let fake = handle as? FakeHandle else { return }
            enableCalls.append(enabled)
            if enabled && failReenable {
                fake.isEnabled = false
            } else {
                fake.isEnabled = enabled
            }
        }

        func isTapEnabled(_ handle: AnyObject) -> Bool {
            (handle as? FakeHandle)?.isEnabled ?? false
        }

        func invalidateTap(_ handle: AnyObject) {
            guard let fake = handle as? FakeHandle else { return }
            fake.isEnabled = false
            fake.isInvalidated = true
            callback = nil
        }

        @discardableResult
        func emit(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
            callback?(type, event)
        }
    }

    private struct StaticPermissionChecker: EventTapPermissionChecking {
        let status: EventTapPermissionStatus
        func currentStatus() -> EventTapPermissionStatus { status }
    }

    private final class ActionRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [InputControlAction] = []

        func append(_ action: InputControlAction) {
            lock.lock()
            items.append(action)
            lock.unlock()
        }

        var snapshot: [InputControlAction] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
    }

    // MARK: - Helpers

    private func makeKeyCGEvent(
        keyCode: PhysicalKeyCode,
        keyDown: Bool,
        flags: CGEventFlags = [],
        isAutoRepeat: Bool = false,
        unicodeString: String? = nil,
        timestampSeconds: TimeInterval = 100.0
    ) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(
            keyboardEventSource: nil,
            virtualKey: CGKeyCode(keyCode.rawValue),
            keyDown: keyDown
        ))
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isAutoRepeat ? 1 : 0)
        event.timestamp = CGEventTimestamp(timestampSeconds * 1_000_000_000.0)
        if let unicodeString {
            var utf16 = Array(unicodeString.utf16)
            event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
        }
        return event
    }

    // MARK: - Suspension

    func testHeldNormalKeysSurviveSuspensionAndBlockSingleModifierTap() throws {
        let driver = MockEventTapDriver()
        let engine = InputControlEngine(
            eventTap: CGEventTapManager(driver: driver),
            frontmostAppObserver: WorkspaceFrontmostApplicationObserver(workspaceCenter: NotificationCenter())
        )
        let recorder = ActionRecorder()
        engine.onAction = { recorder.append($0) }
        try engine.start()

        func emitKey(_ keyCode: PhysicalKeyCode, down: Bool, at time: TimeInterval) throws {
            let event = try makeKeyCGEvent(keyCode: keyCode, keyDown: down, timestampSeconds: time)
            driver.emit(type: down ? .keyDown : .keyUp, event: event)
        }
        func tapRightOption(at time: TimeInterval) throws {
            for (down, timestamp) in [(true, time), (false, time + 0.1)] {
                let event = try makeKeyCGEvent(
                    keyCode: ModifierKey.rightOption.keyCode,
                    keyDown: down,
                    flags: down ? .maskAlternate : [],
                    timestampSeconds: timestamp
                )
                driver.emit(type: .flagsChanged, event: event)
            }
        }

        // 停止前から押しているキーと、停止中に押し始めたキーの両方を復帰後も保持する。
        try emitKey(.ansiF, down: true, at: 1.0)
        engine.isSuspended = true
        try emitKey(.ansiJ, down: true, at: 2.0)
        engine.isSuspended = false

        try tapRightOption(at: 3.0)
        try emitKey(.ansiF, down: false, at: 4.0)
        try tapRightOption(at: 5.0)
        XCTAssertEqual(recorder.snapshot, [])

        // 停止中の離上も反映され、すべて離せばホットキーは復帰する。
        engine.isSuspended = true
        try emitKey(.ansiJ, down: false, at: 6.0)
        engine.isSuspended = false
        try tapRightOption(at: 7.0)
        XCTAssertEqual(recorder.snapshot, [.toggleOpenRequested])
    }

    // MARK: - CGEvent Physical Keycode & Japanese IME Consumption

    func testJapaneseUnicodePayloadStillMatchesPhysicalKeyCodeAndReturnsNilToPreventLeakage() throws {
        let driver = MockEventTapDriver()
        let tapManager = CGEventTapManager(driver: driver)
        let workspaceCenter = NotificationCenter()
        let observer = WorkspaceFrontmostApplicationObserver(workspaceCenter: workspaceCenter)
        let engine = InputControlEngine(eventTap: tapManager, frontmostAppObserver: observer)

        let recorder = ActionRecorder()
        engine.onAction = { recorder.append($0) }
        try engine.start()

        engine.activateCandidateMode(bindings: CandidateLabelCatalog.makeBindings(candidateCount: 3))

        // 日本語 IME オン相当: 物理キー F (0x03) に日本語文字 "は" が載っていても物理キーコード基準で判定し nil で消費する
        let fDownWithJapanese = try makeKeyCGEvent(
            keyCode: .ansiF,
            keyDown: true,
            unicodeString: "は",
            timestampSeconds: 10.0
        )
        let downResult = driver.emit(type: .keyDown, event: fDownWithJapanese)
        XCTAssertNil(downResult, "Matched label key must return nil from CGEventTap (.defaultTap) so nothing leaks to frontmost app/IME")

        // 対になる keyUp も nil で消費する
        let fUpWithJapanese = try makeKeyCGEvent(
            keyCode: .ansiF,
            keyDown: false,
            unicodeString: "は",
            timestampSeconds: 10.05
        )
        let upResult = driver.emit(type: .keyUp, event: fUpWithJapanese)
        XCTAssertNil(upResult)

        XCTAssertEqual(recorder.snapshot, [
            .selectCandidate(CandidateLabelBinding(keyCode: .ansiF, label: "f", candidateIndex: 0)),
        ])
        XCTAssertFalse(engine.isCandidateModeActive)

        // 未割当キー Z (0x06) に日本語文字 "つ" が載った場合は候補表示を閉じてイベントをそのまま通す
        engine.activateCandidateMode(bindings: CandidateLabelCatalog.makeBindings(candidateCount: 3))
        let zDownWithJapanese = try makeKeyCGEvent(
            keyCode: .ansiZ,
            keyDown: true,
            unicodeString: "つ",
            timestampSeconds: 11.0
        )
        let passResult = driver.emit(type: .keyDown, event: zDownWithJapanese)
        XCTAssertNotNil(passResult, "Unassigned key must pass through to frontmost app")
        XCTAssertEqual(recorder.snapshot.last, .closeCandidates(.unassignedKey))
        XCTAssertFalse(engine.isCandidateModeActive)
    }

    func testCGEventTranslatorExtractsPhysicalKeyCodeFlagsDeviceFlagsRepeatAndTimestamp() throws {
        let rawFlags = CGEventFlags(
            rawValue: CGEventFlags.maskAlternate.rawValue
                | CGEventFlags.maskNonCoalesced.rawValue
                | ModifierKey.rightOption.deviceFlagMask
        )
        let event = try makeKeyCGEvent(
            keyCode: .rightOption,
            keyDown: true,
            flags: rawFlags,
            timestampSeconds: 42.5
        )

        let translated = CGEventInputTranslator.translate(type: .flagsChanged, event: event)
        XCTAssertEqual(
            translated,
            .flagsChanged(
                keyCode: .rightOption,
                modifiers: [.option],
                deviceFlags: ModifierKey.rightOption.deviceFlagMask,
                timestamp: 42.5
            )
        )

        let repeatEvent = try makeKeyCGEvent(
            keyCode: .tab,
            keyDown: true,
            flags: .maskShift,
            isAutoRepeat: true,
            timestampSeconds: 43.0
        )
        XCTAssertEqual(
            CGEventInputTranslator.translate(type: .keyDown, event: repeatEvent),
            .keyDown(keyCode: .tab, modifiers: [.shift], isAutoRepeat: true, timestamp: 43.0)
        )
    }

    // MARK: - CGEventTapManager Configuration, Timeout Recovery & Permission Revocation

    func testCGEventTapManagerUsesDefaultTapAndRecoversFromTimeout() throws {
        let driver = MockEventTapDriver()
        let tapManager = CGEventTapManager(driver: driver)
        let observer = WorkspaceFrontmostApplicationObserver(workspaceCenter: NotificationCenter())
        let engine = InputControlEngine(eventTap: tapManager, frontmostAppObserver: observer)

        let recorder = ActionRecorder()
        engine.onAction = { recorder.append($0) }

        try engine.start()

        XCTAssertEqual(driver.lastLocation, .cgSessionEventTap)
        XCTAssertEqual(driver.lastPlace, .headInsertEventTap)
        XCTAssertEqual(driver.lastOptions, .defaultTap)
        XCTAssertEqual(driver.lastMask, CGEventInputTranslator.eventMask)
        XCTAssertEqual(driver.enableCalls, [true])
        XCTAssertTrue(engine.isRunning)

        // OS により tapDisabledByTimeout で無効化されても即座に再有効化される
        driver.activeHandle?.isEnabled = false
        let dummyEvent = try makeKeyCGEvent(keyCode: .ansiA, keyDown: true)
        _ = driver.emit(type: .tapDisabledByTimeout, event: dummyEvent)

        XCTAssertEqual(driver.enableCalls, [true, true])
        XCTAssertEqual(driver.activeHandle?.isEnabled, true)
        XCTAssertEqual(recorder.snapshot, [.tapRecoveredFromTimeout])
    }

    func testCGEventTapManagerEscalatesToPermissionRevokedWhenTimeoutReenableFailsOrUserInputDisablesTap() throws {
        let driver = MockEventTapDriver()
        let tapManager = CGEventTapManager(driver: driver)
        let observer = WorkspaceFrontmostApplicationObserver(workspaceCenter: NotificationCenter())
        let engine = InputControlEngine(eventTap: tapManager, frontmostAppObserver: observer)

        let recorder = ActionRecorder()
        engine.onAction = { recorder.append($0) }
        try engine.start()

        // 権限取消等で再有効化に失敗したケース
        engine.activateCandidateMode(bindings: CandidateLabelCatalog.makeBindings(candidateCount: 2))
        driver.failReenable = true
        driver.activeHandle?.isEnabled = false
        let dummyEvent = try makeKeyCGEvent(keyCode: .ansiA, keyDown: true)
        _ = driver.emit(type: .tapDisabledByTimeout, event: dummyEvent)

        XCTAssertEqual(recorder.snapshot, [
            .closeCandidates(.eventTapDisabled),
            .tapPermissionRevoked,
        ])
        XCTAssertFalse(engine.isCandidateModeActive)

        // tapDisabledByUserInput は再有効化せず上位へ通知する
        let enableCountBeforeUserDisable = driver.enableCalls.count
        engine.activateCandidateMode(bindings: CandidateLabelCatalog.makeBindings(candidateCount: 2))
        _ = driver.emit(type: .tapDisabledByUserInput, event: dummyEvent)

        XCTAssertEqual(driver.enableCalls.count, enableCountBeforeUserDisable)
        XCTAssertEqual(Array(recorder.snapshot.suffix(2)), [
            .closeCandidates(.eventTapDisabled),
            .tapPermissionRevoked,
        ])
        XCTAssertFalse(engine.isCandidateModeActive)
    }

    func testStartThrowsPermissionDeniedAndStopsFrontmostObserverOnFailure() {
        let driver = MockEventTapDriver()
        driver.shouldFailCreate = true
        let deniedStatus = EventTapPermissionStatus(
            isAccessibilityTrusted: false,
            isListenEventAccessGranted: true
        )
        let tapManager = CGEventTapManager(
            driver: driver,
            permissionChecker: StaticPermissionChecker(status: deniedStatus)
        )
        let workspaceCenter = NotificationCenter()
        let observer = WorkspaceFrontmostApplicationObserver(workspaceCenter: workspaceCenter)
        let engine = InputControlEngine(eventTap: tapManager, frontmostAppObserver: observer)

        XCTAssertThrowsError(try engine.start()) { error in
            XCTAssertEqual(error as? EventTapStartError, .permissionDenied(deniedStatus))
        }
        XCTAssertFalse(engine.isRunning)

        // 失敗後に前面アプリ切替通知を投げてもリーク・誤通知しない
        let recorder = ActionRecorder()
        engine.onAction = { recorder.append($0) }
        engine.activateCandidateMode(bindings: CandidateLabelCatalog.makeBindings(candidateCount: 1))
        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        XCTAssertTrue(engine.isCandidateModeActive)
        XCTAssertTrue(recorder.snapshot.isEmpty)
    }

    // MARK: - Frontmost App Observer & Re-Entrant End-to-End Flow

    func testEndToEndEngineFlowWithReentrantActivationPageSwitchAndFrontmostAppAutoClose() throws {
        let driver = MockEventTapDriver()
        let tapManager = CGEventTapManager(driver: driver)
        let workspaceCenter = NotificationCenter()
        let observer = WorkspaceFrontmostApplicationObserver(workspaceCenter: workspaceCenter)
        let engine = InputControlEngine(eventTap: tapManager, frontmostAppObserver: observer)

        let recorder = ActionRecorder()
        let page1 = CandidateLabelCatalog.makeBindings(candidateCount: 2, startIndex: 0)
        let page2 = CandidateLabelCatalog.makeBindings(candidateCount: 2, startIndex: 2)

        // onAction 内からの再入呼び出し（activate / updateBindings）がデッドロックしないことも検証
        engine.onAction = { [weak engine] action in
            recorder.append(action)
            switch action {
            case .toggleOpenRequested:
                engine?.activateCandidateMode(bindings: page1)
            case .switchPage(.next):
                engine?.updateCandidateBindings(page2)
            default:
                break
            }
        }

        try engine.start()

        // 1. 右 Option 単押しで開く
        let optDown = try makeKeyCGEvent(
            keyCode: .rightOption,
            keyDown: true,
            flags: CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | ModifierKey.rightOption.deviceFlagMask),
            timestampSeconds: 1.0
        )
        let optUp = try makeKeyCGEvent(
            keyCode: .rightOption,
            keyDown: false,
            flags: [],
            timestampSeconds: 1.15
        )
        XCTAssertNotNil(driver.emit(type: .flagsChanged, event: optDown))
        XCTAssertNotNil(driver.emit(type: .flagsChanged, event: optUp))
        XCTAssertTrue(engine.isCandidateModeActive)

        // 2. Tab で 2ページ目へ切替（消費される）
        let tabDown = try makeKeyCGEvent(keyCode: .tab, keyDown: true, timestampSeconds: 2.0)
        XCTAssertNil(driver.emit(type: .keyDown, event: tabDown))

        // 3. 2ページ目の "j" (candidateIndex 3) を選択（消費され閉じる）
        let jDown = try makeKeyCGEvent(keyCode: .ansiJ, keyDown: true, timestampSeconds: 2.5)
        XCTAssertNil(driver.emit(type: .keyDown, event: jDown))
        XCTAssertFalse(engine.isCandidateModeActive)

        // 4. 再度開いた後、前面アプリ切り替え通知で自動クローズする
        engine.activateCandidateMode(bindings: page1)
        XCTAssertTrue(engine.isCandidateModeActive)
        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        XCTAssertFalse(engine.isCandidateModeActive)

        // 5. stop() はアクティブな候補表示を閉じてタップを無効化する
        engine.activateCandidateMode(bindings: page1)
        engine.stop()
        XCTAssertFalse(engine.isCandidateModeActive)
        XCTAssertFalse(engine.isRunning)
        XCTAssertEqual(driver.activeHandle?.isInvalidated, true)

        XCTAssertEqual(recorder.snapshot, [
            .toggleOpenRequested,
            .switchPage(.next),
            .selectCandidate(CandidateLabelBinding(keyCode: .ansiJ, label: "j", candidateIndex: 3)),
            .closeCandidates(.frontmostApplicationChanged),
            .closeCandidates(.explicit),
        ])
    }
}
