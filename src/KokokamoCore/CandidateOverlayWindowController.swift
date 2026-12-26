import AppKit
import Foundation

/// マルチディスプレイ候補ラベルオーバーレイの抽象インターフェース。テストではモックに差し替える。
@MainActor
public protocol CandidateOverlayPresenting: AnyObject {
    var isPresented: Bool { get }
    var activeDisplayUUIDs: Set<String> { get }
    var windowIDs: Set<UInt32> { get }

    func present(displays: [DisplayInfo])
    func render(state: CandidateOverlayState)
    func dismiss()
}

/// 前面アプリのフォーカスを奪わず、マウスイベントをすべて透過する候補ラベル描画パネル。
public final class CandidateOverlayPanel: NSPanel {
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
        level = CandidateOverlayLayout.panelWindowLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // メニューバー領域へ押し下げられるのを防ぎ、Quartz 座標と 1:1 に一致させる。
        frameRect
    }
}

/// 候補が存在するすべてのディスプレイへ非アクティブ・マウス透過のラベルオーバーレイを描画するコントローラ。
@MainActor
public final class CandidateOverlayWindowController: CandidateOverlayPresenting {
    public let layoutConfiguration: CandidateOverlayLayoutConfiguration

    public private(set) var panels: [CandidateOverlayPanel] = []
    public private(set) var presentedDisplays: [DisplayInfo] = []
    public private(set) var currentState: CandidateOverlayState = .hidden
    public private(set) var activeDisplayUUIDs: Set<String> = []
    public private(set) var lastDisplayPlans: [CandidateDisplayPlan] = []

    private var panelsByDisplayUUID: [String: CandidateOverlayPanel] = [:]
    private var viewsByDisplayUUID: [String: CandidateOverlayView] = [:]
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

    public init(
        layoutConfiguration: CandidateOverlayLayoutConfiguration = CandidateOverlayLayoutConfiguration(),
        ordersWindowsFront: Bool = true
    ) {
        self.layoutConfiguration = layoutConfiguration
        self.ordersWindowsFront = ordersWindowsFront
    }

    public func present(displays: [DisplayInfo]) {
        let validDisplays = CalibrationPointGenerator.orderedDisplays(from: displays)
        guard !validDisplays.isEmpty,
              let converter = CoordinateConverter(displays: validDisplays)
                ?? validDisplays.first.map({ CoordinateConverter(mainDisplayHeight: $0.frame.height) }) else {
            dismiss()
            return
        }

        if panels.isEmpty || presentedDisplays != validDisplays {
            tearDownPanels()
            presentedDisplays = validDisplays

            for display in validDisplays {
                let appKitRect = converter.appKit(from: display.frame)
                let frame = NSRect(
                    x: appKitRect.x,
                    y: appKitRect.y,
                    width: appKitRect.width,
                    height: appKitRect.height
                )
                let panel = CandidateOverlayPanel(contentRect: frame)
                let view = CandidateOverlayView(
                    frame: NSRect(origin: .zero, size: frame.size),
                    display: display
                )
                panel.contentView = view
                panel.setFrame(frame, display: true)

                let key = display.uuid.uppercased()
                panels.append(panel)
                orderedDisplayUUIDs.append(key)
                panelsByDisplayUUID[key] = panel
                viewsByDisplayUUID[key] = view
            }
        }

        render(state: currentState)
    }

    public func render(state: CandidateOverlayState) {
        currentState = state
        let plans = CandidateOverlayLayout.makeDisplayPlans(
            for: state,
            in: presentedDisplays,
            configuration: layoutConfiguration
        )
        lastDisplayPlans = plans

        var planByUUID: [String: CandidateDisplayPlan] = [:]
        planByUUID.reserveCapacity(plans.count)
        for plan in plans {
            planByUUID[plan.display.uuid.uppercased()] = plan
        }

        var visibleUUIDs: Set<String> = []
        for uuid in orderedDisplayUUIDs {
            let plan = planByUUID[uuid]
            viewsByDisplayUUID[uuid]?.update(plan: plan)
            if let plan, plan.hasVisibleContent {
                visibleUUIDs.insert(uuid)
                if ordersWindowsFront {
                    // 非アクティブ表示のみ行い、前面アプリのフォーカスを一切奪わない。
                    panelsByDisplayUUID[uuid]?.orderFrontRegardless()
                }
            } else {
                panelsByDisplayUUID[uuid]?.orderOut(nil)
            }
        }
        activeDisplayUUIDs = visibleUUIDs
    }

    public func dismiss() {
        currentState = .hidden
        activeDisplayUUIDs = []
        lastDisplayPlans = []
        tearDownPanels()
    }

    private func tearDownPanels() {
        for panel in panels {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        panelsByDisplayUUID.removeAll()
        viewsByDisplayUUID.removeAll()
        orderedDisplayUUIDs.removeAll()
        presentedDisplays.removeAll()
    }
}

/// 1 台のディスプレイに候補ラベル・要素アウトライン・ページング HUD・通知トーストを描画する透明ビュー。
private final class CandidateOverlayView: NSView {
    private let display: DisplayInfo
    private var plan: CandidateDisplayPlan?

    init(frame frameRect: NSRect, display: DisplayInfo) {
        self.display = display
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func update(plan: CandidateDisplayPlan?) {
        self.plan = plan
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let plan, plan.hasVisibleContent else { return }

        for placed in plan.labels {
            drawElementHighlight(for: placed)
        }
        for placed in plan.labels {
            drawLeaderLineIfNeeded(for: placed)
            drawLabelBadge(for: placed)
        }

        if plan.showsPagingHUD, let hudText = plan.pagingHUDText {
            drawPagingHUD(text: hudText, placedLabels: plan.labels)
        }

        if let feedback = plan.feedbackMessage {
            drawFeedbackToast(text: feedback)
        }
    }

    private func drawElementHighlight(for placed: PlacedCandidateLabel) {
        let localElement = CandidateOverlayLayout.localRect(for: placed.candidate.frame, in: display)
        let clipped = localElement.intersection(bounds)
        guard !clipped.isEmpty else { return }

        let cornerRadius: CGFloat = min(4.0, min(clipped.width, clipped.height) * 0.25)
        let path = NSBezierPath(roundedRect: clipped, xRadius: cornerRadius, yRadius: cornerRadius)
        NSColor(calibratedRed: 1.0, green: 0.80, blue: 0.20, alpha: 0.08).setFill()
        path.fill()
        NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.16, alpha: 0.45).setStroke()
        path.lineWidth = 1.0
        path.stroke()
    }

    private func drawLeaderLineIfNeeded(for placed: PlacedCandidateLabel) {
        guard placed.wasAdjustedForOverlap else { return }

        let badgeRect = CandidateOverlayLayout.localRect(for: placed.frame, in: display)
        let anchorPoint = NSPoint(
            x: CGFloat(placed.candidate.frame.minX - display.frame.x),
            y: CGFloat(placed.candidate.frame.minY - display.frame.y)
        )
        let badgeCenter = NSPoint(x: badgeRect.midX, y: badgeRect.midY)

        let line = NSBezierPath()
        line.move(to: badgeCenter)
        line.line(to: anchorPoint)
        line.lineWidth = 1.25
        NSColor(calibratedRed: 1.0, green: 0.82, blue: 0.24, alpha: 0.75).setStroke()
        line.stroke()
    }

    private func drawLabelBadge(for placed: PlacedCandidateLabel) {
        let badgeRect = CandidateOverlayLayout.localRect(for: placed.frame, in: display)
        let radius: CGFloat = 5.0

        // 明暗どちらの背景でも埋もれないよう外側ダーク枠を敷く。
        let outerRect = badgeRect.insetBy(dx: -1.0, dy: -1.0)
        let outerPath = NSBezierPath(roundedRect: outerRect, xRadius: radius + 1, yRadius: radius + 1)
        NSColor(calibratedWhite: 0.05, alpha: 0.75).setFill()
        outerPath.fill()

        let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: radius, yRadius: radius)
        NSColor(calibratedRed: 1.0, green: 0.82, blue: 0.24, alpha: 0.96).setFill()
        badgePath.fill()

        NSColor(calibratedRed: 0.48, green: 0.34, blue: 0.02, alpha: 0.95).setStroke()
        badgePath.lineWidth = 1.0
        badgePath.stroke()

        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(calibratedWhite: 0.08, alpha: 1.0),
        ]
        let attributed = NSAttributedString(string: placed.displayText, attributes: attributes)
        let textSize = attributed.size()
        let origin = NSPoint(
            x: badgeRect.midX - textSize.width / 2.0,
            y: badgeRect.midY - textSize.height / 2.0
        )
        attributed.draw(at: origin)
    }

    private func drawPagingHUD(text: String, placedLabels: [PlacedCandidateLabel]) {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white.withAlphaComponent(0.95),
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let textSize = attributed.size()

        let horizontalPadding: CGFloat = 14
        let pillWidth = min(bounds.width - 32, ceil(textSize.width) + horizontalPadding * 2)
        let pillHeight: CGFloat = 28
        let pillX = max(16, (bounds.width - pillWidth) / 2.0)

        let bottomY = max(40, bounds.height - pillHeight - 28)
        let topY: CGFloat = 36
        let bottomRect = NSRect(x: pillX, y: bottomY, width: pillWidth, height: pillHeight)
        let topRect = NSRect(x: pillX, y: topY, width: pillWidth, height: pillHeight)

        let labelLocalRects = placedLabels.map {
            CandidateOverlayLayout.localRect(for: $0.frame, in: display)
        }
        let bottomIntersects = labelLocalRects.contains { $0.intersects(bottomRect) }
        let topIntersects = labelLocalRects.contains { $0.intersects(topRect) }
        let hudRect = (bottomIntersects && !topIntersects) ? topRect : bottomRect

        let path = NSBezierPath(roundedRect: hudRect, xRadius: pillHeight / 2.0, yRadius: pillHeight / 2.0)
        NSColor(calibratedWhite: 0.08, alpha: 0.84).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.22).setStroke()
        path.lineWidth = 1.0
        path.stroke()

        let textOrigin = NSPoint(
            x: hudRect.midX - textSize.width / 2.0,
            y: hudRect.midY - textSize.height / 2.0
        )
        attributed.draw(at: textOrigin)
    }

    private func drawFeedbackToast(text: String) {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white.withAlphaComponent(0.95),
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let textSize = attributed.size()

        let horizontalPadding: CGFloat = 14
        let dotDiameter: CGFloat = 8
        let dotSpacing: CGFloat = 8
        let pillWidth = min(
            bounds.width - 32,
            horizontalPadding * 2 + dotDiameter + dotSpacing + ceil(textSize.width)
        )
        let pillHeight: CGFloat = 30
        let toastRect = NSRect(
            x: max(16, (bounds.width - pillWidth) / 2.0),
            y: 44,
            width: pillWidth,
            height: pillHeight
        )

        let path = NSBezierPath(roundedRect: toastRect, xRadius: pillHeight / 2.0, yRadius: pillHeight / 2.0)
        NSColor(calibratedWhite: 0.08, alpha: 0.86).setFill()
        path.fill()
        NSColor(calibratedRed: 1.0, green: 0.52, blue: 0.36, alpha: 0.65).setStroke()
        path.lineWidth = 1.0
        path.stroke()

        let dotRect = NSRect(
            x: toastRect.minX + horizontalPadding,
            y: toastRect.midY - dotDiameter / 2.0,
            width: dotDiameter,
            height: dotDiameter
        )
        NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.36, alpha: 0.95).setFill()
        NSBezierPath(ovalIn: dotRect).fill()

        let textOrigin = NSPoint(
            x: dotRect.maxX + dotSpacing,
            y: toastRect.midY - textSize.height / 2.0
        )
        attributed.draw(at: textOrigin)
    }
}
