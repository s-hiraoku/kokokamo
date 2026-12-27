import AppKit
import KokokamoCore

/// 権限未許可の状態でも常に開ける設定ウィンドウ。
/// 現在の権限状態と許可先ショートカットを表示し、各種詳細設定コントロール（次 Issue で実装予定）の受け皿を提供する。
@MainActor
final class SettingsWindowController: NSObject, SettingsWindowPresenting, NSWindowDelegate {
    var onOpenSystemSettings: ((AppPermissionKind) -> Void)?
    var onOpenOnboarding: (() -> Void)?
    var onRefreshPermissions: (() -> Void)?

    private(set) var isPresented: Bool = false

    private var window: NSWindow?
    private var cameraStatusLabel: NSTextField?
    private var accessibilityStatusLabel: NSTextField?
    private var inputMonitoringRow: NSView?
    private var inputMonitoringStatusLabel: NSTextField?
    private var restartHintLabel: NSTextField?

    func present(snapshot: PrototypeStatusSnapshot) {
        ensureWindow()
        update(snapshot: snapshot)
        isPresented = true
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func update(snapshot: PrototypeStatusSnapshot) {
        let perm = snapshot.permissionSnapshot
        cameraStatusLabel?.stringValue = perm.isCameraAuthorized
            ? "許可済み ✓"
            : Self.cameraStatusDescription(perm.camera)
        accessibilityStatusLabel?.stringValue = perm.isAccessibilityTrusted
            ? "許可済み ✓"
            : "未許可"

        inputMonitoringRow?.isHidden = !perm.isInputMonitoringRequired
        inputMonitoringStatusLabel?.stringValue = perm.isInputMonitoringGranted
            ? "許可済み ✓"
            : "未許可（この macOS 環境で必要）"

        if let hint = snapshot.permissionState.restartGuidanceMessage {
            restartHintLabel?.stringValue = hint
            restartHintLabel?.isHidden = false
        } else {
            restartHintLabel?.stringValue = ""
            restartHintLabel?.isHidden = true
        }
    }

    func dismiss() {
        isPresented = false
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        isPresented = false
    }

    // MARK: - Private UI

    private func ensureWindow() {
        guard window == nil else { return }

        let contentRect = NSRect(x: 0, y: 0, width: 520, height: 390)
        let win = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "ここかも — 設定"
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()

        let root = NSView(frame: contentRect)
        root.translatesAutoresizingMaskIntoConstraints = false
        win.contentView = root

        let permissionHeader = NSTextField(labelWithString: "権限の状態")
        permissionHeader.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        permissionHeader.translatesAutoresizingMaskIntoConstraints = false

        let (cameraRow, cameraStatus) = makePermissionRow(
            title: "カメラ",
            action: #selector(openCameraSettings)
        )
        let (axRow, axStatus) = makePermissionRow(
            title: "アクセシビリティ",
            action: #selector(openAccessibilitySettings)
        )
        let (inputRow, inputStatus) = makePermissionRow(
            title: "入力監視（必要時のみ）",
            action: #selector(openInputMonitoringSettings)
        )
        inputRow.isHidden = true

        let restartHint = NSTextField(wrappingLabelWithString: "")
        restartHint.font = NSFont.systemFont(ofSize: 11)
        restartHint.textColor = .secondaryLabelColor
        restartHint.isHidden = true
        restartHint.translatesAutoresizingMaskIntoConstraints = false

        let onboardingButton = NSButton(
            title: "権限の案内を開く…",
            target: self,
            action: #selector(openOnboardingClicked)
        )
        let refreshButton = NSButton(
            title: "権限を再確認",
            target: self,
            action: #selector(refreshClicked)
        )
        let permissionActions = NSStackView(views: [onboardingButton, refreshButton])
        permissionActions.orientation = .horizontal
        permissionActions.spacing = 8

        let permissionStack = NSStackView(views: [
            permissionHeader,
            cameraRow,
            axRow,
            inputRow,
            restartHint,
            permissionActions,
        ])
        permissionStack.orientation = .vertical
        permissionStack.alignment = .leading
        permissionStack.spacing = 10
        permissionStack.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let upcomingHeader = NSTextField(labelWithString: "動作設定")
        upcomingHeader.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        upcomingHeader.translatesAutoresizingMaskIntoConstraints = false

        let upcomingDescription = NSTextField(
            wrappingLabelWithString: "ホットキー変更、カメラ選択、候補の表示上限・検索範囲、ラベル文字、保存済みキャリブレーション削除、ログイン時起動の設定コントロールは次のアップデートで追加予定です。"
        )
        upcomingDescription.font = NSFont.systemFont(ofSize: 12)
        upcomingDescription.textColor = .secondaryLabelColor
        upcomingDescription.translatesAutoresizingMaskIntoConstraints = false

        let closeButton = NSButton(
            title: "閉じる",
            target: self,
            action: #selector(closeClicked)
        )
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(permissionStack)
        root.addSubview(separator)
        root.addSubview(upcomingHeader)
        root.addSubview(upcomingDescription)
        root.addSubview(closeButton)

        NSLayoutConstraint.activate([
            permissionStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            permissionStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            permissionStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),

            cameraRow.widthAnchor.constraint(equalTo: permissionStack.widthAnchor),
            axRow.widthAnchor.constraint(equalTo: permissionStack.widthAnchor),
            inputRow.widthAnchor.constraint(equalTo: permissionStack.widthAnchor),

            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            separator.topAnchor.constraint(equalTo: permissionStack.bottomAnchor, constant: 18),

            upcomingHeader.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            upcomingHeader.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 14),

            upcomingDescription.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            upcomingDescription.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            upcomingDescription.topAnchor.constraint(equalTo: upcomingHeader.bottomAnchor, constant: 8),

            closeButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            closeButton.topAnchor.constraint(greaterThanOrEqualTo: upcomingDescription.bottomAnchor, constant: 16),
            closeButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])

        self.window = win
        self.cameraStatusLabel = cameraStatus
        self.accessibilityStatusLabel = axStatus
        self.inputMonitoringRow = inputRow
        self.inputMonitoringStatusLabel = inputStatus
        self.restartHintLabel = restartHint
    }

    private func makePermissionRow(
        title: String,
        action: Selector
    ) -> (NSView, NSTextField) {
        let nameLabel = NSTextField(labelWithString: title)
        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)

        let statusLabel = NSTextField(labelWithString: "確認中")
        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor

        let openButton = NSButton(
            title: "システム設定を開く",
            target: self,
            action: action
        )
        openButton.controlSize = .small

        let row = NSStackView(views: [nameLabel, statusLabel, NSView(), openButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        return (row, statusLabel)
    }

    private static func cameraStatusDescription(_ status: CameraAuthorizationStatus) -> String {
        switch status {
        case .authorized:
            return "許可済み ✓"
        case .notDetermined:
            return "未設定"
        case .denied:
            return "未許可"
        case .restricted:
            return "制限中"
        }
    }

    @objc private func openCameraSettings() {
        onOpenSystemSettings?(.camera)
    }

    @objc private func openAccessibilitySettings() {
        onOpenSystemSettings?(.accessibility)
    }

    @objc private func openInputMonitoringSettings() {
        onOpenSystemSettings?(.inputMonitoring)
    }

    @objc private func openOnboardingClicked() {
        onOpenOnboarding?()
    }

    @objc private func refreshClicked() {
        onRefreshPermissions?()
    }

    @objc private func closeClicked() {
        dismiss()
    }
}
