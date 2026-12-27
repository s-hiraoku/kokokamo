import Foundation
import XCTest
@testable import KokokamoCore

@MainActor
final class SettingsIntegrationTests: XCTestCase {
    // MARK: - Test Doubles

    private final class MockDisplayProvider: DisplayProviding {
        var displays: [DisplayInfo]

        init(displays: [DisplayInfo]) {
            self.displays = displays
        }

        func currentDisplays() throws -> [DisplayInfo] {
            displays
        }
    }

    private final class MockCameraDiscovery: CameraDiscovering, @unchecked Sendable {
        var cameras: [CameraDeviceInfo]
        private var onChange: (@Sendable ([CameraDeviceInfo]) -> Void)?

        init(cameras: [CameraDeviceInfo]) {
            self.cameras = cameras
        }

        func availableCameras() -> [CameraDeviceInfo] { cameras }

        func startObservingChanges(_ handler: @escaping @Sendable ([CameraDeviceInfo]) -> Void) {
            onChange = handler
        }

        func stopObservingChanges() {
            onChange = nil
        }

        func emitChange(_ newCameras: [CameraDeviceInfo]) {
            cameras = newCameras
            onChange?(newCameras)
        }
    }

    private final class MockCameraAuthorization: CameraAuthorizationChecking, @unchecked Sendable {
        var status: CameraAuthorizationStatus = .authorized

        func currentStatus() -> CameraAuthorizationStatus { status }
        func requestAccess() async -> Bool { status == .authorized }
    }

    private final class MockCameraSession: CameraSessionControlling, @unchecked Sendable {
        private(set) var startedDeviceHistory: [CameraIdentifier] = []
        private(set) var currentDeviceID: CameraIdentifier?
        private var onFrame: (@Sendable ([FaceFeatureSample], TimeInterval) -> Void)?

        func startCapture(
            deviceID: CameraIdentifier,
            configuration: CaptureConfiguration,
            onFrame: @escaping @Sendable ([FaceFeatureSample], TimeInterval) -> Void,
            onError: @escaping @Sendable (String) -> Void
        ) {
            startedDeviceHistory.append(deviceID)
            currentDeviceID = deviceID
            self.onFrame = onFrame
        }

        func stopCapture() {
            currentDeviceID = nil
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
        var windowIDs: Set<UInt32> = []
        private(set) var lastState: GazeOverlayState?

        func present(displays: [DisplayInfo]) {
            isPresented = true
        }

        func render(state: GazeOverlayState) {
            lastState = state
        }

        func dismiss() {
            isPresented = false
        }
    }

    private final class MockEventTapManager: EventTapManaging {
        private(set) var isRunning = false
        private var handler: (@Sendable (InputEvent) -> EventDisposition)?

        func start(handler: @escaping @Sendable (InputEvent) -> EventDisposition) throws {
            self.handler = handler
            isRunning = true
        }

        func stop() {
            isRunning = false
            handler = nil
        }

        @discardableResult
        func emit(_ event: InputEvent) -> EventDisposition {
            handler?(event) ?? .passThrough
        }

        func emitSingleModifierTap(_ modifier: ModifierKey, at startTime: TimeInterval) {
            _ = emit(.flagsChanged(
                keyCode: modifier.keyCode,
                modifiers: modifier.modifierFlag,
                deviceFlags: modifier.deviceFlagMask,
                timestamp: startTime
            ))
            _ = emit(.flagsChanged(
                keyCode: modifier.keyCode,
                modifiers: [],
                deviceFlags: 0,
                timestamp: startTime + 0.08
            ))
        }
    }

    private final class MockFrontmostAppObserver: FrontmostApplicationObserving {
        func startObserving(onFrontmostApplicationChange: @escaping @Sendable () -> Void) {}
        func stopObserving() {}
    }

    private final class MockCandidateOverlay: CandidateOverlayPresenting {
        private(set) var isPresented = false
        var windowIDs: Set<UInt32> = []
        var activeDisplayUUIDs: Set<String> = []
        private(set) var lastState: CandidateOverlayState = .hidden

        func present(displays: [DisplayInfo]) {
            isPresented = true
            activeDisplayUUIDs = Set(displays.map(\.uuid))
        }

        func render(state: CandidateOverlayState) {
            lastState = state
        }

        func dismiss() {
            isPresented = false
            activeDisplayUUIDs = []
        }
    }

    private final class RecordingClickExecutor: MouseClickExecuting, @unchecked Sendable {
        private let lock = NSLock()
        private var _requests: [ClickExecutionRequest] = []

        var requests: [ClickExecutionRequest] {
            lock.withLock { _requests }
        }

        func execute(_ request: ClickExecutionRequest) throws {
            lock.withLock { _requests.append(request) }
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
            rootsByWindowID
        }
    }

    private final class MockLoginItemManager: LoginItemManaging, @unchecked Sendable {
        private let lock = NSLock()
        private var _status: LoginItemRegistrationStatus
        private var _registerError: Error?
        private var _unregisterError: Error?
        private var _registerCalls = 0
        private var _unregisterCalls = 0
        private var _openSettingsCalls = 0

        var status: LoginItemRegistrationStatus {
            get { lock.withLock { _status } }
            set { lock.withLock { _status = newValue } }
        }

        var registerError: Error? {
            get { lock.withLock { _registerError } }
            set { lock.withLock { _registerError = newValue } }
        }

        var unregisterError: Error? {
            get { lock.withLock { _unregisterError } }
            set { lock.withLock { _unregisterError = newValue } }
        }

        var registerCalls: Int { lock.withLock { _registerCalls } }
        var unregisterCalls: Int { lock.withLock { _unregisterCalls } }
        var openSettingsCalls: Int { lock.withLock { _openSettingsCalls } }

        init(initialStatus: LoginItemRegistrationStatus = .notRegistered) {
            self._status = initialStatus
        }

        func currentStatus() -> LoginItemRegistrationStatus {
            lock.withLock { _status }
        }

        func register() throws {
            try lock.withLock {
                _registerCalls += 1
                if let error = _registerError {
                    throw error
                }
                _status = .enabled
            }
        }

        func unregister() throws {
            try lock.withLock {
                _unregisterCalls += 1
                if let error = _unregisterError {
                    throw error
                }
                _status = .notRegistered
            }
        }

        func openSystemSettingsLoginItems() {
            lock.withLock { _openSettingsCalls += 1 }
        }
    }

    private final class MockPermissionProvider: PermissionProviding, @unchecked Sendable {
        var camera: CameraAuthorizationStatus
        var isAccessibilityTrusted: Bool

        init(camera: CameraAuthorizationStatus, isAccessibilityTrusted: Bool) {
            self.camera = camera
            self.isAccessibilityTrusted = isAccessibilityTrusted
        }

        func currentSnapshot(isInputMonitoringRequired: Bool) -> PermissionSnapshot {
            PermissionSnapshot(
                camera: camera,
                isAccessibilityTrusted: isAccessibilityTrusted,
                isInputMonitoringGranted: true,
                isInputMonitoringRequired: isInputMonitoringRequired
            )
        }

        func requestCameraAccess() async -> Bool { camera == .authorized }
        func requestAccessibilityPrompt() -> Bool { isAccessibilityTrusted }
        func requestInputMonitoringPrompt() -> Bool { true }
    }

    private final class RecordingSettingsOpener: SystemSettingsOpening {
        private(set) var opened: [AppPermissionKind] = []

        func openSystemSettings(for permission: AppPermissionKind) -> Bool {
            opened.append(permission)
            return true
        }
    }

    private final class MockSettingsPresenter: SettingsWindowPresenting {
        private(set) var isPresented = false
        private(set) var lastSnapshot: PrototypeStatusSnapshot?

        func present(snapshot: PrototypeStatusSnapshot) {
            isPresented = true
            lastSnapshot = snapshot
        }

        func update(snapshot: PrototypeStatusSnapshot) {
            lastSnapshot = snapshot
        }

        func dismiss() {
            isPresented = false
        }
    }

    private final class MockOnboardingPresenter: PermissionOnboardingPresenting {
        private(set) var isPresented = false
        func present(flow: PermissionOnboardingFlow) { isPresented = true }
        func update(flow: PermissionOnboardingFlow) {}
        func dismiss() { isPresented = false }
    }

    private final class InMemoryOnboardingPreferences: OnboardingPreferencesStoring {
        var hasCompletedInitialOnboarding = true
    }

    private enum SampleError: LocalizedError {
        case registrationDenied

        var errorDescription: String? { "ログイン項目の登録がシステムに拒否されました" }
    }

    // MARK: - Fixtures

    private var tempDir: URL!
    private var suiteName: String!
    private var userDefaults: UserDefaults!

    private let builtInCamera = CameraDeviceInfo(
        id: CameraIdentifier(uniqueID: "built-in-facetime"),
        localizedName: "FaceTime HD カメラ",
        isBuiltIn: true
    )
    private let usbCamera = CameraDeviceInfo(
        id: CameraIdentifier(uniqueID: "usb-external-cam"),
        localizedName: "Logicool Brio",
        isBuiltIn: false
    )
    private let mainDisplay = DisplayInfo(
        uuid: "AAAA1111-BBBB-2222-CCCC-333344445555",
        frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
        backingScaleFactor: 2.0,
        isMain: true
    )

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kokokamo-settings-tests-\(UUID().uuidString)", isDirectory: true)
        suiteName = "com.kokokamo.tests.settings-integration.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        userDefaults.removePersistentDomain(forName: suiteName)
        userDefaults = nil
        suiteName = nil
        tempDir = nil
        super.tearDown()
    }

    // MARK: - Helpers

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

    private func makeTrainedRecord(
        cameraID: CameraIdentifier,
        displays: [DisplayInfo],
        createdAt: Date = Date()
    ) throws -> CalibrationRecord {
        let targets = CalibrationPointGenerator.generate(for: displays)
        let samples = targets.map { target in
            GazeCalibrationSample(
                sample: syntheticFaceSample(for: target.point, timestamp: 1.0),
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
        return CalibrationRecord(
            key: CalibrationKey(cameraID: cameraID, displays: displays),
            model: headAndPupil,
            headOnlyModel: headOnly,
            calibrationPointCount: samples.count,
            createdAt: createdAt
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 2.0,
        condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private struct Harness {
        let controller: GazePrototypeController
        let viewModel: SettingsViewModel
        let calibrationStore: JSONCalibrationStore
        let settingsStore: UserDefaultsAppSettingsStore
        let cameraDiscovery: MockCameraDiscovery
        let cameraSession: MockCameraSession
        let gazeOverlay: MockGazeOverlay
        let candidateOverlay: MockCandidateOverlay
        let tapManager: MockEventTapManager
        let clickExecutor: RecordingClickExecutor
        let loginItemManager: MockLoginItemManager
    }

    private func makeHarness(
        cameras: [CameraDeviceInfo]? = nil,
        buttons: [StaticAXNode] = [],
        permissionMonitor: PermissionMonitor? = nil,
        cameraAuthStatus: CameraAuthorizationStatus = .authorized,
        loginItemStatus: LoginItemRegistrationStatus = .notRegistered
    ) -> Harness {
        let calibrationStore = JSONCalibrationStore(directoryURL: tempDir)
        let settingsStore = UserDefaultsAppSettingsStore(userDefaults: userDefaults)
        let discovery = MockCameraDiscovery(cameras: cameras ?? [builtInCamera, usbCamera])
        let auth = MockCameraAuthorization()
        auth.status = cameraAuthStatus
        let session = MockCameraSession()
        let pipeline = FaceCapturePipeline(
            cameraDiscovery: discovery,
            authorizationChecker: auth,
            sessionController: session,
            powerAndLockObserver: MockPowerObserver()
        )
        let displayProvider = MockDisplayProvider(displays: [mainDisplay])
        let gazeOverlay = MockGazeOverlay()

        let controller = GazePrototypeController(
            pipeline: pipeline,
            displayProvider: displayProvider,
            store: calibrationStore,
            calibrationCoordinator: CalibrationSessionCoordinator(
                displayProvider: displayProvider,
                store: calibrationStore,
                overlayPresenter: MockCalibrationOverlay(),
                tickInterval: 0,
                clock: { 0 }
            ),
            validationCoordinator: ValidationSessionCoordinator(
                displayProvider: displayProvider,
                store: calibrationStore,
                overlayPresenter: MockCalibrationOverlay(),
                tickInterval: 0,
                clock: { 0 }
            ),
            gazeOverlay: gazeOverlay,
            isOverlayEnabled: true,
            autoValidateAfterCalibration: false,
            permissionMonitor: permissionMonitor,
            settingsStore: settingsStore
        )

        let tapManager = MockEventTapManager()
        let inputEngine = InputControlEngine(
            eventTap: tapManager,
            frontmostAppObserver: MockFrontmostAppObserver()
        )
        let window = WindowInfo(
            windowID: 100,
            ownerPID: 500,
            ownerName: "TestApp",
            title: "Main",
            bounds: QuartzRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let searchEngine = UIElementSearchEngine(
            windowListProvider: StaticWindowListProvider(windows: [window]),
            accessibilityProvider: StaticAccessibilityProvider(rootsByWindowID: [
                100: [StaticAXNode(role: "AXWindow", frame: window.bounds, children: buttons)],
            ])
        )
        let candidateOverlay = MockCandidateOverlay()
        let clickExecutor = RecordingClickExecutor()
        let candidateCoordinator = CandidateSelectionCoordinator(
            inputEngine: inputEngine,
            searchEngine: searchEngine,
            displayProvider: displayProvider,
            overlayPresenter: candidateOverlay,
            clickExecutor: clickExecutor,
            gazeSnapshotProvider: { [weak controller] in
                controller?.currentGazeSnapshotAvailability ?? .cameraUnavailable
            }
        )
        controller.attachCandidateSelectionCoordinator(candidateCoordinator)

        let loginItemManager = MockLoginItemManager(initialStatus: loginItemStatus)
        let viewModel = SettingsViewModel(controller: controller, loginItemManager: loginItemManager)
        controller.onSnapshotChange = { [weak viewModel] snapshot in
            viewModel?.syncFromController(snapshot: snapshot, resetDrafts: false)
        }

        return Harness(
            controller: controller,
            viewModel: viewModel,
            calibrationStore: calibrationStore,
            settingsStore: settingsStore,
            cameraDiscovery: discovery,
            cameraSession: session,
            gazeOverlay: gazeOverlay,
            candidateOverlay: candidateOverlay,
            tapManager: tapManager,
            clickExecutor: clickExecutor,
            loginItemManager: loginItemManager
        )
    }

    // MARK: - Live Settings Propagation Tests

    func testChangingHotkeyCameraLimitSearchRangeAndLabelsAppliesImmediately() async throws {
        // 中心 (720, 450) から近い順に 6 個のボタンを配置（うち 2 個は 360pt 離れた外周）
        let buttons = [
            StaticAXNode(role: "AXButton", title: "B1", frame: QuartzRect(x: 700, y: 430, width: 40, height: 40)),
            StaticAXNode(role: "AXButton", title: "B2", frame: QuartzRect(x: 760, y: 430, width: 40, height: 40)),
            StaticAXNode(role: "AXButton", title: "B3", frame: QuartzRect(x: 640, y: 430, width: 40, height: 40)),
            StaticAXNode(role: "AXButton", title: "B4", frame: QuartzRect(x: 700, y: 500, width: 40, height: 40)),
            StaticAXNode(role: "AXButton", title: "B5", frame: QuartzRect(x: 700, y: 360, width: 40, height: 40)),
            StaticAXNode(role: "AXButton", title: "Far", frame: QuartzRect(x: 1080, y: 430, width: 40, height: 40)), // dist = 380pt
        ]
        let harness = makeHarness(buttons: buttons)

        // 両カメラのキャリブレーションを保存
        try harness.calibrationStore.save(makeTrainedRecord(cameraID: builtInCamera.id, displays: [mainDisplay]))
        try harness.calibrationStore.save(makeTrainedRecord(cameraID: usbCamera.id, displays: [mainDisplay]))

        harness.controller.start()
        XCTAssertEqual(harness.cameraSession.currentDeviceID, builtInCamera.id)

        // 視線フレームを供給して中央付近の推定を確立
        harness.cameraSession.emit(
            samples: [syntheticFaceSample(for: QuartzPoint(x: 720, y: 450), timestamp: 1.0)],
            at: 1.0
        )
        await waitUntil {
            if case .available = harness.controller.currentGazeSnapshotAvailability { return true }
            return false
        }

        // 初期状態: 検索範囲倍率 1.0 (画面短辺 900 * 1/3 = 300pt)
        if case .tracking(_, let guideRadius, _) = harness.gazeOverlay.lastState {
            XCTAssertEqual(guideRadius, 300.0, accuracy: 1.0)
        } else {
            XCTFail("Expected tracking gaze overlay state")
        }

        // 1. ホットキーを F15 へ変更（レコーダー経由）→ 即座に反映・永続化される
        harness.viewModel.beginHotkeyRecording()
        XCTAssertTrue(harness.controller.candidateSelectionCoordinator?.inputEngine.isSuspended == true)
        // 記録中は旧ホットキー（右 Option）を押しても候補検索は発火しない
        harness.tapManager.emitSingleModifierTap(.rightOption, at: 2.0)
        XCTAssertEqual(harness.controller.candidateSelectionCoordinator?.sessionState, .idle)

        XCTAssertTrue(harness.viewModel.handleRecordedKeyDown(keyCode: .f15, modifiers: [.function]))
        XCTAssertFalse(harness.viewModel.isRecordingHotkey)
        XCTAssertFalse(harness.controller.candidateSelectionCoordinator?.inputEngine.isSuspended ?? true)
        XCTAssertEqual(harness.controller.settings.hotkey, .functionKey(.f15))
        XCTAssertEqual(harness.controller.candidateSelectionCoordinator?.inputEngine.hotkey, .functionKey(.f15))
        XCTAssertEqual(try harness.settingsStore.load().hotkey, .functionKey(.f15))
        XCTAssertEqual(harness.controller.snapshot.candidateInputStatusTitle, "ホットキー: 稼働中（F15）")

        // 旧ホットキー（右 Option）では反応しない
        harness.tapManager.emitSingleModifierTap(.rightOption, at: 3.0)
        XCTAssertEqual(harness.controller.candidateSelectionCoordinator?.sessionState, .idle)

        // 2. 候補表示上限を 4・ラベル文字を "q w e r t y"・検索範囲倍率を 1.5 (450pt) へ変更
        harness.viewModel.updateMaxCandidatesPerPage(4)
        harness.viewModel.updateLabelInput("q w e r t y")
        harness.viewModel.updateSearchRadiusScale(1.5)

        XCTAssertEqual(harness.controller.settings.maxCandidatesPerPage, 4)
        XCTAssertEqual(harness.controller.settings.labelCharacters, ["q", "w", "e", "r", "t", "y"])
        XCTAssertEqual(harness.controller.settings.searchRadiusScale, 1.5, accuracy: 1e-9)

        // 視線オーバーレイの目安半径も即座に 450pt (900 * 1/3 * 1.5) へ更新される
        if case .tracking(_, let updatedGuideRadius, _) = harness.gazeOverlay.lastState {
            XCTAssertEqual(updatedGuideRadius, 450.0, accuracy: 1.0)
        } else {
            XCTFail("Expected updated tracking gaze overlay state")
        }

        // 3. 新ホットキー F15 を押すと、450pt の範囲で 6 件すべて拾い、1 ページ 4 件・ラベル q,w,e,r で表示される
        _ = harness.tapManager.emit(.keyDown(keyCode: .f15, modifiers: [], timestamp: 4.0))
        _ = harness.tapManager.emit(.keyUp(keyCode: .f15, modifiers: [], timestamp: 4.05))
        await waitUntil {
            harness.controller.candidateSelectionCoordinator?.isPresentingCandidates == true
        }

        let searchResult = try XCTUnwrap(harness.controller.candidateSelectionCoordinator?.lastSearchResult)
        XCTAssertEqual(searchResult.initialSearchRadius, 450.0, accuracy: 1.0)
        XCTAssertEqual(searchResult.candidates.count, 6)

        let page = try XCTUnwrap(harness.controller.candidateSelectionCoordinator?.currentPage)
        XCTAssertEqual(page.items.count, 4)
        XCTAssertEqual(page.totalPages, 2)
        XCTAssertEqual(page.items.map(\.binding.label), ["q", "w", "e", "r"])

        // 新ラベル "q" を押すと最寄り候補（B1）がクリックされる
        _ = harness.tapManager.emit(.keyDown(keyCode: .ansiQ, modifiers: [], timestamp: 4.5))
        _ = harness.tapManager.emit(.keyUp(keyCode: .ansiQ, modifiers: [], timestamp: 4.55))
        XCTAssertEqual(harness.clickExecutor.requests.count, 1)
        XCTAssertEqual(harness.clickExecutor.requests[0].point, QuartzPoint(x: 720, y: 450))

        // 4. カメラを外付け USB カメラへ切り替えると即座にキャプチャセッションが切り替わる
        harness.viewModel.selectPreferredCamera(uniqueID: usbCamera.id.uniqueID)
        XCTAssertEqual(harness.cameraSession.currentDeviceID, usbCamera.id)
        XCTAssertEqual(harness.controller.settings.preferredCameraID, usbCamera.id)
        XCTAssertEqual(try harness.settingsStore.load().preferredCameraID, usbCamera.id)

        // 自動（内蔵優先）へ戻すと内蔵カメラへ即座に復帰する
        harness.viewModel.selectPreferredCamera(uniqueID: "")
        XCTAssertEqual(harness.cameraSession.currentDeviceID, builtInCamera.id)
        XCTAssertNil(harness.controller.settings.preferredCameraID)
    }

    func testInvalidEditsInSettingsViewModelShowClearErrorsAndDoNotPersistInvalidState() throws {
        let harness = makeHarness()
        let initialSaved = harness.controller.settings

        // 上限を 14 に増やすと、ラベル 12 文字のままでは不足エラーになり保存されない
        harness.viewModel.updateMaxCandidatesPerPage(14)
        XCTAssertNotNil(harness.viewModel.labelValidationErrorMessage)
        XCTAssertTrue(harness.viewModel.hasUnsavedCandidateDraft)
        XCTAssertEqual(harness.controller.settings.maxCandidatesPerPage, 12)
        XCTAssertEqual(try harness.settingsStore.load(), initialSaved)

        // 重複文字を含めると重複エラーになり保存されない
        harness.viewModel.updateLabelInput("f f d k s l a g h r u e i o")
        XCTAssertNotNil(harness.viewModel.labelValidationErrorMessage)
        XCTAssertEqual(harness.controller.settings.maxCandidatesPerPage, 12)
        XCTAssertEqual(try harness.settingsStore.load(), initialSaved)

        // 予約キー（Tab / Esc）を含めるとエラーになり保存されない
        harness.viewModel.updateLabelInput("f j d k s l a g h r u e i Tab")
        XCTAssertNotNil(harness.viewModel.labelValidationErrorMessage)
        XCTAssertEqual(try harness.settingsStore.load(), initialSaved)

        // 有効な 14 文字へ修正すると、上限 14 と新ラベルが一括で即時保存・反映される
        harness.viewModel.updateLabelInput("f j d k s l a g h r u e i o")
        XCTAssertNil(harness.viewModel.labelValidationErrorMessage)
        XCTAssertFalse(harness.viewModel.hasUnsavedCandidateDraft)
        XCTAssertEqual(harness.controller.settings.maxCandidatesPerPage, 14)
        XCTAssertEqual(harness.controller.settings.labelCharacters.count, 14)
        XCTAssertEqual(try harness.settingsStore.load().maxCandidatesPerPage, 14)

        // 修飾キーが空の組み合わせホットキーはエラー表示して保存しない
        let savedHotkey = harness.controller.settings.hotkey
        harness.viewModel.updateKeyCombination(keyCode: .ansiK, modifiers: [])
        XCTAssertNotNil(harness.viewModel.hotkeyErrorMessage)
        XCTAssertEqual(harness.controller.settings.hotkey, savedHotkey)
    }

    // MARK: - Calibration Deletion Tests

    func testDeletingSavedCalibrationsIndividuallyAndAllUpdatesStoreAndActiveState() throws {
        let harness = makeHarness()
        let builtInRecord = try makeTrainedRecord(
            cameraID: builtInCamera.id,
            displays: [mainDisplay],
            createdAt: Date(timeIntervalSince1970: 2_000)
        )
        let usbRecord = try makeTrainedRecord(
            cameraID: usbCamera.id,
            displays: [mainDisplay],
            createdAt: Date(timeIntervalSince1970: 1_000)
        )
        try harness.calibrationStore.save(builtInRecord)
        try harness.calibrationStore.save(usbRecord)

        harness.controller.start()
        harness.viewModel.reloadSavedCalibrations()

        XCTAssertTrue(harness.controller.snapshot.isCalibrated)
        XCTAssertEqual(harness.viewModel.savedCalibrations.count, 2)
        XCTAssertEqual(harness.viewModel.savedCalibrations[0].key, builtInRecord.key)
        XCTAssertTrue(harness.viewModel.savedCalibrations[0].isActive)
        XCTAssertEqual(harness.viewModel.savedCalibrations[0].cameraDisplayName, builtInCamera.localizedName)
        XCTAssertFalse(harness.viewModel.savedCalibrations[1].isActive)

        // 1. 非アクティブ（USB カメラ）レコードを個別削除 → アクティブな内蔵モデルは維持される
        harness.viewModel.deleteCalibration(for: usbRecord.key)
        XCTAssertEqual(try harness.calibrationStore.allRecords().count, 1)
        XCTAssertEqual(harness.viewModel.savedCalibrations.count, 1)
        XCTAssertTrue(harness.controller.snapshot.isCalibrated)
        XCTAssertEqual(harness.controller.activeRecord?.key, builtInRecord.key)

        // 2. アクティブな内蔵レコードを個別削除 → 未キャリブレーション状態へ即座に移行
        harness.viewModel.deleteCalibration(for: builtInRecord.key)
        XCTAssertTrue(try harness.calibrationStore.allRecords().isEmpty)
        XCTAssertTrue(harness.viewModel.savedCalibrations.isEmpty)
        XCTAssertFalse(harness.controller.snapshot.isCalibrated)
        XCTAssertNil(harness.controller.activeRecord)
        XCTAssertEqual(harness.gazeOverlay.lastState, .uncalibrated)

        // 3. 複数レコードを再保存して全削除を実行
        try harness.calibrationStore.save(builtInRecord)
        try harness.calibrationStore.save(usbRecord)
        harness.controller.handleDisplayConfigurationChanged()
        XCTAssertTrue(harness.controller.snapshot.isCalibrated)
        harness.viewModel.reloadSavedCalibrations()
        XCTAssertEqual(harness.viewModel.savedCalibrations.count, 2)

        harness.viewModel.deleteAllCalibrations()
        XCTAssertTrue(try harness.calibrationStore.allRecords().isEmpty)
        XCTAssertTrue(harness.viewModel.savedCalibrations.isEmpty)
        XCTAssertFalse(harness.controller.snapshot.isCalibrated)
        XCTAssertEqual(harness.gazeOverlay.lastState, .uncalibrated)
    }

    // MARK: - Login Item (`SMAppService`) Sync Tests

    func testLoginItemToggleRegistersUnregistersSyncsExternalChangesAndHandlesErrors() {
        let harness = makeHarness(loginItemStatus: .notRegistered)

        XCTAssertEqual(harness.viewModel.loginItemStatus, .notRegistered)
        XCTAssertFalse(harness.viewModel.isLaunchAtLoginEnabled)

        // ON にすると register() が呼ばれ、システム状態が .enabled へ同期される
        harness.viewModel.setLaunchAtLogin(true)
        XCTAssertEqual(harness.loginItemManager.registerCalls, 1)
        XCTAssertEqual(harness.viewModel.loginItemStatus, .enabled)
        XCTAssertTrue(harness.viewModel.isLaunchAtLoginEnabled)
        XCTAssertNil(harness.viewModel.loginItemErrorMessage)

        // OFF にすると unregister() が呼ばれ、.notRegistered へ同期される
        harness.viewModel.setLaunchAtLogin(false)
        XCTAssertEqual(harness.loginItemManager.unregisterCalls, 1)
        XCTAssertEqual(harness.viewModel.loginItemStatus, .notRegistered)
        XCTAssertFalse(harness.viewModel.isLaunchAtLoginEnabled)

        // macOS システム設定側で状態が外部変更された場合、refreshExternalState() で同期される
        harness.loginItemManager.status = .requiresApproval
        harness.viewModel.refreshExternalState()
        XCTAssertEqual(harness.viewModel.loginItemStatus, .requiresApproval)
        XCTAssertFalse(harness.viewModel.isLaunchAtLoginEnabled)

        harness.viewModel.openSystemSettingsLoginItems()
        XCTAssertEqual(harness.loginItemManager.openSettingsCalls, 1)

        // 承認待ちの登録は、承認せずに取り下げられる
        harness.viewModel.setLaunchAtLogin(false)
        XCTAssertEqual(harness.loginItemManager.unregisterCalls, 2)
        XCTAssertEqual(harness.viewModel.loginItemStatus, .notRegistered)

        // register() 失敗時はエラーを表示し、実際のシステム状態（false）と一致したままにする
        harness.loginItemManager.status = .notRegistered
        harness.loginItemManager.registerError = SampleError.registrationDenied
        harness.viewModel.setLaunchAtLogin(true)
        XCTAssertNotNil(harness.viewModel.loginItemErrorMessage)
        XCTAssertEqual(harness.viewModel.loginItemStatus, .notRegistered)
        XCTAssertFalse(harness.viewModel.isLaunchAtLoginEnabled)
    }

    // MARK: - Settings Access Without Permissions

    func testSettingsRemainAccessibleAndEditableWhenPermissionsAreMissing() throws {
        let permProvider = MockPermissionProvider(camera: .denied, isAccessibilityTrusted: false)
        let monitor = PermissionMonitor(
            provider: permProvider,
            settingsOpener: RecordingSettingsOpener()
        )
        let harness = makeHarness(
            permissionMonitor: monitor,
            cameraAuthStatus: .denied,
            loginItemStatus: .notRegistered
        )
        let settingsPresenter = MockSettingsPresenter()
        let shell = AppPermissionShellCoordinator(
            controller: harness.controller,
            onboardingPreferences: InMemoryOnboardingPreferences(),
            onboardingPresenter: MockOnboardingPresenter(),
            settingsPresenter: settingsPresenter
        )

        shell.handleApplicationDidFinishLaunching()
        XCTAssertFalse(harness.controller.snapshot.permissionState.isAllGranted)

        // 権限不足でも設定画面が開ける
        shell.openSettings()
        XCTAssertTrue(settingsPresenter.isPresented)
        XCTAssertFalse(harness.viewModel.canStartCalibration)
        XCTAssertNotNil(harness.viewModel.calibrationDisabledReason)

        // 権限不足でもホットキー・カメラ・上限・範囲・ラベル・ログイン時起動を変更・永続化できる
        harness.viewModel.selectFunctionKey(.f17)
        harness.viewModel.selectPreferredCamera(uniqueID: usbCamera.id.uniqueID)
        harness.viewModel.updateMaxCandidatesPerPage(8)
        harness.viewModel.updateSearchRadiusScale(0.75)
        harness.viewModel.updateLabelInput("a s d f j k l g")
        harness.viewModel.setLaunchAtLogin(true)

        let persisted = try harness.settingsStore.load()
        XCTAssertEqual(persisted.hotkey, .functionKey(.f17))
        XCTAssertEqual(persisted.preferredCameraID, usbCamera.id)
        XCTAssertEqual(persisted.maxCandidatesPerPage, 8)
        XCTAssertEqual(persisted.searchRadiusScale, 0.75, accuracy: 1e-9)
        XCTAssertEqual(persisted.labelCharacters, ["a", "s", "d", "f", "j", "k", "l", "g"])
        XCTAssertTrue(harness.viewModel.isLaunchAtLoginEnabled)
    }
}
