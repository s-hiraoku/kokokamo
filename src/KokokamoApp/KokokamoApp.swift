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
    private var cameraStatusMenuItem: NSMenuItem?
    private var modelStatusMenuItem: NSMenuItem?
    private var hotkeyStatusMenuItem: NSMenuItem?
    private var detailStatusMenuItem: NSMenuItem?
    private var retryHotkeyMenuItem: NSMenuItem?
    private var pauseResumeMenuItem: NSMenuItem?
    private var calibrateMenuItem: NSMenuItem?
    private var validateMenuItem: NSMenuItem?
    private var showReportMenuItem: NSMenuItem?
    private var exportJSONMenuItem: NSMenuItem?
    private var exportCSVMenuItem: NSMenuItem?
    private var overlayToggleMenuItem: NSMenuItem?
    private var headOnlyModeMenuItem: NSMenuItem?
    private var headAndPupilModeMenuItem: NSMenuItem?

    private let calibrationStore = JSONCalibrationStore.makeDefault()
    private lazy var prototypeController = GazePrototypeController.makeSystemDefault(
        store: calibrationStore,
        autoValidateAfterCalibration: true
    )
    private let reportWindowController = ValidationReportWindowController()
    private var screenParametersObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusMenu()
        configureController()
        observeDisplayChanges()

        Task { [weak self] in
            await self?.prototypeController.startWithPermissionRequest()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }
        prototypeController.stop()
    }

    private func configureController() {
        prototypeController.onSnapshotChange = { [weak self] snapshot in
            self?.applySnapshot(snapshot)
        }
        prototypeController.onValidationReport = { [weak self] report in
            self?.reportWindowController.show(report: report)
        }
        reportWindowController.onRequestRecalibration = { [weak self] in
            self?.prototypeController.startCalibration()
        }
        applySnapshot(prototypeController.snapshot)
    }

    private func observeDisplayChanges() {
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.prototypeController.handleDisplayConfigurationChanged()
            }
        }
    }

    private func setupStatusMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "ここかも"

        let menu = NSMenu()
        menu.autoenablesItems = false

        let cameraStatus = NSMenuItem(title: "カメラ: 待機中", action: nil, keyEquivalent: "")
        cameraStatus.isEnabled = false
        menu.addItem(cameraStatus)
        cameraStatusMenuItem = cameraStatus

        let modelStatus = NSMenuItem(title: "キャリブレーション: 未実施", action: nil, keyEquivalent: "")
        modelStatus.isEnabled = false
        menu.addItem(modelStatus)
        modelStatusMenuItem = modelStatus

        let hotkeyStatus = NSMenuItem(title: "ホットキー: 待機中", action: nil, keyEquivalent: "")
        hotkeyStatus.isEnabled = false
        menu.addItem(hotkeyStatus)
        hotkeyStatusMenuItem = hotkeyStatus

        let detailStatus = NSMenuItem(title: "状態: 待機中", action: nil, keyEquivalent: "")
        detailStatus.isEnabled = false
        menu.addItem(detailStatus)
        detailStatusMenuItem = detailStatus

        menu.addItem(.separator())

        let retryHotkey = NSMenuItem(
            title: "ホットキー監視を再開",
            action: #selector(retryHotkeyMonitoring),
            keyEquivalent: ""
        )
        retryHotkey.target = self
        menu.addItem(retryHotkey)
        retryHotkeyMenuItem = retryHotkey

        let pauseResume = NSMenuItem(
            title: "カメラを一時停止",
            action: #selector(togglePause),
            keyEquivalent: "p"
        )
        pauseResume.target = self
        menu.addItem(pauseResume)
        pauseResumeMenuItem = pauseResume

        menu.addItem(.separator())

        let calibrate = NSMenuItem(
            title: "合わせ直し（9点キャリブレーション）",
            action: #selector(toggleCalibration),
            keyEquivalent: "c"
        )
        calibrate.target = self
        menu.addItem(calibrate)
        calibrateMenuItem = calibrate

        let validate = NSMenuItem(
            title: "ズレ測定を実行",
            action: #selector(toggleValidation),
            keyEquivalent: "v"
        )
        validate.target = self
        menu.addItem(validate)
        validateMenuItem = validate

        let showReport = NSMenuItem(
            title: "測定レポートを表示",
            action: #selector(showLastReport),
            keyEquivalent: ""
        )
        showReport.target = self
        menu.addItem(showReport)
        showReportMenuItem = showReport

        let exportJSON = NSMenuItem(
            title: "測定結果を JSON で書き出す…",
            action: #selector(exportLastReportJSON),
            keyEquivalent: ""
        )
        exportJSON.target = self
        menu.addItem(exportJSON)
        exportJSONMenuItem = exportJSON

        let exportCSV = NSMenuItem(
            title: "測定結果を CSV で書き出す…",
            action: #selector(exportLastReportCSV),
            keyEquivalent: ""
        )
        exportCSV.target = self
        menu.addItem(exportCSV)
        exportCSVMenuItem = exportCSV

        menu.addItem(.separator())

        let overlayToggle = NSMenuItem(
            title: "オーバーレイ表示",
            action: #selector(toggleOverlay),
            keyEquivalent: "o"
        )
        overlayToggle.target = self
        menu.addItem(overlayToggle)
        overlayToggleMenuItem = overlayToggle

        let headAndPupil = NSMenuItem(
            title: "表示モード: 瞳補正あり",
            action: #selector(selectHeadAndPupilMode),
            keyEquivalent: ""
        )
        headAndPupil.target = self
        menu.addItem(headAndPupil)
        headAndPupilModeMenuItem = headAndPupil

        let headOnly = NSMenuItem(
            title: "表示モード: 頭のみ",
            action: #selector(selectHeadOnlyMode),
            keyEquivalent: ""
        )
        headOnly.target = self
        menu.addItem(headOnly)
        headOnlyModeMenuItem = headOnly

        menu.addItem(.separator())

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

    private func applySnapshot(_ snapshot: PrototypeStatusSnapshot) {
        updateStatusBarButton(for: snapshot)

        cameraStatusMenuItem?.title = snapshot.cameraStatusTitle
        modelStatusMenuItem?.title = snapshot.modelStatusTitle
        hotkeyStatusMenuItem?.title = snapshot.candidateInputStatusTitle
        detailStatusMenuItem?.title = "状態: \(snapshot.statusMessage)"

        retryHotkeyMenuItem?.isHidden = !snapshot.canRetryCandidateInput
        retryHotkeyMenuItem?.isEnabled = snapshot.canRetryCandidateInput

        pauseResumeMenuItem?.title = snapshot.pauseResumeTitle
        pauseResumeMenuItem?.isEnabled = snapshot.activity == .idle

        calibrateMenuItem?.title = snapshot.activity == .calibrating
            ? "キャリブレーションをキャンセル"
            : "合わせ直し（9点キャリブレーション）"
        calibrateMenuItem?.isEnabled = snapshot.activity != .validating

        validateMenuItem?.title = snapshot.activity == .validating
            ? "ズレ測定をキャンセル"
            : "ズレ測定を実行"
        validateMenuItem?.isEnabled = snapshot.activity == .validating
            || (snapshot.activity == .idle && snapshot.canStartValidation)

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

    private func updateStatusBarButton(for snapshot: PrototypeStatusSnapshot) {
        guard let button = statusItem?.button else { return }
        switch snapshot.pipelineState {
        case .running:
            button.title = snapshot.isOverlayEnabled ? "● ここかも" : "○ ここかも"
            button.toolTip = snapshot.cameraStatusTitle
        case .pausedByUser:
            button.title = "⏸ ここかも"
            button.toolTip = snapshot.cameraStatusTitle
        case .suspended, .stopped:
            button.title = "ここかも"
            button.toolTip = snapshot.cameraStatusTitle
        case .unauthorized, .noCamera, .failed:
            button.title = "⚠ ここかも"
            button.toolTip = snapshot.cameraStatusTitle
        }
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
