import AppKit
import Foundation

/// キャリブレーション用オーバーレイ UI の抽象インターフェース。テストではモックに差し替える。
@MainActor
public protocol CalibrationOverlayPresenting: AnyObject {
    var onManualConfirm: (() -> Void)? { get set }
    var onCancel: (() -> Void)? { get set }

    func present(displays: [DisplayInfo])
    func render(state: CalibrationSessionState)
    func dismiss()
}

/// 全画面注視点オーバーレイの用途（キャリブレーション / 検証点ズレ測定）。
public enum CalibrationOverlayPurpose: String, Hashable, Sendable {
    case calibration
    case validation
}

/// オーバーレイ描画の座標変換・HUD 配置を計算する純粋ロジック。
public enum CalibrationOverlayLayout {
    /// 仮想キーコード（物理キー基準、IME 非依存）。
    public static let spaceKeyCode: UInt16 = 49
    public static let escapeKeyCode: UInt16 = 53

    /// Quartz グローバル座標の点を、指定ディスプレイの左上原点ローカル座標（flipped NSView 座標）へ変換する。
    public static func localPoint(
        for target: QuartzPoint,
        in display: DisplayInfo
    ) -> CGPoint {
        CGPoint(
            x: target.x - display.frame.x,
            y: target.y - display.frame.y
        )
    }

    /// ターゲットが下段にある場合は HUD を上側に配置し、注視点と案内カードが重ならないようにする。
    public static func shouldPlaceHUDAtTop(for target: CalibrationTargetPoint) -> Bool {
        target.gridPosition.row >= 2
    }

    /// 進捗テキスト（何画面目の何点目か）を生成する。
    public static func progressTitle(
        for target: CalibrationTargetPoint,
        purpose: CalibrationOverlayPurpose = .calibration
    ) -> String {
        let base = "画面 \(target.displayNumber) / \(target.displayCount) ・ 点 \(target.pointNumberInDisplay) / \(target.pointsPerDisplay)"
        switch purpose {
        case .calibration:
            return base
        case .validation:
            return "ズレ測定 ・ \(base)"
        }
    }

    /// 非対象ディスプレイに表示する案内文言を生成する。
    public static func inactiveDisplayMessage(
        for target: CalibrationTargetPoint,
        purpose: CalibrationOverlayPurpose = .calibration
    ) -> String {
        switch purpose {
        case .calibration:
            return "画面 \(target.displayNumber) / \(target.displayCount) でキャリブレーション中（Esc でキャンセル）"
        case .validation:
            return "画面 \(target.displayNumber) / \(target.displayCount) で検証点ズレ測定中（Esc でキャンセル）"
        }
    }

    /// 収集フェーズに対応するガイド文言を生成する。
    public static func statusMessage(for phase: CalibrationPointPhase) -> String {
        switch phase {
        case .waitingSaccade:
            return "点を見つめてください…"
        case let .collecting(collectedFrames, requiredFrames, isFaceDetected, isBlinking):
            if !isFaceDetected {
                return "顔が検出されません（カメラの位置を確認してください）"
            }
            if isBlinking {
                return "まばたき検出中… そのまま点を見つめてください"
            }
            return "計測中 (\(collectedFrames)/\(requiredFrames))… 動かずに見つめてください"
        }
    }

    /// フェーズの進捗率（0.0...1.0）を返す。
    public static func phaseProgress(for phase: CalibrationPointPhase) -> Double {
        switch phase {
        case .waitingSaccade(let progress):
            return min(max(progress, 0), 1)
        case let .collecting(collectedFrames, requiredFrames, _, _):
            guard requiredFrames > 0 else { return 0 }
            return min(max(Double(collectedFrames) / Double(requiredFrames), 0), 1)
        }
    }
}

/// マルチディスプレイ全画面を覆う AppKit オーバーレイウィンドウ管理コントローラ。
@MainActor
public final class CalibrationOverlayWindowController: CalibrationOverlayPresenting {
    public let purpose: CalibrationOverlayPurpose
    public var onManualConfirm: (() -> Void)?
    public var onCancel: (() -> Void)?

    private var windows: [CalibrationOverlayWindow] = []
    private var viewsByDisplayUUID: [String: CalibrationOverlayView] = [:]
    private var orderedDisplayUUIDs: [String] = []
    private var windowsByDisplayUUID: [String: CalibrationOverlayWindow] = [:]
    private var localKeyMonitor: Any?

    public init(purpose: CalibrationOverlayPurpose = .calibration) {
        self.purpose = purpose
    }

    public func present(displays: [DisplayInfo]) {
        dismiss()

        let validDisplays = CalibrationPointGenerator.orderedDisplays(from: displays)
        guard !validDisplays.isEmpty,
              let converter = CoordinateConverter(displays: validDisplays)
                ?? validDisplays.first.map({ CoordinateConverter(mainDisplayHeight: $0.frame.height) }) else {
            return
        }

        for display in validDisplays {
            let appKitRect = converter.appKit(from: display.frame)
            let frame = NSRect(
                x: appKitRect.x,
                y: appKitRect.y,
                width: appKitRect.width,
                height: appKitRect.height
            )
            let window = CalibrationOverlayWindow(contentRect: frame)
            window.onManualConfirm = { [weak self] in
                self?.onManualConfirm?()
            }
            window.onCancel = { [weak self] in
                self?.onCancel?()
            }

            let view = CalibrationOverlayView(
                frame: NSRect(origin: .zero, size: frame.size),
                display: display,
                purpose: purpose
            )
            window.contentView = view
            window.setFrame(frame, display: true)
            window.orderFrontRegardless()

            let key = display.uuid.uppercased()
            windows.append(window)
            orderedDisplayUUIDs.append(key)
            viewsByDisplayUUID[key] = view
            windowsByDisplayUUID[key] = window
        }

        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKeyAndOrderFront(nil)
        installKeyMonitor()
    }

    public func render(state: CalibrationSessionState) {
        if case .active(let target, _) = state {
            let targetKey = target.displayUUID.uppercased()
            if let targetWindow = windowsByDisplayUUID[targetKey], !targetWindow.isKeyWindow {
                targetWindow.makeKeyAndOrderFront(nil)
            }
        }

        for uuid in orderedDisplayUUIDs {
            viewsByDisplayUUID[uuid]?.update(state: state)
        }
    }

    public func dismiss() {
        removeKeyMonitor()
        for window in windows {
            window.onManualConfirm = nil
            window.onCancel = nil
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
        viewsByDisplayUUID.removeAll()
        orderedDisplayUUIDs.removeAll()
        windowsByDisplayUUID.removeAll()
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option])
            guard modifiers.isEmpty else { return event }
            if event.keyCode == CalibrationOverlayLayout.escapeKeyCode {
                if !event.isARepeat {
                    self.onCancel?()
                }
                return nil
            }
            if event.keyCode == CalibrationOverlayLayout.spaceKeyCode {
                if !event.isARepeat {
                    self.onManualConfirm?()
                }
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }
}

/// メニューバーや Dock の上まで全画面を覆い、キーボード操作（Space / Esc）を受け付けるボーダーレスウィンドウ。
private final class CalibrationOverlayWindow: NSWindow {
    var onManualConfirm: (() -> Void)?
    var onCancel: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        ignoresMouseEvents = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // メニューバー領域へ押し下げられるのを防ぎ、Quartz 座標と 1:1 に一致させる。
        frameRect
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == CalibrationOverlayLayout.escapeKeyCode {
            if !event.isARepeat {
                onCancel?()
            }
            return
        }
        if event.keyCode == CalibrationOverlayLayout.spaceKeyCode {
            if !event.isARepeat {
                onManualConfirm?()
            }
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// 1 台のディスプレイに対する半透明暗転オーバーレイと注視点・進捗インジケータを描画するビュー。
private final class CalibrationOverlayView: NSView {
    private let display: DisplayInfo
    private let purpose: CalibrationOverlayPurpose
    private var sessionState: CalibrationSessionState = .idle

    init(frame frameRect: NSRect, display: DisplayInfo, purpose: CalibrationOverlayPurpose) {
        self.display = display
        self.purpose = purpose
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Quartz 座標系（左上原点・Y 軸下向き）と一致させるため flipped 座標を使う。
    override var isFlipped: Bool { true }

    func update(state: CalibrationSessionState) {
        sessionState = state
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // 全ディスプレイ共通の半透明暗転背景。
        NSColor(calibratedWhite: 0.04, alpha: 0.80).setFill()
        bounds.fill()

        guard case .active(let target, let phase) = sessionState else {
            return
        }

        let isTargetDisplay = target.displayUUID.uppercased() == display.uuid.uppercased()
        if isTargetDisplay {
            drawTarget(target: target, phase: phase)
            drawActiveHUD(target: target, phase: phase)
        } else {
            drawInactiveDisplayNotice(target: target)
        }
    }

    private func drawTarget(target: CalibrationTargetPoint, phase: CalibrationPointPhase) {
        let center = CalibrationOverlayLayout.localPoint(for: target.point, in: display)
        let progress = CalibrationOverlayLayout.phaseProgress(for: phase)

        // 外側の薄いハロー
        let haloRadius: CGFloat = 34
        let haloPath = NSBezierPath(
            ovalIn: NSRect(
                x: center.x - haloRadius,
                y: center.y - haloRadius,
                width: haloRadius * 2,
                height: haloRadius * 2
            )
        )
        NSColor.white.withAlphaComponent(0.14).setFill()
        haloPath.fill()

        // 進捗リングのトラック
        let ringRadius: CGFloat = 24
        let trackPath = NSBezierPath(
            ovalIn: NSRect(
                x: center.x - ringRadius,
                y: center.y - ringRadius,
                width: ringRadius * 2,
                height: ringRadius * 2
            )
        )
        trackPath.lineWidth = 4.5
        NSColor.white.withAlphaComponent(0.28).setStroke()
        trackPath.stroke()

        // フェーズ別の進捗アーク（12 時位置から時計回り）
        let ringColor: NSColor
        switch phase {
        case .waitingSaccade:
            ringColor = NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.24, alpha: 0.95)
        case let .collecting(_, _, isFaceDetected, isBlinking):
            if !isFaceDetected {
                ringColor = NSColor(calibratedRed: 1.0, green: 0.36, blue: 0.32, alpha: 0.95)
            } else if isBlinking {
                ringColor = NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.20, alpha: 0.95)
            } else {
                ringColor = NSColor(calibratedRed: 0.22, green: 0.88, blue: 0.76, alpha: 1.0)
            }
        }

        if progress > 0 {
            let arcPath = NSBezierPath()
            // isFlipped == true のため -90° が上（12 時）、角度増加が時計回り。
            let startAngle: CGFloat = -90
            let endAngle: CGFloat = startAngle + CGFloat(progress) * 360
            arcPath.appendArc(
                withCenter: center,
                radius: ringRadius,
                startAngle: startAngle,
                endAngle: endAngle,
                clockwise: false
            )
            arcPath.lineWidth = 5.0
            arcPath.lineCapStyle = .round
            ringColor.setStroke()
            arcPath.stroke()
        }

        // 高コントラストな中心ターゲット（白リング + 中心ドット）
        let outerDotRadius: CGFloat = 10
        let outerDotPath = NSBezierPath(
            ovalIn: NSRect(
                x: center.x - outerDotRadius,
                y: center.y - outerDotRadius,
                width: outerDotRadius * 2,
                height: outerDotRadius * 2
            )
        )
        NSColor.white.setFill()
        outerDotPath.fill()

        let innerDotRadius: CGFloat = 3.5
        let innerDotPath = NSBezierPath(
            ovalIn: NSRect(
                x: center.x - innerDotRadius,
                y: center.y - innerDotRadius,
                width: innerDotRadius * 2,
                height: innerDotRadius * 2
            )
        )
        NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.18, alpha: 1.0).setFill()
        innerDotPath.fill()
    }

    private func drawActiveHUD(target: CalibrationTargetPoint, phase: CalibrationPointPhase) {
        let cardWidth: CGFloat = min(460, bounds.width - 48)
        let cardHeight: CGFloat = 108
        let cardX = (bounds.width - cardWidth) / 2.0
        let cardY: CGFloat = CalibrationOverlayLayout.shouldPlaceHUDAtTop(for: target)
            ? 44
            : max(44, bounds.height - cardHeight - 44)
        let cardRect = NSRect(x: cardX, y: cardY, width: cardWidth, height: cardHeight)

        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 14, yRadius: 14)
        NSColor(calibratedWhite: 0.12, alpha: 0.88).setFill()
        cardPath.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        cardPath.lineWidth = 1.0
        cardPath.stroke()

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        let title = CalibrationOverlayLayout.progressTitle(for: target, purpose: purpose)
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph,
        ]
        NSAttributedString(string: title, attributes: titleAttributes)
            .draw(in: NSRect(x: cardRect.minX + 16, y: cardRect.minY + 12, width: cardRect.width - 32, height: 22))

        let status = CalibrationOverlayLayout.statusMessage(for: phase)
        let statusAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.88),
            .paragraphStyle: paragraph,
        ]
        NSAttributedString(string: status, attributes: statusAttributes)
            .draw(in: NSRect(x: cardRect.minX + 16, y: cardRect.minY + 38, width: cardRect.width - 32, height: 20))

        // 全体進捗バー
        let barWidth = cardRect.width - 64
        let barRect = NSRect(x: cardRect.minX + 32, y: cardRect.minY + 64, width: barWidth, height: 6)
        let barBackground = NSBezierPath(roundedRect: barRect, xRadius: 3, yRadius: 3)
        NSColor.white.withAlphaComponent(0.20).setFill()
        barBackground.fill()

        let overallFraction: CGFloat
        if target.totalPoints > 0 {
            let pointFraction = CalibrationOverlayLayout.phaseProgress(for: phase)
            let combined = (Double(target.overallIndex) + pointFraction * 0.99) / Double(target.totalPoints)
            overallFraction = CGFloat(min(max(combined, 0), 1))
        } else {
            overallFraction = 0
        }
        if overallFraction > 0 {
            let fillRect = NSRect(
                x: barRect.minX,
                y: barRect.minY,
                width: max(6, barRect.width * overallFraction),
                height: barRect.height
            )
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 3, yRadius: 3)
            NSColor(calibratedRed: 0.22, green: 0.88, blue: 0.76, alpha: 0.95).setFill()
            fillPath.fill()
        }

        let hint = "Space: 手動確定   ・   Esc: キャンセル"
        let hintAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.65),
            .paragraphStyle: paragraph,
        ]
        NSAttributedString(string: hint, attributes: hintAttributes)
            .draw(in: NSRect(x: cardRect.minX + 16, y: cardRect.minY + 80, width: cardRect.width - 32, height: 18))
    }

    private func drawInactiveDisplayNotice(target: CalibrationTargetPoint) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let text = CalibrationOverlayLayout.inactiveDisplayMessage(for: target, purpose: purpose)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.62),
            .paragraphStyle: paragraph,
        ]
        let rect = NSRect(
            x: 32,
            y: (bounds.height - 24) / 2.0,
            width: max(0, bounds.width - 64),
            height: 24
        )
        NSAttributedString(string: text, attributes: attributes).draw(in: rect)
    }
}
