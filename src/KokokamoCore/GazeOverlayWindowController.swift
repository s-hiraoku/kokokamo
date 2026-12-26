import AppKit
import Foundation

/// リアルタイム視線点オーバーレイの描画状態。
public enum GazeOverlayState: Equatable, Sendable {
    /// オーバーレイ非表示（OFF・一時停止・キャリブレーション／検証点測定中など）。
    case hidden
    /// 顔検出中で視線座標をリアルタイム推定中。
    case tracking(point: QuartzPoint, guideRadius: Double, mode: GazeModelMode)
    /// 顔未検出（推定不能）。マーカーを非表示にし、状態バッジのみ表示する。
    case noFace(mode: GazeModelMode)
    /// キャリブレーション未実施のため推定不能。
    case uncalibrated
}

/// リアルタイム視線点オーバーレイの幾何計算と設定定数（純粋ロジック）。
public enum GazeOverlayLayout {
    /// 目安半径のデフォルト比（該当ディスプレイ短辺の 1/3）。
    public static let defaultGuideRadiusShortSideRatio: Double = 1.0 / 3.0
    /// ディスプレイ情報が得られない場合のフォールバック目安半径（ポイント）。
    public static let fallbackGuideRadius: Double = 300.0
    /// 視線マーカーを最前面に表示するための高ウィンドウレベル。
    public static let panelWindowLevel: NSWindow.Level = .screenSaver

    /// 推定点が存在するディスプレイの短辺 1/3 を基準に目安半径を算出する。
    /// `validationErrorMargin` が指定され、基準値より大きい場合は安全側に広げる。
    public static func guideRadius(
        for point: QuartzPoint,
        in displays: [DisplayInfo],
        shortSideRatio: Double = defaultGuideRadiusShortSideRatio,
        validationErrorMargin: Double? = nil
    ) -> Double {
        let ratio = (shortSideRatio.isFinite && shortSideRatio > 0)
            ? shortSideRatio
            : defaultGuideRadiusShortSideRatio
        let baseRadius: Double
        if let display = SearchRadiusSchedule.primaryDisplay(for: point, in: displays),
           !display.frame.isEmpty {
            let shortSide = min(display.frame.width, display.frame.height)
            baseRadius = shortSide * ratio
        } else {
            baseRadius = fallbackGuideRadius
        }

        if let margin = validationErrorMargin, margin.isFinite, margin > 0 {
            return max(baseRadius, margin)
        }
        return baseRadius
    }

    /// Quartz グローバル座標をディスプレイの左上原点ローカル座標（flipped NSView 座標）へ変換する。
    public static func localPoint(
        for point: QuartzPoint,
        in display: DisplayInfo
    ) -> CGPoint {
        CGPoint(
            x: point.x - display.frame.x,
            y: point.y - display.frame.y
        )
    }

    /// 推定点を中心とする目安円が対象ディスプレイの矩形と交差するかを判定する。
    public static func circleIntersectsDisplay(
        center: QuartzPoint,
        radius: Double,
        display: DisplayInfo
    ) -> Bool {
        guard !display.frame.isEmpty,
              center.x.isFinite,
              center.y.isFinite,
              radius.isFinite,
              radius > 0 else {
            return false
        }
        return display.frame.distance(to: center) <= radius
    }

    /// 状態バッジの表示文言。`.hidden` では `nil`。
    public static func statusBadgeText(for state: GazeOverlayState) -> String? {
        switch state {
        case .hidden:
            return nil
        case .tracking(_, _, let mode):
            switch mode {
            case .headOnly:
                return "視線表示: 頭のみ"
            case .headAndPupil:
                return "視線表示: 瞳補正あり"
            }
        case .noFace:
            return "顔未検出（推定不能）"
        case .uncalibrated:
            return "未キャリブレーション"
        }
    }
}

/// リアルタイム視線点オーバーレイ UI の抽象インターフェース。テストではモックに差し替える。
@MainActor
public protocol GazeOverlayPresenting: AnyObject {
    var isPresented: Bool { get }
    var windowIDs: Set<UInt32> { get }

    func present(displays: [DisplayInfo])
    func render(state: GazeOverlayState)
    func dismiss()
}

/// 前面アプリのフォーカスを奪わず、すべてのマウス操作を透過する透明オーバーレイパネル。
public final class GazeOverlayPanel: NSPanel {
    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isFloatingPanel = true
        worksWhenModal = true
        level = GazeOverlayLayout.panelWindowLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // メニューバー領域へ押し下げられるのを防ぎ、Quartz 座標と 1:1 に一致させる。
        frameRect
    }
}

/// 接続中の全ディスプレイそれぞれに非アクティブ・マウス透過の視線オーバーレイパネルを配置・更新するコントローラ。
@MainActor
public final class GazeOverlayWindowController: GazeOverlayPresenting {
    public private(set) var panels: [GazeOverlayPanel] = []
    public private(set) var currentState: GazeOverlayState = .hidden
    public private(set) var presentedDisplays: [DisplayInfo] = []

    private var viewsByDisplayUUID: [String: GazeOverlayView] = [:]
    private var orderedDisplayUUIDs: [String] = []
    private let ordersWindowsFront: Bool

    public var isPresented: Bool {
        !panels.isEmpty
    }

    public var windowIDs: Set<UInt32> {
        Set(panels.compactMap { panel in
            panel.windowNumber > 0 ? UInt32(panel.windowNumber) : nil
        })
    }

    public init(ordersWindowsFront: Bool = true) {
        self.ordersWindowsFront = ordersWindowsFront
    }

    public func present(displays: [DisplayInfo]) {
        dismiss()

        let validDisplays = CalibrationPointGenerator.orderedDisplays(from: displays)
        guard !validDisplays.isEmpty,
              let converter = CoordinateConverter(displays: validDisplays)
                ?? validDisplays.first.map({ CoordinateConverter(mainDisplayHeight: $0.frame.height) }) else {
            return
        }

        presentedDisplays = validDisplays
        let badgeDisplayUUID = (validDisplays.first(where: \.isMain) ?? validDisplays.first)?.uuid.uppercased()

        for display in validDisplays {
            let appKitRect = converter.appKit(from: display.frame)
            let frame = NSRect(
                x: appKitRect.x,
                y: appKitRect.y,
                width: appKitRect.width,
                height: appKitRect.height
            )
            let panel = GazeOverlayPanel(contentRect: frame)
            let key = display.uuid.uppercased()
            let view = GazeOverlayView(
                frame: NSRect(origin: .zero, size: frame.size),
                display: display,
                showsStatusBadge: key == badgeDisplayUUID
            )
            panel.contentView = view
            panel.setFrame(frame, display: true)
            if ordersWindowsFront {
                // 非アクティブ表示のみ行い、前面アプリのフォーカスを一切奪わない。
                panel.orderFrontRegardless()
            }

            panels.append(panel)
            orderedDisplayUUIDs.append(key)
            viewsByDisplayUUID[key] = view
        }

        render(state: currentState)
    }

    public func render(state: GazeOverlayState) {
        currentState = state
        for uuid in orderedDisplayUUIDs {
            viewsByDisplayUUID[uuid]?.update(state: state)
        }
    }

    public func dismiss() {
        for panel in panels {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        viewsByDisplayUUID.removeAll()
        orderedDisplayUUIDs.removeAll()
        presentedDisplays.removeAll()
    }
}

/// 1 台のディスプレイにリアルタイム視線マーカー・目安円・状態バッジを描画する透明ビュー。
private final class GazeOverlayView: NSView {
    private let display: DisplayInfo
    private let showsStatusBadge: Bool
    private var state: GazeOverlayState = .hidden

    init(frame frameRect: NSRect, display: DisplayInfo, showsStatusBadge: Bool) {
        self.display = display
        self.showsStatusBadge = showsStatusBadge
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func update(state: GazeOverlayState) {
        self.state = state
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        switch state {
        case .hidden:
            return
        case let .tracking(point, guideRadius, mode):
            drawTrackingOverlay(point: point, guideRadius: guideRadius, mode: mode)
            if showsStatusBadge, let badgeText = GazeOverlayLayout.statusBadgeText(for: state) {
                drawStatusBadge(text: badgeText, accentColor: accentColor(for: mode))
            }
        case .noFace:
            if showsStatusBadge, let badgeText = GazeOverlayLayout.statusBadgeText(for: state) {
                drawStatusBadge(
                    text: badgeText,
                    accentColor: NSColor(calibratedRed: 1.0, green: 0.42, blue: 0.36, alpha: 0.95)
                )
            }
        case .uncalibrated:
            if showsStatusBadge, let badgeText = GazeOverlayLayout.statusBadgeText(for: state) {
                drawStatusBadge(
                    text: badgeText,
                    accentColor: NSColor(calibratedRed: 0.95, green: 0.78, blue: 0.28, alpha: 0.95)
                )
            }
        }
    }

    private func accentColor(for mode: GazeModelMode) -> NSColor {
        switch mode {
        case .headAndPupil:
            return NSColor(calibratedRed: 0.16, green: 0.85, blue: 0.76, alpha: 1.0)
        case .headOnly:
            return NSColor(calibratedRed: 0.98, green: 0.68, blue: 0.20, alpha: 1.0)
        }
    }

    private func drawTrackingOverlay(
        point: QuartzPoint,
        guideRadius: Double,
        mode: GazeModelMode
    ) {
        let local = GazeOverlayLayout.localPoint(for: point, in: display)
        let accent = accentColor(for: mode)

        // 目安半径（該当画面短辺の 1/3 等）の薄い円を描画する。
        // 境界付近では隣接ディスプレイ側へはみ出す弧も自然に描画される。
        if GazeOverlayLayout.circleIntersectsDisplay(center: point, radius: guideRadius, display: display) {
            let r = CGFloat(guideRadius)
            let circleRect = NSRect(x: local.x - r, y: local.y - r, width: r * 2, height: r * 2)
            let circlePath = NSBezierPath(ovalIn: circleRect)
            accent.withAlphaComponent(0.06).setFill()
            circlePath.fill()

            circlePath.lineWidth = 1.75
            let dash: [CGFloat] = [8, 6]
            circlePath.setLineDash(dash, count: dash.count, phase: 0)
            accent.withAlphaComponent(0.45).setStroke()
            circlePath.stroke()
        }

        // 中心マーカーは推定点がこのディスプレイ内にある場合のみ描画する。
        guard display.frame.contains(point) else { return }

        // 明暗どちらの背景でも視認できるよう外側ダークハローを敷く。
        let shadowRadius: CGFloat = 14
        let shadowPath = NSBezierPath(
            ovalIn: NSRect(
                x: local.x - shadowRadius,
                y: local.y - shadowRadius,
                width: shadowRadius * 2,
                height: shadowRadius * 2
            )
        )
        NSColor.black.withAlphaComponent(0.35).setFill()
        shadowPath.fill()

        let ringRadius: CGFloat = 11
        let ringPath = NSBezierPath(
            ovalIn: NSRect(
                x: local.x - ringRadius,
                y: local.y - ringRadius,
                width: ringRadius * 2,
                height: ringRadius * 2
            )
        )
        ringPath.lineWidth = 3.0
        accent.setStroke()
        ringPath.stroke()

        let coreRadius: CGFloat = 4.5
        let corePath = NSBezierPath(
            ovalIn: NSRect(
                x: local.x - coreRadius,
                y: local.y - coreRadius,
                width: coreRadius * 2,
                height: coreRadius * 2
            )
        )
        NSColor.white.setFill()
        corePath.fill()
    }

    private func drawStatusBadge(text: String, accentColor: NSColor) {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white.withAlphaComponent(0.92),
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let textSize = attributed.size()

        let horizontalPadding: CGFloat = 12
        let dotDiameter: CGFloat = 8
        let dotSpacing: CGFloat = 7
        let badgeWidth = horizontalPadding * 2 + dotDiameter + dotSpacing + ceil(textSize.width)
        let badgeHeight: CGFloat = 26
        let marginRight: CGFloat = 16
        let marginTop: CGFloat = 36

        let badgeRect = NSRect(
            x: max(12, bounds.width - badgeWidth - marginRight),
            y: marginTop,
            width: badgeWidth,
            height: badgeHeight
        )
        let pillPath = NSBezierPath(roundedRect: badgeRect, xRadius: badgeHeight / 2, yRadius: badgeHeight / 2)
        NSColor(calibratedWhite: 0.08, alpha: 0.72).setFill()
        pillPath.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        pillPath.lineWidth = 1.0
        pillPath.stroke()

        let dotRect = NSRect(
            x: badgeRect.minX + horizontalPadding,
            y: badgeRect.midY - dotDiameter / 2,
            width: dotDiameter,
            height: dotDiameter
        )
        accentColor.setFill()
        NSBezierPath(ovalIn: dotRect).fill()

        let textOrigin = NSPoint(
            x: dotRect.maxX + dotSpacing,
            y: badgeRect.midY - textSize.height / 2
        )
        attributed.draw(at: textOrigin)
    }
}
