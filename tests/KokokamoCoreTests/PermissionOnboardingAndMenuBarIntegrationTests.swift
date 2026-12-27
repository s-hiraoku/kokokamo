import Foundation
import XCTest
@testable import KokokamoCore

@MainActor
final class PermissionOnboardingAndMenuBarIntegrationTests: XCTestCase {
    // MARK: - Test Doubles

    private final class MockPermissionProvider: PermissionProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var _camera: CameraAuthorizationStatus
        private var _isAccessibilityTrusted: Bool
        private var _isInputMonitoringGranted: Bool

        var cameraStatusOnRequest: CameraAuthorizationStatus?
        var accessibilityTrustedOnPrompt: Bool?
        private(set) var cameraRequestCount = 0
        private(set) var accessibilityPromptCount = 0
        private(set) var inputMonitoringPromptCount = 0

        var camera: CameraAuthorizationStatus {
            get { lock.withLock { _camera } }
            set { lock.withLock { _camera = newValue } }
        }

        var isAccessibilityTrusted: Bool {
            get { lock.withLock { _isAccessibilityTrusted } }
            set { lock.withLock { _isAccessibilityTrusted = newValue } }
        }

        var isInputMonitoringGranted: Bool {
            get { lock.withLock { _isInputMonitoringGranted } }
            set { lock.withLock { _isInputMonitoringGranted = newValue } }
        }

        init(
            camera: CameraAuthorizationStatus,
            isAccessibilityTrusted: Bool,
            isInputMonitoringGranted: Bool = true
        ) {
            self._camera = camera
            self._isAccessibilityTrusted = isAccessibilityTrusted
            self._isInputMonitoringGranted = isInputMonitoringGranted
        }

        func currentSnapshot(isInputMonitoringRequired: Bool) -> PermissionSnapshot {
            lock.withLock {
                PermissionSnapshot(
                    camera: _camera,
                    isAccessibilityTrusted: _isAccessibilityTrusted,
                    isInputMonitoringGranted: _isInputMonitoringGranted,
                    isInputMonitoringRequired: isInputMonitoringRequired
                )
            }
        }

        func requestCameraAccess() async -> Bool {
            lock.withLock {
                cameraRequestCount += 1
                if let next = cameraStatusOnRequest {
                    _camera = next
                }
                return _camera == .authorized
            }
        }

        @discardableResult
        func requestAccessibilityPrompt() -> Bool {
            lock.withLock {
                accessibilityPromptCount += 1
                if let next = accessibilityTrustedOnPrompt {
                    _isAccessibilityTrusted = next
                }
                return _isAccessibilityTrusted
            }
        }

        @discardableResult
        func requestInputMonitoringPrompt() -> Bool {
            lock.withLock {
                inputMonitoringPromptCount += 1
                return _isInputMonitoringGranted
            }
        }
    }

    private final class MockCameraAuthorizationFromProvider: CameraAuthorizationChecking, @unchecked Sendable {
        let provider: MockPermissionProvider

        init(provider: MockPermissionProvider) {
            self.provider = provider
        }

        func currentStatus() -> CameraAuthorizationStatus {
            provider.camera
        }

        func requestAccess() async -> Bool {
            await provider.requestCameraAccess()
        }
    }

    private final class RecordingSettingsOpener: SystemSettingsOpening {
        private(set) var openedPermissions: [AppPermissionKind] = []

        @discardableResult
        func openSystemSettings(for permission: AppPermissionKind) -> Bool {
            openedPermissions.append(permission)
            return true
        }
    }

    @MainActor
    private final class ManualPollDriver {
        private var pendingAction: (@MainActor () -> Void)?
        private(set) var scheduledIntervals: [TimeInterval] = []

        func schedule(
            interval: TimeInterval,
            action: @escaping @MainActor () -> Void
        ) -> Task<Void, Never>? {
            scheduledIntervals.append(interval)
            pendingAction = action
            return nil
        }

        func firePoll() {
            let action = pendingAction
            pendingAction = nil
            action?()
        }
    }

    private final class InMemoryOnboardingPreferences: OnboardingPreferencesStoring {
        var hasCompletedInitialOnboarding: Bool

        init(hasCompletedInitialOnboarding: Bool = false) {
            self.hasCompletedInitialOnboarding = hasCompletedInitialOnboarding
        }
    }

    private final class MockOnboardingPresenter: PermissionOnboardingPresenting {
        private(set) var isPresented = false
        private(set) var presentCount = 0
        private(set) var dismissCount = 0
        private(set) var latestFlow: PermissionOnboardingFlow?

        func present(flow: PermissionOnboardingFlow) {
            isPresented = true
            presentCount += 1
            latestFlow = flow
        }

        func update(flow: PermissionOnboardingFlow) {
            latestFlow = flow
        }

        func dismiss() {
            isPresented = false
            dismissCount += 1
        }
    }

    private final class MockSettingsPresenter: SettingsWindowPresenting {
        private(set) var isPresented = false
        private(set) var presentCount = 0
        private(set) var latestSnapshot: PrototypeStatusSnapshot?

        func present(snapshot: PrototypeStatusSnapshot) {
            isPresented = true
            presentCount += 1
            latestSnapshot = snapshot
        }

        func update(snapshot: PrototypeStatusSnapshot) {
            latestSnapshot = snapshot
        }

        func dismiss() {
            isPresented = false
        }
    }

    private final class MockEventTapManager: EventTapManaging {
        private(set) var isRunning = false
        private(set) var startAttempts = 0
        private(set) var stopCount = 0
        var startError: EventTapStartError?
        private var handler: (@Sendable (InputEvent) -> EventDisposition)?

        func start(handler: @escaping @Sendable (InputEvent) -> EventDisposition) throws {
            startAttempts += 1
            if let startError {
                throw startError
            }
            self.handler = handler
            self.isRunning = true
        }

        func stop() {
            stopCount += 1
            isRunning = false
            handler = nil
        }

        @discardableResult
        func emit(_ event: InputEvent) -> EventDisposition {
            handler?(event) ?? .passThrough
        }

        func emitRightOptionTap(at startTime: TimeInterval) {
            _ = emit(.flagsChanged(
                keyCode: .rightOption,
                modifiers: [.option],
                deviceFlags: ModifierKey.rightOption.deviceFlagMask,
                timestamp: startTime
            ))
            _ = emit(.flagsChanged(
                keyCode: .rightOption,
                modifiers: [],
                deviceFlags: 0,
                timestamp: startTime + 0.1
            ))
        }
    }

    private final class MockFrontmostAppObserver: FrontmostApplicationObserving {
        private var callback: (@Sendable () -> Void)?
        func startObserving(onFrontmostApplicationChange: @escaping @Sendable () -> Void) {
            callback = onFrontmostApplicationChange
        }
        func stopObserving() {
            callback = nil
        }
    }

    private final class MockDisplayProvider: DisplayProviding {
        var displays: [DisplayInfo]
        init(displays: [DisplayInfo]) { self.displays = displays }
        func currentDisplays() throws -> [DisplayInfo] { displays }
    }

    private final class MockCameraDiscovery: CameraDiscovering, @unchecked Sendable {
        var cameras: [CameraDeviceInfo]
        init(cameras: [CameraDeviceInfo]) { self.cameras = cameras }
        func availableCameras() -> [CameraDeviceInfo] { cameras }
        func startObservingChanges(_ onChange: @escaping @Sendable ([CameraDeviceInfo]) -> Void) {}
        func stopObservingChanges() {}
    }

    private final class MockCameraSession: CameraSessionControlling, @unchecked Sendable {
        private(set) var isCapturing = false
        private(set) var stopCount = 0
        private var onFrame: (@Sendable ([FaceFeatureSample], TimeInterval) -> Void)?

        func startCapture(
            deviceID: CameraIdentifier,
            configuration: CaptureConfiguration,
            onFrame: @escaping @Sendable ([FaceFeatureSample], TimeInterval) -> Void,
            onError: @escaping @Sendable (String) -> Void
        ) {
            isCapturing = true
            self.onFrame = onFrame
        }

        func stopCapture() {
            isCapturing = false
            stopCount += 1
            onFrame = nil
        }

        func emit(samples: [FaceFeatureSample], at timestamp: TimeInterval) {
            onFrame?(samples, timestamp)
        }
    }

    private final class MockPowerObserver: SystemPowerAndLockObserving, @unchecked Sendable {
        func startObserving(
            onSuspend: @escaping @Sendable (SystemSuspensionReason) -> Void,
            onResume: @escaping @Sendable (SystemSuspensionReason) -> Void
        ) {}
        func stopObserving() {}
    }

    private final class MockCalibrationOverlay: CalibrationOverlayPresenting {
        var onManualConfirm: (() -> Void)?
        var onCancel: (() -> Void)?
        func present(displays: [DisplayInfo]) {}
        func render(state: CalibrationSessionState) {}
        func dismiss() {}
    }

    private final class MockGazeOverlay: GazeOverlayPresenting {
        private(set) var isPresented = false
        var windowIDs: Set<UInt32> = [8888]
        private(set) var dismissCount = 0
        func present(displays: [DisplayInfo]) { isPresented = true }
        func render(state: GazeOverlayState) {}
        func dismiss() {
            isPresented = false
            dismissCount += 1
        }
    }

    private final class MockCandidateOverlay: CandidateOverlayPresenting {
        private(set) var isPresented = false
        var activeDisplayUUIDs: Set<String> = []
        var windowIDs: Set<UInt32> = [9999]
        private(set) var renderedStates: [CandidateOverlayState] = []

        func present(displays: [DisplayInfo]) {
            isPresented = true
            activeDisplayUUIDs = Set(displays.map(\.uuid))
        }

        func render(state: CandidateOverlayState) {
            renderedStates.append(state)
        }

        func dismiss() {
            isPresented = false
            activeDisplayUUIDs = []
        }
    }

    private struct StaticWindowListProvider: WindowListProviding {
        let windows: [WindowInfo]
        func visibleWindows() -> [WindowInfo] { windows }
    }

    private final class StaticAXNode: AccessibilityNode, @unchecked Sendable {
        let snapshot: AccessibilityNodeSnapshot
        let actions: Set<String>
        let childNodes: [StaticAXNode]

        init(
            role: String,
            title: String? = nil,
            frame: QuartzRect? = nil,
            actions: Set<String> = ["AXPress"],
            children: [StaticAXNode] = []
        ) {
            self.snapshot = AccessibilityNodeSnapshot(role: role, title: title, frame: frame)
            self.actions = actions
            self.childNodes = children
        }

        func readAttributes() -> AccessibilityNodeSnapshot { snapshot }
        func readActions() -> Set<String> { actions }
        func children() -> [any AccessibilityNode] { childNodes }
    }

    private final class StaticAccessibilityProvider: AccessibilityTreeProviding, @unchecked Sendable {
        let rootsByWindowID: [UInt32: [any AccessibilityNode]]
        init(rootsByWindowID: [UInt32: [any AccessibilityNode]]) {
            self.rootsByWindowID = rootsByWindowID
        }

        func rootNodesByWindowID(
            ownerPID: Int32,
            targetWindows: [WindowInfo],
            ownerWindows: [WindowInfo],
            searchBounds: QuartzRect,
            shouldStop: () -> Bool
        ) -> [UInt32: [any AccessibilityNode]] {
            var result: [UInt32: [any AccessibilityNode]] = [:]
            for window in targetWindows {
                if let roots = rootsByWindowID[window.windowID] {
                    result[window.windowID] = roots
                }
            }
            return result
        }
    }

    private final class NoOpClickExecutor: MouseClickExecuting, @unchecked Sendable {
        func execute(_ request: ClickExecutionRequest) throws {}
    }

    // MARK: - Fixtures

    private let mainDisplay = DisplayInfo(
        uuid: "11111111-AAAA-BBBB-CCCC-000000000001",
        frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
        backingScaleFactor: 2,
        isMain: true
    )

    private let camera = CameraDeviceInfo(
        id: CameraIdentifier(uniqueID: "built-in-cam"),
        localizedName: "FaceTime HD カメラ",
        isBuiltIn: true
    )

    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kokokamo-perm-integration-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory, FileManager.default.fileExists(atPath: temporaryDirectory.path) {
            try FileManager.default.removeItem(at: temporaryDirectory)
        }
    }

    private struct TestHarness {
        let provider: MockPermissionProvider
        let settingsOpener: RecordingSettingsOpener
        let pollDriver: ManualPollDriver
        let monitor: PermissionMonitor
        let session: MockCameraSession
        let pipeline: FaceCapturePipeline
        let tapManager: MockEventTapManager
        let gazeOverlay: MockGazeOverlay
        let candidateOverlay: MockCandidateOverlay
        let candidateCoordinator: CandidateSelectionCoordinator
        let controller: GazePrototypeController
        let onboardingPreferences: InMemoryOnboardingPreferences
        let onboardingPresenter: MockOnboardingPresenter
        let settingsPresenter: MockSettingsPresenter
        let shellCoordinator: AppPermissionShellCoordinator
    }

    private func syntheticFaceSample(for point: QuartzPoint, timestamp: TimeInterval) -> FaceFeatureSample {
        let nx = (point.x - 720.0) / 720.0
        let ny = (point.y - 450.0) / 450.0
        let eye = EyeFeature(
            pupilRelativePosition: NormalizedPoint(x: 0.5 + 0.08 * nx, y: 0.5 - 0.08 * ny),
            aspectRatio: 0.30
        )
        return FaceFeatureSample(
            timestamp: timestamp,
            confidence: 0.99,
            headPose: HeadPose(yaw: 0.30 * nx, pitch: -0.22 * ny, roll: 0),
            boundingBox: NormalizedRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4),
            leftEye: eye,
            rightEye: eye,
            quality: FaceFeatureQuality(
                leftEyeAspectRatio: 0.30,
                rightEyeAspectRatio: 0.30,
                averageEyeAspectRatio: 0.30,
                hasLeftPupil: true,
                hasRightPupil: true,
                isLikelyBlinking: false,
                hasCompleteHeadPose: true
            )
        )
    }

    private func makeHarness(
        cameraAuth: CameraAuthorizationStatus,
        isAccessibilityTrusted: Bool,
        isInputMonitoringGranted: Bool = true,
        calibrated: Bool = false,
        hasCompletedOnboarding: Bool = false
    ) throws -> TestHarness {
        let store = JSONCalibrationStore(directoryURL: temporaryDirectory)
        if calibrated {
            let targets = CalibrationPointGenerator.generate(for: [mainDisplay])
            let samples = targets.map { target in
                GazeCalibrationSample(
                    sample: syntheticFaceSample(for: target.point, timestamp: 0),
                    target: target.point
                )
            }
            let headOnly = try GazeEstimationModel.train(
                samples: samples,
                configuration: GazeModelConfiguration(mode: .headOnly)
            )
            let headAndPupil = try GazeEstimationModel.train(
                samples: samples,
                configuration: GazeModelConfiguration(mode: .headAndPupil)
            )
            let record = CalibrationRecord(
                key: CalibrationKey(cameraID: camera.id, displays: [mainDisplay]),
                model: headAndPupil,
                headOnlyModel: headOnly,
                calibrationPointCount: samples.count
            )
            try store.save(record)
        }

        let provider = MockPermissionProvider(
            camera: cameraAuth,
            isAccessibilityTrusted: isAccessibilityTrusted,
            isInputMonitoringGranted: isInputMonitoringGranted
        )
        let settingsOpener = RecordingSettingsOpener()
        let pollDriver = ManualPollDriver()
        let monitor = PermissionMonitor(
            provider: provider,
            settingsOpener: settingsOpener,
            activePollInterval: 2.0,
            missingPollInterval: 1.0,
            scheduler: { interval, action in
                pollDriver.schedule(interval: interval, action: action)
            }
        )

        let session = MockCameraSession()
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: MockCameraDiscovery(cameras: [camera]),
            authorizationChecker: MockCameraAuthorizationFromProvider(provider: provider),
            sessionController: session,
            powerAndLockObserver: MockPowerObserver()
        )
        let displayProvider = MockDisplayProvider(displays: [mainDisplay])
        let gazeOverlay = MockGazeOverlay()
        let controller = GazePrototypeController(
            pipeline: pipeline,
            displayProvider: displayProvider,
            store: store,
            calibrationCoordinator: CalibrationSessionCoordinator(
                displayProvider: displayProvider,
                store: store,
                overlayPresenter: MockCalibrationOverlay(),
                tickInterval: 0,
                clock: { 0 }
            ),
            validationCoordinator: ValidationSessionCoordinator(
                displayProvider: displayProvider,
                store: store,
                overlayPresenter: MockCalibrationOverlay(),
                tickInterval: 0,
                clock: { 0 }
            ),
            gazeOverlay: gazeOverlay,
            autoValidateAfterCalibration: false,
            permissionMonitor: monitor
        )

        let tapManager = MockEventTapManager()
        let inputEngine = InputControlEngine(
            eventTap: tapManager,
            frontmostAppObserver: MockFrontmostAppObserver()
        )
        let candidateOverlay = MockCandidateOverlay()
        let window = WindowInfo(windowID: 1, ownerPID: 50, bounds: mainDisplay.frame)
        let searchEngine = UIElementSearchEngine(
            windowListProvider: StaticWindowListProvider(windows: [window]),
            accessibilityProvider: StaticAccessibilityProvider(rootsByWindowID: [
                1: [
                    StaticAXNode(
                        role: "AXWindow",
                        frame: window.bounds,
                        children: [
                            StaticAXNode(
                                role: "AXButton",
                                title: "Submit",
                                frame: QuartzRect(x: 690, y: 435, width: 60, height: 30)
                            ),
                        ]
                    ),
                ],
            ])
        )
        let candidateCoordinator = CandidateSelectionCoordinator(
            inputEngine: inputEngine,
            searchEngine: searchEngine,
            displayProvider: displayProvider,
            overlayPresenter: candidateOverlay,
            clickExecutor: NoOpClickExecutor(),
            gazeSnapshotProvider: { [weak controller] in
                controller?.currentGazeSnapshotAvailability ?? .cameraUnavailable
            },
            excludedWindowIDsProvider: { [weak controller] in
                controller?.gazeOverlayWindowIDs ?? []
            }
        )
        controller.attachCandidateSelectionCoordinator(candidateCoordinator)

        let onboardingPreferences = InMemoryOnboardingPreferences(
            hasCompletedInitialOnboarding: hasCompletedOnboarding
        )
        let onboardingPresenter = MockOnboardingPresenter()
        let settingsPresenter = MockSettingsPresenter()
        let shellCoordinator = AppPermissionShellCoordinator(
            controller: controller,
            onboardingPreferences: onboardingPreferences,
            onboardingPresenter: onboardingPresenter,
            settingsPresenter: settingsPresenter
        )

        controller.onSnapshotChange = { [weak shellCoordinator] snapshot in
            shellCoordinator?.handleSnapshotUpdate(snapshot)
        }

        return TestHarness(
            provider: provider,
            settingsOpener: settingsOpener,
            pollDriver: pollDriver,
            monitor: monitor,
            session: session,
            pipeline: pipeline,
            tapManager: tapManager,
            gazeOverlay: gazeOverlay,
            candidateOverlay: candidateOverlay,
            candidateCoordinator: candidateCoordinator,
            controller: controller,
            onboardingPreferences: onboardingPreferences,
            onboardingPresenter: onboardingPresenter,
            settingsPresenter: settingsPresenter,
            shellCoordinator: shellCoordinator
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 1.0,
        condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - Criterion 2: Launch without permissions -> onboarding, menu bar guidance, settings open

    func testLaunchWithoutPermissionsDoesNotCrashShowsOnboardingMenuBarGuidanceAndOpensSettings() async throws {
        let harness = try makeHarness(
            cameraAuth: .notDetermined,
            isAccessibilityTrusted: false,
            calibrated: false,
            hasCompletedOnboarding: false
        )

        // 権限なしで起動してもクラッシュせず常駐し、カメラ・イベント監視は動かない
        harness.shellCoordinator.handleApplicationDidFinishLaunching()

        XCTAssertFalse(harness.pipeline.pipelineState.isRunning)
        XCTAssertFalse(harness.session.isCapturing)
        XCTAssertFalse(harness.tapManager.isRunning)
        XCTAssertFalse(harness.gazeOverlay.isPresented)

        // 初回起動のためオンボーディングがカメラ権限ステップ（1/2）で自動表示される
        XCTAssertTrue(harness.onboardingPresenter.isPresented)
        XCTAssertEqual(harness.onboardingPresenter.presentCount, 1)
        let step1 = try XCTUnwrap(harness.onboardingPresenter.latestFlow?.presentation)
        XCTAssertEqual(step1.step, .permission(.camera))
        XCTAssertEqual(step1.stepNumber, 1)
        XCTAssertEqual(step1.totalSteps, 2)
        XCTAssertEqual(step1.primaryAction, .requestPermission(.camera))
        XCTAssertEqual(step1.systemSettingsPermission, .camera)

        // メニューバーに権限不足インジケータと不足2権限の許可先ショートカットが表示され、設定は常に開ける
        let menu1 = harness.controller.snapshot.menuBarPresentation
        XCTAssertEqual(
            menu1.indicator,
            .permissionMissing(
                missing: [.camera, .accessibility],
                isRevoked: false,
                requiresRestartHint: false
            )
        )
        XCTAssertEqual(menu1.statusBarTitle, "⚠ ここかも")
        XCTAssertTrue(menu1.showsPermissionSection)
        XCTAssertEqual(menu1.missingPermissionShortcuts, [.camera, .accessibility])
        XCTAssertFalse(menu1.isPauseResumeEnabled)
        XCTAssertFalse(menu1.isCalibrateEnabled)
        XCTAssertFalse(menu1.isResetOnlineCalibrationEnabled)
        XCTAssertTrue(menu1.isOpenSettingsEnabled)

        // 権限不足のまま設定画面を開ける
        harness.shellCoordinator.openSettings()
        XCTAssertTrue(harness.settingsPresenter.isPresented)
        XCTAssertEqual(harness.settingsPresenter.presentCount, 1)

        // メニューバーからシステム設定の該当ペインショートカットを開ける
        XCTAssertTrue(harness.shellCoordinator.openSystemSettings(for: .camera))
        XCTAssertTrue(harness.shellCoordinator.openSystemSettings(for: .accessibility))
        XCTAssertEqual(harness.settingsOpener.openedPermissions, [.camera, .accessibility])

        // ステップ1: カメラ権限をリクエストして許可 → ステップ2（アクセシビリティ）へ自動進行
        harness.provider.cameraStatusOnRequest = .authorized
        await harness.shellCoordinator.performOnboardingPrimaryAction()

        let step2 = try XCTUnwrap(harness.onboardingPresenter.latestFlow?.presentation)
        XCTAssertEqual(step2.step, .permission(.accessibility))
        XCTAssertEqual(step2.stepNumber, 2)
        XCTAssertEqual(step2.totalSteps, 2)
        XCTAssertEqual(step2.primaryAction, .requestPermission(.accessibility))
        XCTAssertEqual(
            harness.controller.snapshot.menuBarPresentation.missingPermissionShortcuts,
            [.accessibility]
        )

        // ステップ2: システム設定でアクセシビリティを許可 → 定期監視チェックで自動完了＆稼働開始
        harness.provider.isAccessibilityTrusted = true
        harness.pollDriver.firePoll()

        let completedStep = try XCTUnwrap(harness.onboardingPresenter.latestFlow?.presentation)
        XCTAssertEqual(completedStep.step, .completed)
        XCTAssertTrue(harness.onboardingPreferences.hasCompletedInitialOnboarding)
        XCTAssertTrue(harness.pipeline.pipelineState.isRunning)
        XCTAssertTrue(harness.tapManager.isRunning)

        let menuReady = harness.controller.snapshot.menuBarPresentation
        XCTAssertFalse(menuReady.showsPermissionSection)
        XCTAssertEqual(menuReady.indicator, .uncalibrated(cameraName: camera.localizedName))
        XCTAssertEqual(menuReady.statusBarTitle, "○ ここかも")
        XCTAssertTrue(menuReady.isPauseResumeEnabled)
        XCTAssertTrue(menuReady.isCalibrateEnabled)

        // 完了ボタンでオンボーディングを閉じる
        await harness.shellCoordinator.performOnboardingPrimaryAction()
        XCTAssertFalse(harness.onboardingPresenter.isPresented)

        harness.controller.stop()
    }

    func testDismissedOnboardingDoesNotAutoPopNextLaunchButCanBeReopenedFromMenuBar() throws {
        let harness = try makeHarness(
            cameraAuth: .denied,
            isAccessibilityTrusted: false,
            hasCompletedOnboarding: true
        )

        harness.shellCoordinator.handleApplicationDidFinishLaunching()

        // 2回目以降は自動ポップせずメニューバー常駐のみ
        XCTAssertFalse(harness.onboardingPresenter.isPresented)
        XCTAssertTrue(harness.controller.snapshot.menuBarPresentation.showsPermissionSection)

        // メニューバーからいつでもオンボーディングを再表示できる
        harness.shellCoordinator.openOnboarding()
        XCTAssertTrue(harness.onboardingPresenter.isPresented)
        XCTAssertEqual(
            harness.onboardingPresenter.latestFlow?.presentation.primaryAction,
            .openSystemSettings(.camera)
        )

        harness.controller.stop()
    }

    // MARK: - Criterion 1 & 3: Runtime permission revocation stops all features & auto-recovers

    func testRuntimeAccessibilityRevocationStopsCameraEventTapAndCandidateOverlayAndAutoRecovers() async throws {
        let harness = try makeHarness(
            cameraAuth: .authorized,
            isAccessibilityTrusted: true,
            calibrated: true,
            hasCompletedOnboarding: true
        )
        harness.shellCoordinator.handleApplicationDidFinishLaunching()

        XCTAssertTrue(harness.pipeline.pipelineState.isRunning)
        XCTAssertTrue(harness.tapManager.isRunning)
        XCTAssertEqual(
            harness.controller.snapshot.menuBarPresentation.indicator,
            .running(cameraName: camera.localizedName)
        )

        // 視線フレームを流してホットキー押下 → 候補オーバーレイ表示中にする
        let sample = syntheticFaceSample(for: QuartzPoint(x: 720, y: 450), timestamp: 1.0)
        harness.session.emit(samples: [sample], at: 1.0)
        await waitUntil {
            if case .available = harness.controller.currentGazeSnapshotAvailability { return true }
            return false
        }
        harness.tapManager.emitRightOptionTap(at: 2.0)
        await waitUntil { harness.candidateCoordinator.isPresentingCandidates }
        XCTAssertTrue(harness.candidateCoordinator.isPresentingCandidates)
        XCTAssertTrue(harness.candidateOverlay.isPresented)

        // ケース A: 実行中にアクセシビリティ権限が取り消されイベントタップが無効化される
        harness.provider.isAccessibilityTrusted = false
        _ = harness.tapManager.emit(.tapDisabledByUserInput)

        // カメラ推定・イベント監視・候補表示・視線オーバーレイがすべて即座に停止する
        XCTAssertFalse(harness.pipeline.pipelineState.isRunning)
        XCTAssertFalse(harness.session.isCapturing)
        XCTAssertFalse(harness.tapManager.isRunning)
        XCTAssertFalse(harness.candidateCoordinator.isPresentingCandidates)
        XCTAssertFalse(harness.candidateOverlay.isPresented)
        XCTAssertFalse(harness.gazeOverlay.isPresented)
        XCTAssertNil(harness.controller.latestGazeSnapshot)

        // メニューバーに権限不足（取消）状態と理由が表示される
        let revokedMenu = harness.controller.snapshot.menuBarPresentation
        XCTAssertEqual(
            revokedMenu.indicator,
            .permissionMissing(
                missing: [.accessibility],
                isRevoked: true,
                requiresRestartHint: false
            )
        )
        XCTAssertTrue(revokedMenu.showsPermissionSection)
        XCTAssertEqual(revokedMenu.missingPermissionShortcuts, [.accessibility])
        XCTAssertTrue(revokedMenu.permissionGuidanceTitle?.contains("アクセシビリティ") == true)
        XCTAssertTrue(revokedMenu.isOpenSettingsEnabled)

        // 権限が再付与されると定期チェックで自動復帰する
        harness.provider.isAccessibilityTrusted = true
        harness.pollDriver.firePoll()

        XCTAssertEqual(harness.controller.snapshot.permissionState, .allGranted)
        XCTAssertTrue(harness.pipeline.pipelineState.isRunning)
        XCTAssertTrue(harness.tapManager.isRunning)
        XCTAssertFalse(harness.controller.snapshot.menuBarPresentation.showsPermissionSection)

        // ケース B: イベントタップ通知が来ていなくても定期チェックの権限変化で全停止する
        let sample2 = syntheticFaceSample(for: QuartzPoint(x: 720, y: 450), timestamp: 4.0)
        harness.session.emit(samples: [sample2], at: 4.0)
        await waitUntil {
            if case .available = harness.controller.currentGazeSnapshotAvailability { return true }
            return false
        }
        harness.tapManager.emitRightOptionTap(at: 5.0)
        await waitUntil { harness.candidateCoordinator.isPresentingCandidates }
        XCTAssertTrue(harness.candidateOverlay.isPresented)

        harness.provider.isAccessibilityTrusted = false
        harness.pollDriver.firePoll()

        XCTAssertFalse(harness.pipeline.pipelineState.isRunning)
        XCTAssertFalse(harness.tapManager.isRunning)
        XCTAssertFalse(harness.candidateCoordinator.isPresentingCandidates)
        XCTAssertFalse(harness.candidateOverlay.isPresented)
        XCTAssertFalse(harness.gazeOverlay.isPresented)
        XCTAssertTrue(harness.controller.snapshot.permissionState.isRevoked)

        harness.controller.stop()
    }

    func testRuntimeCameraRevocationStopsAllFeaturesAndShowsRestartHintIfTapRecoveryFails() async throws {
        let harness = try makeHarness(
            cameraAuth: .authorized,
            isAccessibilityTrusted: true,
            calibrated: true,
            hasCompletedOnboarding: true
        )
        harness.shellCoordinator.handleApplicationDidFinishLaunching()

        let sample = syntheticFaceSample(for: QuartzPoint(x: 720, y: 450), timestamp: 1.0)
        harness.session.emit(samples: [sample], at: 1.0)
        await waitUntil {
            if case .available = harness.controller.currentGazeSnapshotAvailability { return true }
            return false
        }
        harness.tapManager.emitRightOptionTap(at: 2.0)
        await waitUntil { harness.candidateCoordinator.isPresentingCandidates }
        XCTAssertTrue(harness.candidateOverlay.isPresented)

        // 実行中にカメラ権限が取り消される → カメラ推定・イベント監視・候補表示すべて停止
        harness.provider.camera = .denied
        harness.pollDriver.firePoll()

        XCTAssertFalse(harness.pipeline.pipelineState.isRunning)
        XCTAssertFalse(harness.session.isCapturing)
        XCTAssertFalse(harness.tapManager.isRunning)
        XCTAssertFalse(harness.candidateOverlay.isPresented)
        XCTAssertFalse(harness.gazeOverlay.isPresented)

        let revokedMenu = harness.controller.snapshot.menuBarPresentation
        XCTAssertEqual(
            revokedMenu.indicator,
            .permissionMissing(
                missing: [.camera],
                isRevoked: true,
                requiresRestartHint: true
            )
        )
        XCTAssertTrue(revokedMenu.permissionGuidanceTitle?.contains("カメラ") == true)
        XCTAssertNotNil(revokedMenu.permissionRestartHint)

        // 再付与されたが OS 要件でタップ再作成が失敗する場合は再起動案内を維持し安全停止のまま保つ
        harness.provider.camera = .authorized
        harness.tapManager.startError = .failedToCreateTap
        harness.pollDriver.firePoll()

        XCTAssertFalse(harness.pipeline.pipelineState.isRunning)
        XCTAssertFalse(harness.tapManager.isRunning)
        XCTAssertTrue(harness.controller.snapshot.permissionState.isRevoked)
        XCTAssertNotNil(harness.controller.snapshot.menuBarPresentation.permissionRestartHint)

        // 復帰失敗中に開いた案内は、完了ステップでも再起動案内を維持する
        harness.shellCoordinator.openOnboarding()
        let failedRecovery = try XCTUnwrap(harness.onboardingPresenter.latestFlow?.presentation)
        XCTAssertEqual(failedRecovery.step, .completed)
        XCTAssertNotNil(failedRecovery.restartHint)
        XCTAssertNotEqual(failedRecovery.title, "権限の準備が完了しました")

        // 再起動不要または再試行可能になったら復帰する
        harness.tapManager.startError = nil
        harness.pollDriver.firePoll()

        XCTAssertEqual(harness.controller.snapshot.permissionState, .allGranted)
        XCTAssertTrue(harness.pipeline.pipelineState.isRunning)
        XCTAssertTrue(harness.tapManager.isRunning)

        harness.controller.stop()
    }

    func testResumeForCalibrationClearsUserPauseBeforePermissionRecovery() throws {
        try assertResumeClearsUserPause { $0.startCalibration() }
    }

    func testResumeForValidationClearsUserPauseBeforePermissionRecovery() throws {
        try assertResumeClearsUserPause { $0.startValidation() }
    }

    private func assertResumeClearsUserPause(
        resumingWith action: (GazePrototypeController) -> Void
    ) throws {
        let harness = try makeHarness(
            cameraAuth: .authorized,
            isAccessibilityTrusted: true,
            calibrated: true,
            hasCompletedOnboarding: true
        )
        harness.shellCoordinator.handleApplicationDidFinishLaunching()

        harness.controller.togglePause()
        XCTAssertEqual(harness.pipeline.pipelineState, .pausedByUser)

        // キャリブレーション／検証の開始で撮影が再開する
        action(harness.controller)
        XCTAssertTrue(harness.pipeline.pipelineState.isRunning)

        harness.provider.isAccessibilityTrusted = false
        harness.pollDriver.firePoll()
        XCTAssertFalse(harness.pipeline.pipelineState.isRunning)

        // 取消直前は稼働中だったので、権限復帰後はカメラも再開する
        harness.provider.isAccessibilityTrusted = true
        harness.pollDriver.firePoll()
        XCTAssertTrue(harness.pipeline.pipelineState.isRunning)

        harness.controller.stop()
    }

    func testUserPauseIsPreservedAcrossPermissionRevocationAndRecovery() throws {
        let harness = try makeHarness(
            cameraAuth: .authorized,
            isAccessibilityTrusted: true,
            calibrated: true,
            hasCompletedOnboarding: true
        )
        harness.shellCoordinator.handleApplicationDidFinishLaunching()

        // ユーザーが手動一時停止する
        harness.controller.togglePause()
        XCTAssertEqual(harness.pipeline.pipelineState, .pausedByUser)

        // 権限取消 → イベント監視停止
        harness.provider.isAccessibilityTrusted = false
        harness.pollDriver.firePoll()
        XCTAssertFalse(harness.tapManager.isRunning)

        // 権限復帰 → イベント監視は再開するが、ユーザーの一時停止は勝手に解除しない
        harness.provider.isAccessibilityTrusted = true
        harness.pollDriver.firePoll()
        XCTAssertTrue(harness.tapManager.isRunning)
        XCTAssertEqual(harness.pipeline.pipelineState, .pausedByUser)

        harness.controller.stop()
    }

    func testInputMonitoringFallbackIsSurfacedInMenuBarAndOnboardingWhenTapRequiresIt() throws {
        let harness = try makeHarness(
            cameraAuth: .authorized,
            isAccessibilityTrusted: true,
            isInputMonitoringGranted: false,
            calibrated: true,
            hasCompletedOnboarding: false
        )
        harness.tapManager.startError = .permissionDenied(
            EventTapPermissionStatus(
                isAccessibilityTrusted: true,
                isListenEventAccessGranted: false
            )
        )

        harness.shellCoordinator.handleApplicationDidFinishLaunching()

        // 入力監視が必要と検知され、カメラも安全停止して不足権限として案内される
        XCTAssertFalse(harness.pipeline.pipelineState.isRunning)
        XCTAssertFalse(harness.tapManager.isRunning)
        XCTAssertTrue(harness.onboardingPresenter.isPresented)
        let onboarding = try XCTUnwrap(harness.onboardingPresenter.latestFlow?.presentation)
        XCTAssertEqual(onboarding.step, .permission(.inputMonitoring))
        XCTAssertEqual(onboarding.stepNumber, 3)
        XCTAssertEqual(onboarding.totalSteps, 3)
        XCTAssertNotNil(onboarding.restartHint)

        let menu = harness.controller.snapshot.menuBarPresentation
        XCTAssertEqual(menu.missingPermissionShortcuts, [.inputMonitoring])
        XCTAssertNotNil(menu.permissionRestartHint)

        // 入力監視を付与して再チェックすると自動復帰する
        harness.provider.isInputMonitoringGranted = true
        harness.tapManager.startError = nil
        harness.pollDriver.firePoll()

        XCTAssertEqual(harness.controller.snapshot.permissionState, .allGranted)
        XCTAssertTrue(harness.pipeline.pipelineState.isRunning)
        XCTAssertTrue(harness.tapManager.isRunning)

        harness.controller.stop()
    }

    // MARK: - Requirement 4: All 5 Menu Bar Indicator States & Online Calibration Reset

    func testMenuBarPresentationCoversAllFiveIndicatorStatesAndOnlineCalibrationReset() throws {
        // 1. 稼働中
        let running = PrototypeStatusSnapshot(
            pipelineState: .running(camera),
            activity: .idle,
            isCalibrated: true,
            isOverlayEnabled: true,
            selectedModelMode: .headAndPupil,
            canSelectHeadAndPupil: true,
            canSelectHeadOnly: true,
            canStartValidation: true,
            activeRecord: nil,
            lastValidationReport: nil,
            statusMessage: "リアルタイム視線推定中",
            candidateInputStatus: .running
        ).menuBarPresentation
        XCTAssertEqual(running.indicator, .running(cameraName: camera.localizedName))
        XCTAssertEqual(running.statusBarTitle, "● ここかも")
        XCTAssertFalse(running.showsPermissionSection)

        // 2. 未キャリブレーション
        let uncalibrated = PrototypeStatusSnapshot(
            pipelineState: .running(camera),
            activity: .idle,
            isCalibrated: false,
            isOverlayEnabled: true,
            selectedModelMode: .headAndPupil,
            canSelectHeadAndPupil: false,
            canSelectHeadOnly: false,
            canStartValidation: false,
            activeRecord: nil,
            lastValidationReport: nil,
            statusMessage: "未キャリブレーション",
            candidateInputStatus: .running
        ).menuBarPresentation
        XCTAssertEqual(uncalibrated.indicator, .uncalibrated(cameraName: camera.localizedName))
        XCTAssertEqual(uncalibrated.statusBarTitle, "○ ここかも")

        // 3. 一時停止（ユーザー一時停止／スリープ）
        let userPaused = PrototypeStatusSnapshot(
            pipelineState: .pausedByUser,
            activity: .idle,
            isCalibrated: true,
            isOverlayEnabled: true,
            selectedModelMode: .headAndPupil,
            canSelectHeadAndPupil: true,
            canSelectHeadOnly: true,
            canStartValidation: true,
            activeRecord: nil,
            lastValidationReport: nil,
            statusMessage: "一時停止中",
            candidateInputStatus: .running
        ).menuBarPresentation
        XCTAssertEqual(userPaused.indicator, .paused(reason: .user))
        XCTAssertEqual(userPaused.statusBarTitle, "⏸ ここかも")
        XCTAssertEqual(userPaused.pauseResumeTitle, "再開")

        let suspended = PrototypeStatusSnapshot(
            pipelineState: .suspended([.screenLocked]),
            activity: .idle,
            isCalibrated: true,
            isOverlayEnabled: true,
            selectedModelMode: .headAndPupil,
            canSelectHeadAndPupil: true,
            canSelectHeadOnly: true,
            canStartValidation: true,
            activeRecord: nil,
            lastValidationReport: nil,
            statusMessage: "画面ロック中",
            candidateInputStatus: .running
        ).menuBarPresentation
        XCTAssertEqual(suspended.indicator, .paused(reason: .systemSuspended))
        XCTAssertEqual(suspended.statusBarTitle, "⏸ ここかも")

        // 4. 権限不足
        let permissionMissing = PrototypeStatusSnapshot(
            pipelineState: .stopped,
            activity: .idle,
            isCalibrated: false,
            isOverlayEnabled: true,
            selectedModelMode: .headAndPupil,
            canSelectHeadAndPupil: false,
            canSelectHeadOnly: false,
            canStartValidation: false,
            activeRecord: nil,
            lastValidationReport: nil,
            statusMessage: "権限不足",
            candidateInputStatus: .permissionRevoked,
            permissionState: .revoked(
                revoked: [.accessibility],
                missing: [.accessibility],
                requiresRestartHint: false
            ),
            permissionSnapshot: PermissionSnapshot(camera: .authorized, isAccessibilityTrusted: false)
        ).menuBarPresentation
        XCTAssertEqual(
            permissionMissing.indicator,
            .permissionMissing(missing: [.accessibility], isRevoked: true, requiresRestartHint: false)
        )
        XCTAssertEqual(permissionMissing.statusBarTitle, "⚠ ここかも")
        XCTAssertTrue(permissionMissing.showsPermissionSection)

        // 5. エラー（カメラ未接続／カメラ失敗）
        let noCamera = PrototypeStatusSnapshot(
            pipelineState: .noCamera,
            activity: .idle,
            isCalibrated: false,
            isOverlayEnabled: true,
            selectedModelMode: .headAndPupil,
            canSelectHeadAndPupil: false,
            canSelectHeadOnly: false,
            canStartValidation: false,
            activeRecord: nil,
            lastValidationReport: nil,
            statusMessage: "カメラなし",
            candidateInputStatus: .running
        ).menuBarPresentation
        XCTAssertEqual(noCamera.indicator, .error(message: "利用可能なカメラが見つかりません"))
        XCTAssertEqual(noCamera.statusBarTitle, "⚠ ここかも")

        // オンライン補正のリセット連携（未有効時は無効、有効＋オフセットありで実行可能）
        let harness = try makeHarness(
            cameraAuth: .authorized,
            isAccessibilityTrusted: true,
            calibrated: true,
            hasCompletedOnboarding: true
        )
        XCTAssertFalse(harness.controller.snapshot.menuBarPresentation.isResetOnlineCalibrationEnabled)
        XCTAssertEqual(
            harness.controller.snapshot.menuBarPresentation.resetOnlineCalibrationTitle,
            "オンライン補正をリセット（未有効）"
        )

        var resetCount = 0
        harness.controller.configureOnlineCalibration(isEnabled: true, hasOffset: false) {
            resetCount += 1
        }
        XCTAssertFalse(harness.controller.snapshot.menuBarPresentation.isResetOnlineCalibrationEnabled)
        harness.controller.resetOnlineCalibration()
        XCTAssertEqual(resetCount, 0)

        harness.controller.setHasOnlineCalibrationOffset(true)
        XCTAssertTrue(harness.controller.snapshot.menuBarPresentation.isResetOnlineCalibrationEnabled)
        XCTAssertEqual(
            harness.controller.snapshot.menuBarPresentation.resetOnlineCalibrationTitle,
            "オンライン補正をリセット"
        )

        harness.controller.resetOnlineCalibration()
        XCTAssertEqual(resetCount, 1)
        XCTAssertFalse(harness.controller.hasOnlineCalibrationOffset)
        XCTAssertFalse(harness.controller.snapshot.menuBarPresentation.isResetOnlineCalibrationEnabled)
    }
}
