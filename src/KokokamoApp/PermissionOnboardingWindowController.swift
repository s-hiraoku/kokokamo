import AppKit
import KokokamoCore

/// 初回起動時およびメニューバーから開く権限オンボーディングウィンドウ。
/// カメラ・アクセシビリティ（および OS 要求時の入力監視）の必要理由を 1 つずつ説明し、
/// 許可リクエストまたはシステム設定の該当ペインを開く導線を提供する。
@MainActor
final class PermissionOnboardingWindowController: NSObject, PermissionOnboardingPresenting, NSWindowDelegate {
    var onPrimaryAction: (() -> Void)?
    var onOpenSystemSettings: ((AppPermissionKind) -> Void)?
    var onRefreshPermissions: (() -> Void)?
    var onGoBack: (() -> Void)?
    var onDismissForLater: (() -> Void)?

    private(set) var isPresented: Bool = false

    private var window: NSWindow?
    private var stepBadgeLabel: NSTextField?
    private var titleLabel: NSTextField?
    private var explanationLabel: NSTextField?
    private var statusBox: NSBox?
    private var statusLabel: NSTextField?
    private var restartHintLabel: NSTextField?
    private var backButton: NSButton?
    private var openSettingsButton: NSButton?
    private var refreshButton: NSButton?
    private var laterButton: NSButton?
    private var primaryButton: NSButton?

    private var currentPresentation: OnboardingStepPresentation?

    func present(flow: PermissionOnboardingFlow) {
        ensureWindow()
        update(flow: flow)
        isPresented = true
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func update(flow: PermissionOnboardingFlow) {
        let presentation = flow.presentation
        currentPresentation = presentation

        stepBadgeLabel?.stringValue = presentation.step == .completed
            ? "セットアップ完了"
            : "ステップ \(presentation.stepNumber) / \(presentation.totalSteps)"
        titleLabel?.stringValue = presentation.title
        explanationLabel?.stringValue = presentation.explanation
        statusLabel?.stringValue = presentation.statusText

        if presentation.isCurrentPermissionGranted {
            statusBox?.fillColor = NSColor.systemGreen.withAlphaComponent(0.14)
            statusBox?.borderColor = NSColor.systemGreen.withAlphaComponent(0.45)
        } else {
            statusBox?.fillColor = NSColor.systemOrange.withAlphaComponent(0.14)
            statusBox?.borderColor = NSColor.systemOrange.withAlphaComponent(0.45)
        }

        if let hint = presentation.restartHint {
            restartHintLabel?.stringValue = hint
            restartHintLabel?.isHidden = false
        } else {
            restartHintLabel?.stringValue = ""
            restartHintLabel?.isHidden = true
        }

        primaryButton?.title = presentation.primaryButtonTitle
        backButton?.isHidden = !presentation.canGoBack

        let hasSettingsShortcut = presentation.systemSettingsPermission != nil
        openSettingsButton?.isHidden = !hasSettingsShortcut
        if let kind = presentation.systemSettingsPermission {
            openSettingsButton?.title = "システム設定（\(kind.displayName)）を開く"
        }

        refreshButton?.isHidden = presentation.step == .completed
        laterButton?.isHidden = presentation.step == .completed
    }

    func dismiss() {
        isPresented = false
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if isPresented {
            isPresented = false
            onDismissForLater?()
        }
    }

    // MARK: - Private UI

    private func ensureWindow() {
        guard window == nil else { return }

        let contentRect = NSRect(x: 0, y: 0, width: 540, height: 340)
        let win = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "ここかも — 必要な権限の案内"
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()

        let root = NSView(frame: contentRect)
        root.translatesAutoresizingMaskIntoConstraints = false
        win.contentView = root

        let stepBadge = NSTextField(labelWithString: "")
        stepBadge.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        stepBadge.textColor = .secondaryLabelColor
        stepBadge.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "")
        title.font = NSFont.systemFont(ofSize: 20, weight: .bold)
        title.translatesAutoresizingMaskIntoConstraints = false

        let explanation = NSTextField(wrappingLabelWithString: "")
        explanation.font = NSFont.systemFont(ofSize: 13)
        explanation.translatesAutoresizingMaskIntoConstraints = false

        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 8
        box.borderWidth = 1
        box.translatesAutoresizingMaskIntoConstraints = false

        let status = NSTextField(wrappingLabelWithString: "")
        status.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        status.translatesAutoresizingMaskIntoConstraints = false
        box.contentView?.addSubview(status)

        let restartHint = NSTextField(wrappingLabelWithString: "")
        restartHint.font = NSFont.systemFont(ofSize: 11)
        restartHint.textColor = .secondaryLabelColor
        restartHint.isHidden = true
        restartHint.translatesAutoresizingMaskIntoConstraints = false

        let settingsBtn = NSButton(
            title: "システム設定を開く",
            target: self,
            action: #selector(openSystemSettingsClicked)
        )
        let refreshBtn = NSButton(
            title: "状態を再確認",
            target: self,
            action: #selector(refreshClicked)
        )

        let helperStack = NSStackView(views: [settingsBtn, refreshBtn])
        helperStack.orientation = .horizontal
        helperStack.spacing = 8
        helperStack.translatesAutoresizingMaskIntoConstraints = false

        let backBtn = NSButton(
            title: "戻る",
            target: self,
            action: #selector(backClicked)
        )
        let laterBtn = NSButton(
            title: "あとで設定する",
            target: self,
            action: #selector(laterClicked)
        )
        laterBtn.keyEquivalent = "\u{1b}"

        let primaryBtn = NSButton(
            title: "次へ",
            target: self,
            action: #selector(primaryClicked)
        )
        primaryBtn.bezelStyle = .rounded
        primaryBtn.keyEquivalent = "\r"

        let footerStack = NSStackView(views: [backBtn, NSView(), laterBtn, primaryBtn])
        footerStack.orientation = .horizontal
        footerStack.spacing = 8
        footerStack.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(stepBadge)
        root.addSubview(title)
        root.addSubview(explanation)
        root.addSubview(box)
        root.addSubview(restartHint)
        root.addSubview(helperStack)
        root.addSubview(footerStack)

        if let boxContent = box.contentView {
            NSLayoutConstraint.activate([
                status.leadingAnchor.constraint(equalTo: boxContent.leadingAnchor, constant: 12),
                status.trailingAnchor.constraint(equalTo: boxContent.trailingAnchor, constant: -12),
                status.topAnchor.constraint(equalTo: boxContent.topAnchor, constant: 10),
                status.bottomAnchor.constraint(equalTo: boxContent.bottomAnchor, constant: -10),
            ])
        }

        NSLayoutConstraint.activate([
            stepBadge.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stepBadge.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),

            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            title.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            title.topAnchor.constraint(equalTo: stepBadge.bottomAnchor, constant: 6),

            explanation.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            explanation.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            explanation.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),

            box.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            box.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            box.topAnchor.constraint(equalTo: explanation.bottomAnchor, constant: 14),

            restartHint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            restartHint.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            restartHint.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 8),

            helperStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            helperStack.topAnchor.constraint(equalTo: restartHint.bottomAnchor, constant: 12),

            footerStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            footerStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            footerStack.topAnchor.constraint(greaterThanOrEqualTo: helperStack.bottomAnchor, constant: 16),
            footerStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
        ])

        self.window = win
        self.stepBadgeLabel = stepBadge
        self.titleLabel = title
        self.explanationLabel = explanation
        self.statusBox = box
        self.statusLabel = status
        self.restartHintLabel = restartHint
        self.backButton = backBtn
        self.openSettingsButton = settingsBtn
        self.refreshButton = refreshBtn
        self.laterButton = laterBtn
        self.primaryButton = primaryBtn
    }

    @objc private func primaryClicked() {
        onPrimaryAction?()
    }

    @objc private func openSystemSettingsClicked() {
        guard let permission = currentPresentation?.systemSettingsPermission else { return }
        onOpenSystemSettings?(permission)
    }

    @objc private func refreshClicked() {
        onRefreshPermissions?()
    }

    @objc private func backClicked() {
        onGoBack?()
    }

    @objc private func laterClicked() {
        onDismissForLater?()
    }
}
