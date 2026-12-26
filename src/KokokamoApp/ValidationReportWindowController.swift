import AppKit
import KokokamoCore
import UniformTypeIdentifiers

/// 検証点ズレ測定の結果（頭のみ vs 瞳補正あり・合否判定・Vision 診断）を表示し、
/// JSON / CSV 書き出しやキャリブレーションやり直しを促すレポートウィンドウ。
@MainActor
final class ValidationReportWindowController: NSObject {
    var onRequestRecalibration: (() -> Void)?

    private var window: NSWindow?
    private var bannerLabel: NSTextField?
    private var bannerBox: NSBox?
    private var textView: NSTextView?
    private var recalibrateButton: NSButton?
    private var currentReport: GazeValidationReport?

    func show(report: GazeValidationReport) {
        currentReport = report
        ensureWindow()
        updateContent(with: report)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func exportJSON(report: GazeValidationReport) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = Self.defaultFilename(for: report, extension: "json")
        panel.title = "検証レポートを JSON で書き出す"
        panel.message = "数値サマリーのみ出力されます（顔画像・生特徴量は含まれません）。"
        NSApp.activate(ignoringOtherApps: true)

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ValidationReportExporter.writeJSON(report, to: url)
        } catch {
            presentExportError(error)
        }
    }

    func exportCSV(report: GazeValidationReport) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = Self.defaultFilename(for: report, extension: "csv")
        panel.title = "検証レポートを CSV で書き出す"
        panel.message = "数値サマリーのみ出力されます（顔画像・生特徴量は含まれません）。"
        NSApp.activate(ignoringOtherApps: true)

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ValidationReportExporter.writeCSV(report, to: url)
        } catch {
            presentExportError(error)
        }
    }

    // MARK: - Private UI

    private func ensureWindow() {
        guard window == nil else { return }

        let contentRect = NSRect(x: 0, y: 0, width: 660, height: 500)
        let win = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "ここかも — 検証点ズレ測定レポート"
        win.minSize = NSSize(width: 540, height: 380)
        win.isReleasedWhenClosed = false
        win.center()

        let root = NSView(frame: contentRect)
        root.translatesAutoresizingMaskIntoConstraints = false
        win.contentView = root

        let banner = NSBox()
        banner.boxType = .custom
        banner.cornerRadius = 8
        banner.borderWidth = 1
        banner.translatesAutoresizingMaskIntoConstraints = false

        let bannerText = NSTextField(wrappingLabelWithString: "")
        bannerText.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        bannerText.translatesAutoresizingMaskIntoConstraints = false
        banner.contentView?.addSubview(bannerText)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let tv = NSTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.textContainerInset = NSSize(width: 10, height: 10)
        tv.autoresizingMask = [.width]
        scrollView.documentView = tv

        let recalibrateBtn = NSButton(
            title: "合わせ直しを実行",
            target: self,
            action: #selector(recalibrateClicked)
        )
        let jsonBtn = NSButton(
            title: "JSON で書き出す…",
            target: self,
            action: #selector(exportJSONClicked)
        )
        let csvBtn = NSButton(
            title: "CSV で書き出す…",
            target: self,
            action: #selector(exportCSVClicked)
        )
        let copyBtn = NSButton(
            title: "コピー",
            target: self,
            action: #selector(copyClicked)
        )
        let closeBtn = NSButton(
            title: "閉じる",
            target: self,
            action: #selector(closeClicked)
        )
        closeBtn.keyEquivalent = "\u{1b}"

        let buttonStack = NSStackView(views: [recalibrateBtn, jsonBtn, csvBtn, copyBtn, closeBtn])
        buttonStack.orientation = .horizontal
        buttonStack.spacing = 8
        buttonStack.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(banner)
        root.addSubview(scrollView)
        root.addSubview(buttonStack)

        if let bannerContent = banner.contentView {
            NSLayoutConstraint.activate([
                bannerText.leadingAnchor.constraint(equalTo: bannerContent.leadingAnchor, constant: 12),
                bannerText.trailingAnchor.constraint(equalTo: bannerContent.trailingAnchor, constant: -12),
                bannerText.topAnchor.constraint(equalTo: bannerContent.topAnchor, constant: 10),
                bannerText.bottomAnchor.constraint(equalTo: bannerContent.bottomAnchor, constant: -10),
            ])
        }

        NSLayoutConstraint.activate([
            banner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            banner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            banner.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),

            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            scrollView.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: 12),
            scrollView.bottomAnchor.constraint(equalTo: buttonStack.topAnchor, constant: -12),

            buttonStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            buttonStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])

        self.window = win
        self.bannerBox = banner
        self.bannerLabel = bannerText
        self.textView = tv
        self.recalibrateButton = recalibrateBtn
    }

    private func updateContent(with report: GazeValidationReport) {
        if report.recommendedRecalibration {
            bannerBox?.fillColor = NSColor.systemOrange.withAlphaComponent(0.16)
            bannerBox?.borderColor = NSColor.systemOrange.withAlphaComponent(0.5)
            bannerLabel?.textColor = NSColor.labelColor
            bannerLabel?.stringValue = "ズレが継続判断目安を超えています。姿勢・カメラ位置を確認のうえ「合わせ直しを実行」してください。"
            recalibrateButton?.keyEquivalent = "\r"
        } else {
            bannerBox?.fillColor = NSColor.systemGreen.withAlphaComponent(0.14)
            bannerBox?.borderColor = NSColor.systemGreen.withAlphaComponent(0.45)
            bannerLabel?.textColor = NSColor.labelColor
            let modeLabel = report.preferredMode == .headAndPupil ? "瞳補正あり" : "頭のみ"
            bannerLabel?.stringValue = "継続判断目安を満たしています（推奨モード: \(modeLabel)）。測定結果はメタデータへ保存されました。"
            recalibrateButton?.keyEquivalent = ""
        }

        textView?.string = ValidationReportExporter.formattedSummaryText(report)
    }

    @objc private func recalibrateClicked() {
        window?.orderOut(nil)
        onRequestRecalibration?()
    }

    @objc private func exportJSONClicked() {
        guard let report = currentReport else { return }
        exportJSON(report: report)
    }

    @objc private func exportCSVClicked() {
        guard let report = currentReport else { return }
        exportCSV(report: report)
    }

    @objc private func copyClicked() {
        guard let report = currentReport else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(ValidationReportExporter.formattedSummaryText(report), forType: .string)
    }

    @objc private func closeClicked() {
        window?.orderOut(nil)
    }

    private func presentExportError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "レポートの書き出しに失敗しました"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    private static func defaultFilename(for report: GazeValidationReport, extension ext: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "kokokamo-validation-\(formatter.string(from: report.measuredAt)).\(ext)"
    }
}
