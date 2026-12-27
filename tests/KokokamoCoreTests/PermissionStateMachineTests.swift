import Foundation
import XCTest
@testable import KokokamoCore

final class PermissionStateMachineTests: XCTestCase {
    func testPermissionStateMachineTransitionsNonePartialAllRevokedAndRecovered() {
        // 1. 未許可（両方未許可）
        var machine = PermissionStateMachine(
            initialSnapshot: PermissionSnapshot(
                camera: .notDetermined,
                isAccessibilityTrusted: false
            )
        )
        XCTAssertEqual(machine.state, .noneGranted(missing: [.camera, .accessibility]))
        XCTAssertFalse(machine.state.isAllGranted)
        XCTAssertEqual(machine.state.missingPermissions, [.camera, .accessibility])

        // 2. 片方許可（カメラのみ許可）
        let tCameraOnly = machine.update(
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: false
            )
        )
        XCTAssertEqual(
            tCameraOnly.state,
            .partiallyGranted(granted: [.camera], missing: [.accessibility])
        )
        XCTAssertFalse(tCameraOnly.didBecomeAllGranted)
        XCTAssertFalse(tCameraOnly.shouldStopActiveFeatures)

        // 3. 片方許可（アクセシビリティのみ許可）
        let tAxOnly = machine.update(
            snapshot: PermissionSnapshot(
                camera: .denied,
                isAccessibilityTrusted: true
            )
        )
        XCTAssertEqual(
            tAxOnly.state,
            .partiallyGranted(granted: [.accessibility], missing: [.camera])
        )
        XCTAssertFalse(tAxOnly.didBecomeAllGranted)
        XCTAssertFalse(tAxOnly.shouldStopActiveFeatures)

        // 4. 両方許可
        let tAllGranted = machine.update(
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: true
            )
        )
        XCTAssertEqual(tAllGranted.state, .allGranted)
        XCTAssertTrue(tAllGranted.didBecomeAllGranted)
        XCTAssertFalse(tAllGranted.didRecoverFromRevocation)
        XCTAssertFalse(tAllGranted.shouldStopActiveFeatures)

        // 5. 実行中取り消し（アクセシビリティ取消）
        let tRevokedAx = machine.update(
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: false
            )
        )
        XCTAssertEqual(
            tRevokedAx.state,
            .revoked(
                revoked: [.accessibility],
                missing: [.accessibility],
                requiresRestartHint: false
            )
        )
        XCTAssertTrue(tRevokedAx.shouldStopActiveFeatures)
        XCTAssertEqual(tRevokedAx.newlyRevokedPermissions, [.accessibility])

        // 6. 取り消し中にカメラも追加で取り消される
        let tRevokedBoth = machine.update(
            snapshot: PermissionSnapshot(
                camera: .denied,
                isAccessibilityTrusted: false
            )
        )
        XCTAssertEqual(
            tRevokedBoth.state,
            .revoked(
                revoked: [.accessibility, .camera],
                missing: [.camera, .accessibility],
                requiresRestartHint: true
            )
        )
        XCTAssertFalse(tRevokedBoth.shouldStopActiveFeatures)
        XCTAssertEqual(tRevokedBoth.newlyRevokedPermissions, [.camera])

        // 7. 片方だけ再付与しても復帰しない
        let tPartialRecovery = machine.update(
            snapshot: PermissionSnapshot(
                camera: .denied,
                isAccessibilityTrusted: true
            )
        )
        XCTAssertEqual(
            tPartialRecovery.state,
            .revoked(
                revoked: [.accessibility, .camera],
                missing: [.camera],
                requiresRestartHint: true
            )
        )
        XCTAssertFalse(tPartialRecovery.didRecoverFromRevocation)
        XCTAssertFalse(tPartialRecovery.didBecomeAllGranted)

        // 8. 両方再付与で自動復帰
        let tRecovered = machine.update(
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: true
            )
        )
        XCTAssertEqual(tRecovered.state, .allGranted)
        XCTAssertTrue(tRecovered.didBecomeAllGranted)
        XCTAssertTrue(tRecovered.didRecoverFromRevocation)
        XCTAssertFalse(tRecovered.shouldStopActiveFeatures)
    }

    func testEventTapRevocationImmediatelyTriggersStopAndRecoversWhenAccessibilityReturns() {
        var machine = PermissionStateMachine(initialSnapshot: .allBaselineGranted)
        XCTAssertEqual(machine.state, .allGranted)

        let revoked = machine.reportEventTapRevoked(
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: false
            )
        )
        XCTAssertTrue(revoked.shouldStopActiveFeatures)
        XCTAssertEqual(
            revoked.state,
            .revoked(
                revoked: [.accessibility],
                missing: [.accessibility],
                requiresRestartHint: false
            )
        )

        let stillRevoked = machine.update(
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: false
            )
        )
        XCTAssertTrue(stillRevoked.state.isRevoked)
        XCTAssertFalse(stillRevoked.shouldAttemptRecovery)
        XCTAssertFalse(stillRevoked.didRecoverFromRevocation)

        let recovered = machine.update(
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: true
            )
        )
        XCTAssertEqual(recovered.state, .allGranted)
        XCTAssertTrue(recovered.didRecoverFromRevocation)
        XCTAssertTrue(recovered.didBecomeAllGranted)
    }

    func testEventTapRevocationWhileAXStillTrueRequestsVerifiedRecoveryAndSupportsRestartHint() {
        var machine = PermissionStateMachine(initialSnapshot: .allBaselineGranted)

        // OS の AXIsProcessTrusted 更新が遅延したケースでも即時停止する
        let revoked = machine.reportEventTapRevoked(
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: true
            )
        )
        XCTAssertTrue(revoked.shouldStopActiveFeatures)
        XCTAssertTrue(revoked.state.isRevoked)

        // 次回チェックで AX が true のままでも、無条件復帰せずタップ再作成による検証を促す
        let poll = machine.update(
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: true
            )
        )
        XCTAssertTrue(poll.state.isRevoked)
        XCTAssertTrue(poll.shouldAttemptRecovery)
        XCTAssertFalse(poll.didRecoverFromRevocation)

        // タップ再作成に失敗した場合は再起動案内フラグを立てる
        let failed = machine.reportRecoveryAttemptFailed(requiresRestart: true)
        XCTAssertTrue(failed.state.isRevoked)
        XCTAssertTrue(failed.state.requiresRestartHint)
        XCTAssertNotNil(failed.state.restartGuidanceMessage)

        // 実際にタップ開始が成功したら復帰完了する
        let started = machine.markEventTapStarted(
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: true
            )
        )
        XCTAssertEqual(started.state, .allGranted)
        XCTAssertTrue(started.didRecoverFromRevocation)
        XCTAssertFalse(started.state.requiresRestartHint)
    }

    func testInputMonitoringIsOptionalByDefaultAndActivatedOnlyWhenEventTapRequiresIt() {
        // 通常環境: カメラ＋アクセシビリティのみで許可完了（入力監視は未許可でも不足扱いしない）
        var machine = PermissionStateMachine(
            initialSnapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: true,
                isInputMonitoringGranted: false
            )
        )
        XCTAssertEqual(machine.state, .allGranted)
        XCTAssertFalse(machine.isInputMonitoringRequired)

        // 環境差・OS 更新により CGEventTap 開始が入力監視不足で失敗した場合のみ不足権限に追加される
        let tapDenied = machine.reportEventTapStartFailed(
            .permissionDenied(
                EventTapPermissionStatus(
                    isAccessibilityTrusted: true,
                    isListenEventAccessGranted: false
                )
            ),
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: true,
                isInputMonitoringGranted: false
            )
        )
        XCTAssertTrue(machine.isInputMonitoringRequired)
        XCTAssertEqual(
            tapDenied.state,
            .partiallyGranted(
                granted: [.camera, .accessibility],
                missing: [.inputMonitoring]
            )
        )
        XCTAssertTrue(tapDenied.shouldStopActiveFeatures)
        XCTAssertTrue(tapDenied.state.requiresRestartHint)

        // 入力監視が付与されると全権限完了へ遷移する
        let granted = machine.update(
            snapshot: PermissionSnapshot(
                camera: .authorized,
                isAccessibilityTrusted: true,
                isInputMonitoringGranted: true
            )
        )
        XCTAssertEqual(granted.state, .allGranted)
        XCTAssertTrue(granted.didBecomeAllGranted)
    }

    func testSystemSettingsURLsAndReasonsMatchRequirements() {
        XCTAssertEqual(
            AppPermissionKind.camera.systemSettingsURLString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
        )
        XCTAssertEqual(
            AppPermissionKind.accessibility.systemSettingsURLString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
        XCTAssertEqual(
            AppPermissionKind.inputMonitoring.systemSettingsURLString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        )

        for kind in AppPermissionKind.allCases {
            XCTAssertFalse(kind.displayName.isEmpty)
            XCTAssertFalse(kind.shortReason.isEmpty)
            XCTAssertFalse(kind.onboardingExplanation.isEmpty)
            XCTAssertEqual(kind.systemSettingsURL.absoluteString, kind.systemSettingsURLString)
        }
        XCTAssertTrue(AppPermissionKind.camera.isBaselineRequired)
        XCTAssertTrue(AppPermissionKind.accessibility.isBaselineRequired)
        XCTAssertFalse(AppPermissionKind.inputMonitoring.isBaselineRequired)
    }
}
