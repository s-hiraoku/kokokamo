import AppKit
import KokokamoCore
import SwiftUI

/// メニューバー常駐アプリ（`LSUIElement`）から開く SwiftUI 設定ウィンドウコントローラ。
///
/// - 設定を開くとウィンドウを前面アクティブ表示し、閉じると再びバックグラウンド常駐へ戻す。
/// - 権限不足の状態でも常に開いて閲覧・変更できる。
/// - ホットキー記録中はローカルイベントモニタでキー押下・修飾キー変化を捕捉する。
@MainActor
final class SettingsWindowController: NSObject, SettingsWindowPresenting, NSWindowDelegate {
    var onOpenSystemSettings: ((AppPermissionKind) -> Void)? {
        didSet { viewModel.onOpenSystemSettings = onOpenSystemSettings }
    }
    var onOpenOnboarding: (() -> Void)? {
        didSet { viewModel.onOpenOnboarding = onOpenOnboarding }
    }
    var onRefreshPermissions: (() -> Void)? {
        didSet { viewModel.onRefreshPermissions = onRefreshPermissions }
    }

    let viewModel: SettingsViewModel
    private(set) var isPresented: Bool = false

    private var window: NSWindow?
    private var localKeyEventMonitor: Any?

    init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
        super.init()
    }

    func present(snapshot: PrototypeStatusSnapshot) {
        let wasPresented = isPresented
        ensureWindow()
        viewModel.syncFromController(snapshot: snapshot, resetDrafts: !wasPresented)
        viewModel.refreshExternalState()
        isPresented = true
        installLocalKeyMonitorIfNeeded()

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func update(snapshot: PrototypeStatusSnapshot) {
        viewModel.syncFromController(snapshot: snapshot, resetDrafts: false)
    }

    func handleApplicationDidBecomeActive() {
        guard isPresented else { return }
        viewModel.refreshExternalState()
    }

    func dismiss() {
        viewModel.cancelHotkeyRecording()
        removeLocalKeyMonitor()
        let wasPresented = isPresented
        isPresented = false
        window?.orderOut(nil)
        if wasPresented {
            returnToBackgroundResidencyIfAppropriate()
        }
    }

    /// 別ウィンドウ・別アプリへ移るとローカルモニタがキーを受け取れないため、記録を取り消して入力監視を再開する。
    func windowDidResignKey(_ notification: Notification) {
        viewModel.cancelHotkeyRecording()
    }

    func windowWillClose(_ notification: Notification) {
        viewModel.cancelHotkeyRecording()
        removeLocalKeyMonitor()
        let wasPresented = isPresented
        isPresented = false
        if wasPresented {
            returnToBackgroundResidencyIfAppropriate()
        }
    }

    // MARK: - Private Window & Event Monitoring

    private func ensureWindow() {
        guard window == nil else { return }

        let hostingController = NSHostingController(
            rootView: SettingsView(viewModel: viewModel) { [weak self] in
                self?.dismiss()
            }
        )

        let contentRect = NSRect(x: 0, y: 0, width: 660, height: 600)
        let win = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "ここかも — 設定"
        win.minSize = NSSize(width: 620, height: 520)
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentViewController = hostingController
        win.center()

        self.window = win
    }

    private func installLocalKeyMonitorIfNeeded() {
        guard localKeyEventMonitor == nil else { return }
        localKeyEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalKeyEvent(event)
        }
    }

    private func removeLocalKeyMonitor() {
        if let monitor = localKeyEventMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyEventMonitor = nil
        }
    }

    private func handleLocalKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard viewModel.isRecordingHotkey else { return event }

        let keyCode = PhysicalKeyCode(rawValue: event.keyCode)
        let modifiers = Self.modifierFlags(from: event)
        let deviceFlags: UInt64 = event.cgEvent.map { ModifierKey.extractDeviceFlags(from: $0.flags) } ?? 0

        switch event.type {
        case .keyDown:
            if event.isARepeat {
                return nil
            }
            let consumed = viewModel.handleRecordedKeyDown(keyCode: keyCode, modifiers: modifiers)
            return consumed ? nil : event
        case .flagsChanged:
            let consumed = viewModel.handleRecordedFlagsChanged(
                keyCode: keyCode,
                modifiers: modifiers,
                deviceFlags: deviceFlags
            )
            return consumed ? nil : event
        default:
            return event
        }
    }

    private static func modifierFlags(from event: NSEvent) -> ModifierFlags {
        if let cgFlags = event.cgEvent?.flags {
            return ModifierFlags(cgEventFlags: cgFlags)
        }
        var flags: ModifierFlags = []
        let nsFlags = event.modifierFlags
        if nsFlags.contains(.command) { flags.insert(.command) }
        if nsFlags.contains(.option) { flags.insert(.option) }
        if nsFlags.contains(.control) { flags.insert(.control) }
        if nsFlags.contains(.shift) { flags.insert(.shift) }
        if nsFlags.contains(.capsLock) { flags.insert(.capsLock) }
        if nsFlags.contains(.function) { flags.insert(.function) }
        return flags
    }

    /// 他に表示中の通常ウィンドウがなければアプリを非アクティブ化し、`LSUIElement` バックグラウンド常駐へ戻す。
    /// `NSApp.hide(nil)` は非アクティブオーバーレイパネルまで隠してしまうため使わない。
    private func returnToBackgroundResidencyIfAppropriate() {
        let hasOtherVisibleStandardWindow = NSApp.windows.contains { candidate in
            guard candidate !== window else { return false }
            guard candidate.isVisible else { return false }
            // 非アクティブオーバーレイパネルやステータスバー関連ウィンドウは除外する。
            if candidate is NSPanel { return false }
            return candidate.canBecomeKey
        }
        if !hasOtherVisibleStandardWindow {
            NSApp.deactivate()
        }
    }
}
