import AppKit
import KokokamoCore

@main
enum KokokamoApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Dock に出さずメニューバーに常駐する（LSUIElement 相当）。
        app.setActivationPolicy(.accessory)
        // NSApplication.delegate は弱参照のため、実行中は保持する。
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var indicatorStatusMenuItem: NSMenuItem?
    private var detailStatusMenuItem: NSMenuItem?

    private var permissionSeparatorMenuItem: NSMenuItem?
    private var permissionBannerMenuItem: NSMenuItem?
    private var permissionRestartHintMenuItem: NSMenuItem?
    private var openOnboardingMenuItem: NSMenuItem?
    private var openCameraSettingsMenuItem: NSMenuItem?
    private var openAccessibilitySettingsMenuItem: NSMenuItem?
    private var openInputMonitoringSettingsMenuItem: NSMenuItem?
    private var refreshPermissionsMenuItem: NSMenuItem?

    private var pauseResumeMenuItem: NSMenuItem?
    private var calibrateMenuItem: NSMenuItem?
    private var resetOnlineCalibrationMenuItem: NSMenuItem?
    private var openSettingsMenuItem: NSMenuItem?

    // 診断・検証サブメニュー（試作1互換の検証・デバッグ導線）
    private var cameraDetailMenuItem: NSMenuItem?
    private var modelStatusMenuItem: NSMenuItem?
    private var hotkeyStatusMenuItem: NSMenuItem?
    private var retryHotkeyMenuItem: NSMenuItem?
    private var validateMenuItem: NSMenuItem?
    private var showReportMenuItem: NSMenuItem?
    private var exportJSONMenuItem: NSMenuItem?
    private var exportCSVMenuItem: NSMenuItem?
    private var overlayToggleMenuItem: NSMenuItem?
    private var headOnlyModeMenuItem: NSMenuItem?
    private var headAndPupilModeMenuItem: NSMenuItem?

    private let calibrationStore = JSONCalibrationStore.makeDefault()
    private let settingsStore = UserDefaultsAppSettingsStore()
    private let onboardingPreferences = UserDefaultsOnboardingPreferencesStore()
    private lazy var prototypeController = GazePrototypeController.makeSystemDefault(
        store: calibrationStore,
        settingsStore: settingsStore,
        autoValidateAfterCalibration: true
    )
    private lazy var settingsViewModel = SettingsViewModel(
        controller: prototypeController,
        loginItemManager: SystemLoginItemManager()
    )
    private let onboardingWindowController = PermissionOnboardingWindowController()
    private lazy var settingsWindowController = SettingsWindowController(
        viewModel: settingsViewModel
    )
    private let reportWindowController = ValidationReportWindowController()
    private lazy var shellCoordinator = AppPermissionShellCoordinator(
        controller: prototypeController,
        onboardingPreferences: onboardingPreferences,
        onboardingPresenter: onboardingWindowController,
        settingsPresenter: settingsWindowController
    )

    private var screenParametersObserver: NSObjectProtocol?
    private var appDidBecomeActiveObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusMenu()
        configureControllers()
        observeSystemNotifications()
        shellCoordinator.handleApplicationDidFinishLaunching()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }
        if let appDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(appDidBecomeActiveObserver)
            self.appDidBecomeActiveObserver = nil
        }
        prototypeController.stop()
    }

    private func configureControllers() {
        prototypeController.onSnapshotChange = { [weak self] snapshot in
            self?.applySnapshot(snapshot)
            self?.shellCoordinator.handleSnapshotUpdate(snapshot)
        }
        prototypeController.onValidationReport = { [weak self] report in
            self?.reportWindowController.show(report: report)
        }
        reportWindowController.onRequestRecalibration = { [weak self] in
            self?.prototypeController.startCalibration()
        }

        onboardingWindowController.onPrimaryAction = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.shellCoordinator.performOnboardingPrimaryAction()
            }
        }
        onboardingWindowController.onOpenSystemSettings = { [weak self] kind in
            _ = self?.shellCoordinator.openSystemSettings(for: kind)
        }
        onboardingWindowController.onRefreshPermissions = { [weak self] in
            self?.prototypeController.refreshPermissions()
        }
        onboardingWindowController.onGoBack = { [weak self] in
            self?.shellCoordinator.goBackOnboardingStep()
        }
        onboardingWindowController.onDismissForLater = { [weak self] in
            self?.shellCoordinator.dismissOnboardingForLater()
        }

        settingsWindowController.onOpenSystemSettings = { [weak self] kind in
            _ = self?.shellCoordinator.openSystemSettings(for: kind)
        }
        settingsWindowController.onOpenOnboarding = { [weak self] in
            self?.shellCoordinator.openOnboarding()
        }
        settingsWindowController.onRefreshPermissions = { [weak self] in
            self?.prototypeController.refreshPermissions()
        }

        applySnapshot(prototypeController.snapshot)
    }

    private func observeSystemNotifications() {
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.prototypeController.handleDisplayConfigurationChanged()
            }
        }

        appDidBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.shellCoordinator.handleApplicationDidBecomeActive()
                self?.settingsWindowController.handleApplicationDidBecomeActive()
            }
        }
    }

    private func setupStatusMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "ここかも"

        let menu = NSMenu()
        menu.autoenablesItems = false

        // 1. カメラ稼働状態インジケータ
        let indicatorItem = NSMenuItem(title: "状態: 待機中", action: nil, keyEquivalent: "")
        indicatorItem.isEnabled = false
        menu.addItem(indicatorItem)
        indicatorStatusMenuItem = indicatorItem

        let detailStatus = NSMenuItem(title: "詳細: 待機中", action: nil, keyEquivalent: "")
        detailStatus.isEnabled = false
        menu.addItem(detailStatus)
        detailStatusMenuItem = detailStatus

        // 2. 権限不足の案内（不足・取消があるときのみ表示）
        let permSeparator = NSMenuItem.separator()
        menu.addItem(permSeparator)
        permissionSeparatorMenuItem = permSeparator

        let permBanner = NSMenuItem(title: "権限不足", action: nil, keyEquivalent: "")
        permBanner.isEnabled = false
        menu.addItem(permBanner)
        permissionBannerMenuItem = permBanner

        let permRestartHint = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        permRestartHint.isEnabled = false
        permRestartHint.isHidden = true
        menu.addItem(permRestartHint)
        permissionRestartHintMenuItem = permRestartHint

        let openOnboarding = NSMenuItem(
            title: "権限の案内を開く…",
            action: #selector(openOnboardingWindow),
            keyEquivalent: ""
        )
        openOnboarding.target = self
        menu.addItem(openOnboarding)
        openOnboardingMenuItem = openOnboarding

        let openCameraSettings = NSMenuItem(
            title: AppPermissionKind.camera.systemSettingsMenuTitle,
            action: #selector(openCameraSystemSettings),
            keyEquivalent: ""
        )
        openCameraSettings.target = self
        menu.addItem(openCameraSettings)
        openCameraSettingsMenuItem = openCameraSettings

        let openAccessibilitySettings = NSMenuItem(
            title: AppPermissionKind.accessibility.systemSettingsMenuTitle,
            action: #selector(openAccessibilitySystemSettings),
            keyEquivalent: ""
        )
        openAccessibilitySettings.target = self
        menu.addItem(openAccessibilitySettings)
        openAccessibilitySettingsMenuItem = openAccessibilitySettings

        let openInputMonitoringSettings = NSMenuItem(
            title: AppPermissionKind.inputMonitoring.systemSettingsMenuTitle,
            action: #selector(openInputMonitoringSystemSettings),
            keyEquivalent: ""
        )
        openInputMonitoringSettings.target = self
        menu.addItem(openInputMonitoringSettings)
        openInputMonitoringSettingsMenuItem = openInputMonitoringSettings

        let refreshPermissions = NSMenuItem(
            title: "権限状態を再確認",
            action: #selector(refreshPermissionsClicked),
            keyEquivalent: ""
        )
        refreshPermissions.target = self
        menu.addItem(refreshPermissions)
        refreshPermissionsMenuItem = refreshPermissions

        menu.addItem(.separator())

        // 3. 一時停止／再開
        let pauseResume = NSMenuItem(
            title: "一時停止",
            action: #selector(togglePause),
            keyEquivalent: "p"
        )
        pauseResume.target = self
        menu.addItem(pauseResume)
        pauseResumeMenuItem = pauseResume

        // 4. 合わせ直し（キャリブレーション）
        let calibrate = NSMenuItem(
            title: "合わせ直し（キャリブレーション）",
            action: #selector(toggleCalibration),
            keyEquivalent: "c"
        )
        calibrate.target = self
        menu.addItem(calibrate)
        calibrateMenuItem = calibrate

        // 5. オンライン補正のリセット
        let resetOnline = NSMenuItem(
            title: "オンライン補正をリセット（未有効）",
            action: #selector(resetOnlineCalibration),
            keyEquivalent: ""
        )
        resetOnline.target = self
        menu.addItem(resetOnline)
        resetOnlineCalibrationMenuItem = resetOnline

        menu.addItem(.separator())

        // 診断・検証サブメニュー
        let diagnosticsMenuItem = NSMenuItem(title: "診断・検証", action: nil, keyEquivalent: "")
        diagnosticsMenuItem.submenu = makeDiagnosticsSubmenu()
        menu.addItem(diagnosticsMenuItem)

        menu.addItem(.separator())

        // 6. 設定を開く
        let openSettings = NSMenuItem(
            title: "設定…",
            action: #selector(openSettingsWindow),
            keyEquivalent: ","
        )
        openSettings.target = self
        menu.addItem(openSettings)
        openSettingsMenuItem = openSettings

        // 7. 終了
        let quit = NSMenuItem(
            title: "終了",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quit.target = NSApp
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
    }

    private func makeDiagnosticsSubmenu() -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let cameraDetail = NSMenuItem(title: "カメラ: 待機中", action: nil, keyEquivalent: "")
        cameraDetail.isEnabled = false
        submenu.addItem(cameraDetail)
        cameraDetailMenuItem = cameraDetail

        let modelStatus = NSMenuItem(title: "キャリブレーション: 未実施", action: nil, keyEquivalent: "")
        modelStatus.isEnabled = false
        submenu.addItem(modelStatus)
        modelStatusMenuItem = modelStatus

        let hotkeyStatus = NSMenuItem(title: "ホットキー: 待機中", action: nil, keyEquivalent: "")
        hotkeyStatus.isEnabled = false
        submenu.addItem(hotkeyStatus)
        hotkeyStatusMenuItem = hotkeyStatus

        submenu.addItem(.separator())

        let retryHotkey = NSMenuItem(
            title: "ホットキー監視を再開",
            action: #selector(retryHotkeyMonitoring),
            keyEquivalent: ""
        )
        retryHotkey.target = self
        submenu.addItem(retryHotkey)
        retryHotkeyMenuItem = retryHotkey

        let validate = NSMenuItem(
            title: "ズレ測定を実行",
            action: #selector(toggleValidation),
            keyEquivalent: "v"
        )
        validate.target = self
        submenu.addItem(validate)
        validateMenuItem = validate

        let showReport = NSMenuItem(
            title: "測定レポートを表示",
            action: #selector(showLastReport),
            keyEquivalent: ""
        )
        showReport.target = self
        submenu.addItem(showReport)
        showReportMenuItem = showReport

        let exportJSON = NSMenuItem(
            title: "測定結果を JSON で書き出す…",
            action: #selector(exportLastReportJSON),
            keyEquivalent: ""
        )
        exportJSON.target = self
        submenu.addItem(exportJSON)
        exportJSONMenuItem = exportJSON

        let exportCSV = NSMenuItem(
            title: "測定結果を CSV で書き出す…",
            action: #selector(exportLastReportCSV),
            keyEquivalent: ""
        )
        exportCSV.target = self
        submenu.addItem(exportCSV)
        exportCSVMenuItem = exportCSV

        submenu.addItem(.separator())

        let overlayToggle = NSMenuItem(
            title: "オーバーレイ表示",
            action: #selector(toggleOverlay),
            keyEquivalent: "o"
        )
        overlayToggle.target = self
        submenu.addItem(overlayToggle)
        overlayToggleMenuItem = overlayToggle

        let headAndPupil = NSMenuItem(
            title: "表示モード: 瞳補正あり",
            action: #selector(selectHeadAndPupilMode),
            keyEquivalent: ""
        )
        headAndPupil.target = self
        submenu.addItem(headAndPupil)
        headAndPupilModeMenuItem = headAndPupil

        let headOnly = NSMenuItem(
            title: "表示モード: 頭のみ",
            action: #selector(selectHeadOnlyMode),
            keyEquivalent: ""
        )
        headOnly.target = self
        submenu.addItem(headOnly)
        headOnlyModeMenuItem = headOnly

        return submenu
    }

    private func applySnapshot(_ snapshot: PrototypeStatusSnapshot) {
        let presentation = snapshot.menuBarPresentation

        statusItem?.button?.title = presentation.statusBarTitle
        statusItem?.button?.toolTip = presentation.statusBarToolTip

        indicatorStatusMenuItem?.title = presentation.indicatorMenuTitle
        detailStatusMenuItem?.title = presentation.detailStatusTitle

        // 権限不足・取消セクションの表示切替
        let showPerm = presentation.showsPermissionSection
        permissionSeparatorMenuItem?.isHidden = !showPerm
        permissionBannerMenuItem?.isHidden = !showPerm
        permissionBannerMenuItem?.title = presentation.permissionGuidanceTitle ?? ""

        if let restartHint = presentation.permissionRestartHint, showPerm {
            permissionRestartHintMenuItem?.title = "※ \(restartHint)"
            permissionRestartHintMenuItem?.isHidden = false
        } else {
            permissionRestartHintMenuItem?.isHidden = true
        }

        openOnboardingMenuItem?.isHidden = !showPerm
        openOnboardingMenuItem?.isEnabled = showPerm
        refreshPermissionsMenuItem?.isHidden = !showPerm
        refreshPermissionsMenuItem?.isEnabled = showPerm

        let missing = Set(presentation.missingPermissionShortcuts)
        openCameraSettingsMenuItem?.isHidden = !(showPerm && missing.contains(.camera))
        openCameraSettingsMenuItem?.isEnabled = showPerm && missing.contains(.camera)
        openAccessibilitySettingsMenuItem?.isHidden = !(showPerm && missing.contains(.accessibility))
        openAccessibilitySettingsMenuItem?.isEnabled = showPerm && missing.contains(.accessibility)
        openInputMonitoringSettingsMenuItem?.isHidden = !(showPerm && missing.contains(.inputMonitoring))
        openInputMonitoringSettingsMenuItem?.isEnabled = showPerm && missing.contains(.inputMonitoring)

        // 主要メニュー操作
        pauseResumeMenuItem?.title = presentation.pauseResumeTitle
        pauseResumeMenuItem?.isEnabled = presentation.isPauseResumeEnabled

        calibrateMenuItem?.title = presentation.calibrateTitle
        calibrateMenuItem?.isEnabled = presentation.isCalibrateEnabled

        resetOnlineCalibrationMenuItem?.title = presentation.resetOnlineCalibrationTitle
        resetOnlineCalibrationMenuItem?.isEnabled = presentation.isResetOnlineCalibrationEnabled

        openSettingsMenuItem?.title = presentation.openSettingsTitle
        openSettingsMenuItem?.isEnabled = presentation.isOpenSettingsEnabled

        // 診断・検証サブメニュー
        cameraDetailMenuItem?.title = snapshot.cameraStatusTitle
        modelStatusMenuItem?.title = snapshot.modelStatusTitle
        hotkeyStatusMenuItem?.title = snapshot.candidateInputStatusTitle

        retryHotkeyMenuItem?.isHidden = !snapshot.canRetryCandidateInput
        retryHotkeyMenuItem?.isEnabled = snapshot.canRetryCandidateInput

        validateMenuItem?.title = snapshot.activity == .validating
            ? "ズレ測定をキャンセル"
            : "ズレ測定を実行"
        validateMenuItem?.isEnabled = snapshot.activity == .validating
            || (!showPerm && snapshot.activity == .idle && snapshot.canStartValidation)

        let hasReport = snapshot.lastValidationReport != nil
        showReportMenuItem?.isEnabled = hasReport
        exportJSONMenuItem?.isEnabled = hasReport
        exportCSVMenuItem?.isEnabled = hasReport

        overlayToggleMenuItem?.state = snapshot.isOverlayEnabled ? .on : .off
        headAndPupilModeMenuItem?.state = snapshot.selectedModelMode == .headAndPupil ? .on : .off
        headOnlyModeMenuItem?.state = snapshot.selectedModelMode == .headOnly ? .on : .off
        headAndPupilModeMenuItem?.isEnabled = !snapshot.isCalibrated || snapshot.canSelectHeadAndPupil
        headOnlyModeMenuItem?.isEnabled = !snapshot.isCalibrated || snapshot.canSelectHeadOnly
    }

    // MARK: - Menu Actions

    @objc private func openOnboardingWindow() {
        shellCoordinator.openOnboarding()
    }

    @objc private func openCameraSystemSettings() {
        _ = shellCoordinator.openSystemSettings(for: .camera)
    }

    @objc private func openAccessibilitySystemSettings() {
        _ = shellCoordinator.openSystemSettings(for: .accessibility)
    }

    @objc private func openInputMonitoringSystemSettings() {
        _ = shellCoordinator.openSystemSettings(for: .inputMonitoring)
    }

    @objc private func refreshPermissionsClicked() {
        prototypeController.refreshPermissions()
    }

    @objc private func openSettingsWindow() {
        shellCoordinator.openSettings()
    }

    @objc private func retryHotkeyMonitoring() {
        _ = prototypeController.retryCandidateInputStart()
    }

    @objc private func togglePause() {
        prototypeController.togglePause()
    }

    @objc private func toggleCalibration() {
        prototypeController.toggleCalibration()
    }

    @objc private func resetOnlineCalibration() {
        prototypeController.resetOnlineCalibration()
    }

    @objc private func toggleValidation() {
        prototypeController.toggleValidation()
    }

    @objc private func showLastReport() {
        guard let report = prototypeController.lastValidationReport else { return }
        reportWindowController.show(report: report)
    }

    @objc private func exportLastReportJSON() {
        guard let report = prototypeController.lastValidationReport else { return }
        reportWindowController.exportJSON(report: report)
    }

    @objc private func exportLastReportCSV() {
        guard let report = prototypeController.lastValidationReport else { return }
        reportWindowController.exportCSV(report: report)
    }

    @objc private func toggleOverlay() {
        prototypeController.toggleOverlayEnabled()
    }

    @objc private func selectHeadAndPupilMode() {
        prototypeController.setModelMode(.headAndPupil)
    }

    @objc private func selectHeadOnlyMode() {
        prototypeController.setModelMode(.headOnly)
    }
}
