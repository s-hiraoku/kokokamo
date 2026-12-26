import AppKit
import Foundation
import XCTest
@testable import KokokamoCore

final class CaptureLifecycleTests: XCTestCase {
    private let builtIn = CameraDeviceInfo(
        id: CameraIdentifier(uniqueID: "builtin"),
        localizedName: "FaceTime HD Camera",
        isBuiltIn: true
    )

    func testSleepAndScreenLockAutoStopAndAutoResume() {
        var machine = CaptureLifecycleStateMachine(
            authorizationStatus: .authorized,
            selectedCamera: builtIn
        )

        let started = machine.start()
        XCTAssertEqual(started.state, .running(builtIn))
        XCTAssertEqual(started.cameraToStart, builtIn)

        // Screen locks -> stops session
        let locked = machine.systemDidSuspend(.screenLocked)
        XCTAssertEqual(locked.state, .suspended([.screenLocked]))
        XCTAssertTrue(locked.shouldStopSession)

        // Screen sleeps and system sleeps while locked -> stays suspended
        let screenSlept = machine.systemDidSuspend(.screenSleep)
        XCTAssertEqual(screenSlept.state, .suspended([.screenLocked, .screenSleep]))
        let systemSlept = machine.systemDidSuspend(.systemSleep)
        XCTAssertEqual(systemSlept.state, .suspended([.screenLocked, .screenSleep, .systemSleep]))

        // System wakes and screen wakes while STILL locked -> must NOT resume yet
        let systemWoke = machine.systemDidResume(.systemSleep)
        XCTAssertEqual(systemWoke.state, .suspended([.screenLocked, .screenSleep]))
        XCTAssertNil(systemWoke.cameraToStart)

        let screenWoke = machine.systemDidResume(.screenSleep)
        XCTAssertEqual(screenWoke.state, .suspended([.screenLocked]))
        XCTAssertNil(screenWoke.cameraToStart)

        // Screen unlocks -> all suspension reasons cleared -> automatically resumes
        let unlocked = machine.systemDidResume(.screenLocked)
        XCTAssertEqual(unlocked.state, .running(builtIn))
        XCTAssertEqual(unlocked.cameraToStart, builtIn)
    }

    func testManualPauseIsPreservedAcrossSleepWakeAndScreenLockUnlock() {
        var machine = CaptureLifecycleStateMachine(
            authorizationStatus: .authorized,
            selectedCamera: builtIn
        )
        _ = machine.start()

        let paused = machine.pause()
        XCTAssertEqual(paused.state, .pausedByUser)
        XCTAssertTrue(paused.shouldStopSession)

        // System sleeps, screen sleeps, screen locks
        _ = machine.systemDidSuspend(.systemSleep)
        _ = machine.systemDidSuspend(.screenSleep)
        _ = machine.systemDidSuspend(.screenLocked)
        XCTAssertEqual(machine.state, .pausedByUser)

        // All wake/unlock events arrive -> must remain pausedByUser and NOT restart camera
        let woke = machine.systemDidResume(.systemSleep)
        let screenWoke = machine.systemDidResume(.screenSleep)
        let unlocked = machine.systemDidResume(.screenLocked)

        XCTAssertEqual(woke.state, .pausedByUser)
        XCTAssertNil(woke.cameraToStart)
        XCTAssertEqual(screenWoke.state, .pausedByUser)
        XCTAssertNil(screenWoke.cameraToStart)
        XCTAssertEqual(unlocked.state, .pausedByUser)
        XCTAssertNil(unlocked.cameraToStart)

        // Only explicit user resume restarts the camera
        let resumed = machine.resume()
        XCTAssertEqual(resumed.state, .running(builtIn))
        XCTAssertEqual(resumed.cameraToStart, builtIn)
    }

    func testManualPauseDuringSuspensionPreventsAutoResume() {
        var machine = CaptureLifecycleStateMachine(
            authorizationStatus: .authorized,
            selectedCamera: builtIn
        )
        _ = machine.start()
        _ = machine.systemDidSuspend(.systemSleep)
        _ = machine.pause()

        let woke = machine.systemDidResume(.systemSleep)
        XCTAssertEqual(woke.state, .pausedByUser)
        XCTAssertNil(woke.cameraToStart)
    }

    func testUserResumeWhileStillLockedWaitsUntilUnlock() {
        var machine = CaptureLifecycleStateMachine(
            authorizationStatus: .authorized,
            selectedCamera: builtIn
        )
        _ = machine.start()
        _ = machine.pause()
        _ = machine.systemDidSuspend(.screenLocked)

        let resumedWhileLocked = machine.resume()
        XCTAssertEqual(resumedWhileLocked.state, .suspended([.screenLocked]))
        XCTAssertNil(resumedWhileLocked.cameraToStart)

        let unlocked = machine.systemDidResume(.screenLocked)
        XCTAssertEqual(unlocked.state, .running(builtIn))
        XCTAssertEqual(unlocked.cameraToStart, builtIn)
    }

    func testSystemPowerAndLockObserverTranslatesWorkspaceAndDistributedNotifications() {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [SystemSuspensionReason] = []
            func append(_ reason: SystemSuspensionReason) {
                lock.lock()
                items.append(reason)
                lock.unlock()
            }
            var snapshot: [SystemSuspensionReason] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }

        let workspaceCenter = NotificationCenter()
        let distributedCenter = NotificationCenter()
        let observer = SystemPowerAndLockObserver(
            workspaceCenter: workspaceCenter,
            distributedCenter: distributedCenter
        )

        let suspended = Recorder()
        let resumed = Recorder()

        observer.startObserving(
            onSuspend: { suspended.append($0) },
            onResume: { resumed.append($0) }
        )

        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        distributedCenter.post(name: SystemPowerAndLockObserver.screenLockedNotification, object: nil)

        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        distributedCenter.post(name: SystemPowerAndLockObserver.screenUnlockedNotification, object: nil)

        XCTAssertEqual(suspended.snapshot, [.systemSleep, .screenSleep, .screenLocked])
        XCTAssertEqual(resumed.snapshot, [.systemSleep, .screenSleep, .screenLocked])

        observer.stopObserving()
        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        distributedCenter.post(name: SystemPowerAndLockObserver.screenLockedNotification, object: nil)
        XCTAssertEqual(suspended.snapshot.count, 3)
    }
}
