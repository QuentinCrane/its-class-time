// 悬浮层视觉组件：分节长条、圆环表盘、贴边收起把手、悬停详情卡与屏幕边框绘制。
import AppKit
import ClassTimeEngine
import SwiftUI

enum WidgetPalette {
  static func colorField(_ kind: SegmentKind) -> WidgetColors.Field {
    switch kind {
    case .focus: return .focusColor
    case .shortBreak: return .restColor
    case .longBreak: return .longRestColor
    case .lunch: return .lunchColor
    }
  }

  static func kindHex(_ kind: SegmentKind, colors: WidgetColors) -> String {
    let hex = colors[colorField(kind)]
    return hex.isEmpty && kind == .longBreak ? colors[.restColor] : hex
  }

  static func configuredColor(_ kind: SegmentKind, colors: WidgetColors, highContrast: Bool) -> Color {
    if highContrast { return .primary }
    return color(fromHex: kindHex(kind, colors: colors)) ?? kindColor(kind)
  }

  static func ink(_ colors: WidgetColors, background: WidgetColors.Field) -> Color {
    let inkHex = colors[.inkColor]
    let customInk = color(fromHex: inkHex)
    guard let surface = parseHexRGB(colors[background]) else { return customInk ?? .primary }
    let surfaceLuminance = relativeLuminance(surface)
    if let customInk, let rgb = parseHexRGB(inkHex) {
      let inkLuminance = relativeLuminance(rgb)
      let ratio = (max(inkLuminance, surfaceLuminance) + 0.05) / (min(inkLuminance, surfaceLuminance) + 0.05)
      if ratio >= 4.5 { return customInk }
    }
    return surfaceLuminance > 0.179 ? .black : .white
  }

  private static func relativeLuminance(_ rgb: (r: Int, g: Int, b: Int)) -> Double {
    func linear(_ channel: Int) -> Double {
      let value = Double(channel) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(rgb.r) + 0.7152 * linear(rgb.g) + 0.0722 * linear(rgb.b)
  }
  static func kindColor(_ kind: SegmentKind) -> Color {
    if kind == .focus { return .accentColor }
    return Color(nsColor: kindNSColor(kind, colors: WidgetColors()))
  }

  static func kindNSColor(_ kind: SegmentKind, colors: WidgetColors) -> NSColor {
    if let color = nsColor(fromHex: kindHex(kind, colors: colors)) {
      return color
    }
    switch kind {
    case .focus:
      return NSColor.controlAccentColor
    case .shortBreak, .longBreak:
      return NSColor(srgbRed: 63 / 255, green: 167 / 255, blue: 150 / 255, alpha: 1)
    case .lunch:
      return NSColor(srgbRed: 224 / 255, green: 164 / 255, blue: 88 / 255, alpha: 1)
    }
  }
}

// 贴边时靠边一侧采用小圆角（4pt），内侧保持胶囊圆角；关闭紧贴边缘时四角均为完整圆角。
struct DockRoundedShape: Shape {
  var radius: CGFloat
  var edge: PresentationSettings.Edge
  var flush: Bool
  var edgeRadius: CGFloat = 4

  func path(in rect: CGRect) -> Path {
    let tl: CGFloat
    let tr: CGFloat
    let br: CGFloat
    let bl: CGFloat

    if !flush {
      tl = radius
      tr = radius
      br = radius
      bl = radius
    } else {
      switch edge {
      case .top:
        tl = edgeRadius
        tr = edgeRadius
        br = radius
        bl = radius
      case .bottom:
        tl = radius
        tr = radius
        br = edgeRadius
        bl = edgeRadius
      case .left:
        tl = edgeRadius
        tr = radius
        br = radius
        bl = edgeRadius
      case .right:
        tl = radius
        tr = edgeRadius
        br = edgeRadius
        bl = radius
      }
    }

    let maxR = min(rect.width, rect.height) / 2
    let rTL = min(tl, maxR)
    let rTR = min(tr, maxR)
    let rBR = min(br, maxR)
    let rBL = min(bl, maxR)

    var p = Path()
    p.move(to: CGPoint(x: rect.minX + rTL, y: rect.minY))
    p.addLine(to: CGPoint(x: rect.maxX - rTR, y: rect.minY))
    p.addArc(
      center: CGPoint(x: rect.maxX - rTR, y: rect.minY + rTR),
      radius: rTR,
      startAngle: .degrees(-90),
      endAngle: .degrees(0),
      clockwise: false
    )
    p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - rBR))
    p.addArc(
      center: CGPoint(x: rect.maxX - rBR, y: rect.maxY - rBR),
      radius: rBR,
      startAngle: .degrees(0),
      endAngle: .degrees(90),
      clockwise: false
    )
    p.addLine(to: CGPoint(x: rect.minX + rBL, y: rect.maxY))
    p.addArc(
      center: CGPoint(x: rect.minX + rBL, y: rect.maxY - rBL),
      radius: rBL,
      startAngle: .degrees(90),
      endAngle: .degrees(180),
      clockwise: false
    )
    p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + rTL))
    p.addArc(
      center: CGPoint(x: rect.minX + rTL, y: rect.minY + rTL),
      radius: rTL,
      startAngle: .degrees(180),
      endAngle: .degrees(270),
      clockwise: false
    )
    p.closeSubpath()
    return p
  }
}

// 使用 NSTrackingArea(.activeAlways) 保证即使应用未激活（不抢焦点）也能可靠捕获鼠标悬停。
struct ActiveAlwaysHoverTracker: NSViewRepresentable {
  var onHoverChange: (Bool, CGRect) -> Void

  func makeNSView(context: Context) -> TrackingNSView {
    let view = TrackingNSView()
    view.onHoverChange = onHoverChange
    return view
  }

  func updateNSView(_ nsView: TrackingNSView, context: Context) {
    nsView.onHoverChange = onHoverChange
  }

  final class TrackingNSView: NSView {
    var onHoverChange: ((Bool, CGRect) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let existing = trackingAreaRef {
        removeTrackingArea(existing)
      }
      let area = NSTrackingArea(
        rect: bounds,
        options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self,
        userInfo: nil
      )
      addTrackingArea(area)
      trackingAreaRef = area
    }

    private var screenFrame: CGRect {
      guard let win = window else { return .zero }
      let rectInWindow = convert(bounds, to: nil)
      return win.convertToScreen(rectInWindow)
    }

    override func mouseEntered(with event: NSEvent) {
      onHoverChange?(true, screenFrame)
    }

    override func mouseExited(with event: NSEvent) {
      onHoverChange?(false, screenFrame)
    }
  }
}

struct WidgetSurfaceBackground: View {
  @Environment(\.colorSchemeContrast) private var contrast
  var shape: AnyShape
  var accent: Color
  var drawsMaterial = false

  var body: some View {
    if LiquidGlassCapabilities.isAvailable && !drawsMaterial {
      // macOS 26+：宿主 NSPanel 已由原生 AppKit NSGlassEffectView 承载折射液态玻璃，
      // 遵循 Apple Adopting Liquid Glass 规范，禁止再叠加第二层半透明材质。
      if contrast == .increased {
        shape.stroke(Color.primary.opacity(0.50), lineWidth: 1.3)
      } else {
        Color.clear
      }
    } else if contrast == .increased {
      shape
        .fill(Color(nsColor: .windowBackgroundColor))
        .overlay(shape.stroke(Color.primary.opacity(0.45), lineWidth: 1.2))
    } else {
      shape
        .fill(.regularMaterial)
        .overlay(
          shape.fill(
            LinearGradient(
              colors: [Color.clear, accent.opacity(0.09)],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          )
        )
        .overlay(shape.stroke(Color.primary.opacity(0.13), lineWidth: 1))
    }
  }
}

// MARK: - 悬浮主状态模型

@MainActor
final class OverlayStateModel: ObservableObject {
  @Published var viewMode: PresentationSettings.ViewMode = .bar
  @Published var edge: PresentationSettings.Edge = .bottom
  @Published var flushWithEdge: Bool = true
  @Published var allDay: Bool = true
  @Published var collapsed: Bool = false
  @Published var muted: Bool = false
  @Published var style = WidgetStyle()
  @Published var hoveredSegmentId: String? = nil
  @Published var clock: WallClock = nowClock()
  @Published var effectiveSegments: [Segment] = []
  @Published var visibleSegments: [Segment] = []
  @Published var snapshot: Snapshot = Snapshot()
  @Published var focusCompleted: Int = 0
  @Published var focusTotal: Int = 0

  var isPreview = false
  var onSegmentHover: ((String?, CGRect) -> Void)?
  var onPanelHover: ((Bool) -> Void)?

  var ringDetailSegmentId: String? {
    (snapshot.current ?? snapshot.next)?.id
  }

  func reload() {
    let cfg = Services.shared.config
    let now = nowClock()
    let plan = Services.shared.plan(for: now)
    apply(presentation: cfg.presentation, segments: plan.segments, now: now)
    muted = cfg.notifications.muted
  }

  func apply(presentation: PresentationSettings, segments: [Segment], now: WallClock) {
    let state = buildWidgetState(segments: segments, now: now, scope: presentation.scope)
    viewMode = presentation.view
    edge = presentation.edge
    flushWithEdge = presentation.flushWithEdge
    allDay = presentation.scope == .allDay
    style = presentation.style
    clock = now
    effectiveSegments = segments
    visibleSegments = state.visibleSegments
    snapshot = state.snapshot
    focusCompleted = state.focusCompleted
    focusTotal = state.focusTotal
  }

  func accentColor(highContrast: Bool) -> Color {
    WidgetPalette.configuredColor(snapshot.current?.kind ?? .focus, colors: style.colors,
                                  highContrast: highContrast)
  }
}

// MARK: - 悬浮主视图（承载分节长条 / 圆环 / 贴边收起把手）

struct OverlayRootView: View {
  @ObservedObject var model: OverlayStateModel

  var body: some View {
    Group {
      if model.collapsed {
        CollapsedHandleView(model: model)
      } else if model.viewMode == .ring {
        FloatingRingView(model: model)
      } else {
        FloatingBarView(model: model)
      }
    }
    .background(
      ActiveAlwaysHoverTracker { inside, _ in
        model.onPanelHover?(inside)
      }
    )
  }
}

// MARK: - 分节长条

struct FloatingBarView: View {
  @ObservedObject var model: OverlayStateModel
  @Environment(\.colorSchemeContrast) private var contrast

  private var isVertical: Bool { model.edge.isSide }
  private var colors: WidgetColors { contrast == .increased ? WidgetColors() : model.style.colors }

  var body: some View {
    let radius = model.style.barCorner(vertical: isVertical)
    let dockShape = DockRoundedShape(
      radius: radius,
      edge: model.edge,
      flush: model.flushWithEdge
    )

    let customColor = WidgetPalette.color(fromHex: colors[.barBackground])
    let ink = WidgetPalette.ink(colors, background: .barBackground)
    let glassRadius = model.flushWithEdge ? min(11.0, radius) : radius
    let customShape: AnyShape = LiquidGlassCapabilities.isAvailable
      ? AnyShape(RoundedRectangle(cornerRadius: glassRadius, style: .continuous))
      : AnyShape(dockShape)

    GeometryReader { geo in
      ZStack {
        if let customColor {
          customShape
            .fill(customColor)
            .overlay(
              customShape.stroke(
                ink.opacity(0.22),
                lineWidth: 1
              )
            )
        } else {
          WidgetSurfaceBackground(shape: AnyShape(dockShape),
                                  accent: model.accentColor(highContrast: contrast == .increased),
                                  drawsMaterial: model.isPreview)
        }

        if model.visibleSegments.isEmpty {
          Text(isVertical ? "无安排" : "今天暂无安排")
            .font(.system(size: isVertical ? 11 : 12, weight: .medium))
            .foregroundStyle(ink.opacity(0.8))
            .multilineTextAlignment(.center)
            .padding(4)
        } else {
          segmentsContent(size: geo.size)
        }
      }
    }
  }

  @ViewBuilder
  private func segmentsContent(size: CGSize) -> some View {
    let axisLength = isVertical ? size.height : size.width
    // 桌面长条为外框多留 1 pt，设置预览会将整条轨道等比缩小。
    let inset: CGFloat = min(model.isPreview ? 17 : 18, axisLength / 5)
    let segments = model.visibleSegments
    let count = CGFloat(segments.count)
    let totalMinutes = max(1, segments.reduce(0) { $0 + max(1, $1.durationMinutes) })
    let contentLength = max(1, axisLength - 2 * inset)
    let gap = min(CGFloat(model.style.barGapDip), contentLength / (2 * count))
    let available = contentLength - gap * (count - 1)
    let minimumLength = min(isVertical ? 4.0 : 6.0, available / (2 * count))
    let weightedLength = available - minimumLength * count

    let layout = isVertical
      ? AnyLayout(VStackLayout(spacing: gap))
      : AnyLayout(HStackLayout(spacing: gap))

    layout {
      ForEach(segments) { segment in
        let length = minimumLength + weightedLength * CGFloat(max(1, segment.durationMinutes)) / CGFloat(totalMinutes)
        let progress = segmentProgress(segment)
        let isCurrent = (model.snapshot.current?.id == segment.id)
        let isHovered = (model.hoveredSegmentId == segment.id)
        SegmentBarPiece(
          segment: segment,
          length: length,
          vertical: isVertical,
          progress: progress,
          isCurrent: isCurrent,
          isHovered: isHovered,
          variant: model.style.barStyle,
          crossAxis: isVertical ? size.width : size.height,
          color: WidgetPalette.configuredColor(segment.kind, colors: colors, highContrast: contrast == .increased),
          track: WidgetPalette.color(fromHex: colors[.trackColor]),
          onHover: model.isPreview ? nil : { inside, rect in
            // 由整个组件的退出事件关闭详情，分段间距不打断悬停。
            if inside { model.onSegmentHover?(segment.id, rect) }
          }
        )
      }
    }
    .padding(isVertical ? EdgeInsets(top: inset, leading: 0, bottom: inset, trailing: 0)
                        : EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset))
  }

  private func segmentProgress(_ segment: Segment) -> Double {
    widgetSegmentProgress(segment: segment, now: model.clock, snapshot: model.snapshot)
  }
}

private struct SegmentBarPiece: View {
  let segment: Segment
  let length: CGFloat
  let vertical: Bool
  let progress: Double
  let isCurrent: Bool
  let isHovered: Bool
  let variant: WidgetStyle.BarStyle
  let crossAxis: CGFloat
  let color: Color
  let track: Color?
  let onHover: ((Bool, CGRect) -> Void)?

  var body: some View {
    let shortBreak = segment.kind == .shortBreak
    let normalThickness: CGFloat = switch variant {
    case .classic: shortBreak ? 5 : 8
    case .blocks: crossAxis * (shortBreak ? 0.39 : 0.63)
    case .fineLine: shortBreak ? 2.5 : 4
    }
    let thickness = min(crossAxis, normalThickness + (isHovered ? 1.5 : 0))
    let radius = min(min(length, thickness) / 2, variant == .blocks ? 3 : .infinity)
    let filled = max(0.0, min(length, length * CGFloat(progress)))

    ZStack(alignment: vertical ? .top : .leading) {
      RoundedRectangle(cornerRadius: radius, style: .continuous)
        .fill(track ?? color.opacity(variant == .blocks ? 0.33 : 0.24))
        .overlay(
          RoundedRectangle(cornerRadius: radius, style: .continuous)
            .stroke(
              isHovered ? color.opacity(0.65) : (isCurrent ? color.opacity(0.40) : Color.primary.opacity(0.08)),
              lineWidth: isHovered ? 1.1 : 0.6
            )
        )
        .frame(
          width: vertical ? thickness : length,
          height: vertical ? length : thickness
        )

      if filled > 0 {
        RoundedRectangle(cornerRadius: min(filled / 2, radius), style: .continuous)
          .fill(color)
          .frame(
            width: vertical ? thickness : filled,
            height: vertical ? filled : thickness
          )
      }
    }
    .frame(
      width: vertical ? crossAxis : length,
      height: vertical ? length : crossAxis
    )
    .contentShape(Rectangle())
    .background(alignment: .center) {
      if let onHover {
        ActiveAlwaysHoverTracker { inside, rect in onHover(inside, rect) }
      }
    }
  }
}

// MARK: - 圆环表盘

struct FloatingRingView: View {
  @ObservedObject var model: OverlayStateModel

  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let readout = computeReadout()
    let progress = model.snapshot.current == nil ? 0 : model.snapshot.progress
    let style = model.style
    let highContrast = contrast == .increased
    let ringColor = model.accentColor(highContrast: highContrast)
    let colors = highContrast ? WidgetColors() : style.colors
    let ink = WidgetPalette.ink(colors, background: .ringBackground)
    let trackColor = WidgetPalette.color(fromHex: colors[.trackColor]) ?? ink.opacity(highContrast ? 110.0 / 255 : 32.0 / 255)
    let square = style.ringStyle == .roundedSquare

    GeometryReader { geometry in
      let side = min(geometry.size.width, geometry.size.height)
      let shape = square ? AnyShape(RoundedRectangle(cornerRadius: side * 0.23)) : AnyShape(Circle())
      ZStack {
        if let background = WidgetPalette.color(fromHex: colors[.ringBackground]) {
          shape.fill(background)
        } else {
          WidgetSurfaceBackground(shape: shape, accent: ringColor, drawsMaterial: model.isPreview)
        }

        Canvas { context, size in
          let dial = WidgetRingGeometry(style: style, size: size)
          let trackStroke = StrokeStyle(lineWidth: dial.strokeWidth, lineJoin: .round)
          context.stroke(dial.progressPath(fraction: 1), with: .color(trackColor), style: trackStroke)
          if style.ringStyle == .instrument {
            context.stroke(dial.tickPath, with: .color(ink.opacity(highContrast ? 1 : 110.0 / 255)),
                           lineWidth: dial.scale)
          }
          if progress > 0 {
            let progressStroke = StrokeStyle(lineWidth: dial.strokeWidth, lineCap: .round, lineJoin: .round)
            context.stroke(dial.progressPath(fraction: progress), with: .color(ringColor), style: progressStroke)
          }
        }
        .allowsHitTesting(false)

        VStack(spacing: 2) {
          if !readout.label.isEmpty {
            Text(readout.label)
              .font(.system(size: max(9, side * 0.077), weight: .medium))
              .foregroundStyle(ink.opacity(0.8))
              .lineLimit(1)
              .minimumScaleFactor(0.72)
          }
          Text(readout.time)
            .font(.system(size: side * (readout.label.isEmpty ? 0.11 : 0.19), weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(ink)
            .lineLimit(1)
            .minimumScaleFactor(0.58)

          if !readout.summary.isEmpty {
            Text(readout.summary)
              .font(.system(size: max(9, side * 0.07)))
              .foregroundStyle(ink.opacity(0.8))
              .lineLimit(1)
              .minimumScaleFactor(0.72)
          }
        }
        .padding(.horizontal, side * 0.20)
      }
    }
    .background {
      if !model.isPreview {
        ActiveAlwaysHoverTracker { inside, rect in
          model.onSegmentHover?(inside ? model.ringDetailSegmentId : nil, rect)
        }
      }
    }
  }

  private struct RingReadout {
    var label: String = ""
    var time: String = ""
    var summary: String = ""
  }

  private func computeReadout() -> RingReadout {
    var result = RingReadout()
    let now = model.clock
    let nowMinutes = now.minutesSinceMidnight
    let plan = model.effectiveSegments
    let snap = model.snapshot

    if let current = snap.current {
      let title = current.kind == .focus ? "第 \(current.focusOrdinal) 节" : Formatters.segmentKindLabel(current.kind)
      switch model.style.ringReadout {
      case .remaining:
        result.label = "\(title)剩余"
        result.time = Formatters.remainingClock(current.end.totalMinutes * 60 - now.secondsSinceMidnight)
      case .progress:
        result.label = "\(title)进度"
        result.time = Formatters.percent(snap.progress)
      case .endTime:
        result.label = "\(title)结束于"
        result.time = Formatters.clock(current.end)
      }
    } else if let next = snap.next {
      let started = plan.contains { $0.start.totalMinutes <= nowMinutes }
      result.label = started ? "空档 · 下一段" : "首段开始"
      result.time = Formatters.clock(next.start)
    } else {
      result.time = snap.hasSchedule ? "今日已结束" : "今天没有安排"
    }

    if model.allDay, model.focusTotal > 0 {
      result.summary = "今日 \(model.focusCompleted) / \(model.focusTotal) 节"
    }
    return result
  }
}

private struct WidgetRingGeometry {
  let style: WidgetStyle
  let size: CGSize
  private static let designDiameter = CGFloat(WidgetStyle().ringDiameterDip)

  private var side: CGFloat { min(size.width, size.height) }
  var scale: CGFloat { side / Self.designDiameter }
  var strokeWidth: CGFloat { side * CGFloat(style.ringStrokeDip) / CGFloat(max(1, style.ringDiameterDip)) }

  func progressPath(fraction: Double) -> Path {
    let steps = 96
    let fraction = min(1, max(0, fraction))
    let complete = Int(fraction * Double(steps))
    let inset = style.ringStyle == .roundedSquare ? 15.0 : 13.0
    let dialInset = max(inset * scale, strokeWidth / 2 + 8 * scale)
    let instrumentInset = style.ringStyle == .instrument ? 6 * scale : 0
    let radius = max(0, side / 2 - dialInset - instrumentInset)
    var path = Path()
    path.move(to: point(fraction: 0, radius: radius))
    if complete > 0 {
      for step in 1...complete {
        path.addLine(to: point(fraction: Double(step) / Double(steps), radius: radius))
      }
    }
    if Double(complete) < fraction * Double(steps) {
      path.addLine(to: point(fraction: fraction, radius: radius))
    }
    return path
  }

  var tickPath: Path {
    let radius = max(0, side / 2 - 7.5 * scale)
    var path = Path()
    for tick in 0...30 {
      let fraction = Double(tick) / 30
      let length = (tick.isMultiple(of: 5) ? 5.0 : 2.5) * scale
      path.move(to: point(fraction: fraction, radius: radius))
      path.addLine(to: point(fraction: fraction, radius: max(0, radius - length)))
    }
    return path
  }

  private func point(fraction: Double, radius: CGFloat) -> CGPoint {
    let instrument = style.ringStyle == .instrument
    let start = instrument ? 7 * Double.pi / 6 : 0
    let sweep = instrument ? 5 * Double.pi / 3 : 2 * Double.pi
    let angle = start + sweep * fraction
    var x = sin(angle)
    var y = -cos(angle)
    if style.ringStyle == .roundedSquare {
      let scale = pow(pow(x, 6) + pow(y, 6), -1.0 / 6)
      x *= scale
      y *= scale
    }
    return CGPoint(x: size.width / 2 + CGFloat(x) * radius, y: size.height / 2 + CGFloat(y) * radius)
  }
}

// MARK: - 贴边自动收起进度把手

struct CollapsedHandleView: View {
  @ObservedObject var model: OverlayStateModel
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let isSide = model.edge.isSide
    let highContrast = contrast == .increased
    let colors = highContrast ? WidgetColors() : model.style.colors
    let background: WidgetColors.Field = model.viewMode == .ring ? .ringBackground : .barBackground
    let ink = WidgetPalette.ink(colors, background: background)
    let trackLength: CGFloat = 64
    let trackThickness: CGFloat = 4
    let progress = (model.snapshot.current != nil) ? model.snapshot.progress : 0.0
    let filled = trackLength * CGFloat(max(0.0, min(1.0, progress)))
    let fillColor = model.accentColor(highContrast: highContrast)
    let trackColor = WidgetPalette.color(fromHex: colors[.trackColor])
      ?? ink.opacity((highContrast ? 110.0 : 55.0) / 255)
    let shape = DockRoundedShape(
      radius: 6,
      edge: model.edge,
      flush: true,
      edgeRadius: 2
    )

    ZStack {
      if let surface = WidgetPalette.color(fromHex: colors[background]) {
        shape.fill(surface)
          .overlay(shape.stroke(ink.opacity(40.0 / 255), lineWidth: 1))
      } else {
        WidgetSurfaceBackground(
          shape: AnyShape(shape), accent: model.snapshot.current == nil ? .clear : fillColor,
          drawsMaterial: model.isPreview
        )
      }

      ZStack(alignment: isSide ? .top : .leading) {
        Capsule()
          .fill(trackColor)
          .frame(
            width: isSide ? trackThickness : trackLength,
            height: isSide ? trackLength : trackThickness
          )

        if filled > 0 {
          Capsule()
            .fill(fillColor)
            .frame(
              width: isSide ? trackThickness : filled,
              height: isSide ? filled : trackThickness
            )
        }
      }
    }
  }
}

// MARK: - 悬停详情卡片

struct HoverDetailCardData {
  var title: String
  var rangeText: String
  var percentText: String
  var progress: Double
  var timingText: String
  var nextText: String
  var muted: Bool
  var kind: SegmentKind
  var colors: WidgetColors
}

@MainActor
final class HoverDetailModel: ObservableObject {
  @Published var data: HoverDetailCardData?
}

struct HoverDetailCardView: View {
  @ObservedObject var model: HoverDetailModel
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    if let data = model.data {
      let accent = WidgetPalette.configuredColor(data.kind, colors: data.colors, highContrast: contrast == .increased)
      let cardShape = RoundedRectangle(cornerRadius: 18, style: .continuous)

      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 8) {
          RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(accent)
            .frame(width: 4, height: 14)

          Text(data.title)
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
        }

        Text(data.rangeText)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .lineLimit(1)

        HStack(spacing: 8) {
          GeometryReader { geo in
            ZStack(alignment: .leading) {
              Capsule()
                .fill(Color.primary.opacity(0.13))
              Capsule()
                .fill(accent)
                .frame(width: geo.size.width * CGFloat(max(0.0, min(1.0, data.progress))))
            }
          }
          .frame(height: 7)

          Text(data.percentText)
            .font(.system(size: 12.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.primary)
            .frame(minWidth: 38, alignment: .trailing)
        }

        Text(data.timingText)
          .font(.system(size: 12))
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .lineLimit(1)

        Text(data.nextText)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .lineLimit(1)

        if data.muted {
          Label("提醒已暂停（时间进度照常前进）", systemImage: "bell.slash.fill")
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.top, 1)
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .frame(width: 280, alignment: .leading)
      .background(WidgetSurfaceBackground(shape: AnyShape(cardShape), accent: accent))
    }
  }
}

// MARK: - 屏幕四边顺时针进度环绘制视图（支持“按时段分色”与“跟随当前时段”两种配色）

struct ScreenEdgePerimeterView: View {
  let presentation: PresentationSettings
  let segments: [Segment]
  let now: WallClock
  let progress: Double
  var scale: CGFloat = 1
  var isPreview = false
  var animatesHighlight = true
  var highlightEpoch: TimeInterval = 0
  @Environment(\.displayScale) private var displayScale
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let style = presentation.style
    let highContrast = contrast == .increased
    let palette = ScreenEdgePalette(colors: style.colors, highContrast: highContrast, colorScheme: colorScheme)
    let schedule = presentation.scope == .allDay && style.screenEdgeColors == .schedule
      ? buildScreenEdgeRuns(segments: segments, now: now) : []
    let stops = style.screenEdgeGradient && !highContrast ? palette.stops(runs: schedule) : []
    let current = evaluate(segments, now: now).current?.kind ?? .focus
    let track = palette.track.swiftUIColor
    let accent = palette.color(kind: current, elapsed: true).swiftUIColor

    func showsHighlight(at fraction: Double) -> Bool {
      EdgeProgressHighlight.isVisible(enabled: style.screenEdgeHighlight, highContrast: highContrast,
                                     hasPlan: !segments.isEmpty, progress: fraction)
    }

    func runColor(_ kind: SegmentKind?, _ elapsed: Bool) -> Color {
      palette.color(kind: kind, elapsed: elapsed).swiftUIColor
    }

    func tint(at position: Double, progressFront: Double) -> Color {
      if schedule.isEmpty { return position <= progressFront ? accent : track }
      if !stops.isEmpty { return WidgetPalette.screenEdgeColorAt(stops: stops, position: position) }
      if let run = schedule.first(where: { position >= $0.begin && position < $0.end }) {
        return runColor(run.kind, run.elapsed)
      }
      return track
    }

    func frame(elapsed: TimeInterval?) -> some View {
      Canvas { context, size in
        let edge = min(size.width, size.height)
        guard edge > 4 else { return }
        let inset = min(CGFloat(style.screenEdgeInsetDip) * scale, edge / 4)
        let frame = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        let rail = BorderRail(frame: frame, thickness: max(1.2, CGFloat(style.screenEdgeThickness) * scale))
        let perimeter = rail.lengths.reduce(0, +)
        let distance = progress * perimeter
        let filledLength = isPreview ? distance : min(perimeter, (distance * displayScale).rounded() / displayScale)
        let progressFront = filledLength / perimeter

        func draw(_ context: GraphicsContext) {
          if schedule.isEmpty {
            rail.fillProgress(context, length: filledLength, fill: accent, track: track, roundTip: !isPreview)
          } else {
            rail.fill(context, runs: schedule, color: runColor)
            rail.fillTransitions(context, stops: stops)
          }

          if showsHighlight(at: progress) && showsHighlight(at: progressFront) {
            rail.drawHighlight(context, progress: progressFront, elapsed: elapsed, preview: isPreview,
                               style: style.screenEdgeStyle) { position in
              tint(at: position, progressFront: progressFront)
            }
          }
        }

        // 从同一条完整边框裁出不同宽度的轨道，让各轨道的时段和进度对齐。
        var clipped = context
        switch style.screenEdgeStyle {
        case .solid:
          draw(context)
          return
        case .doubleRail:
          var rails = rail.band(from: 0, to: 0.30)
          rails.addPath(rail.band(from: 0.70, to: 1))
          clipped.clip(to: rails)
        case .softLine:
          clipped.clipToLayer { mask in
            mask.fill(rail.path, with: .color(.white.opacity(0.34)))
            mask.fill(rail.band(from: 0.28, to: 0.72), with: .color(.white))
          }
        }
        // 进度、底轨和高亮合成后一起裁剪，像素边缘的透明度只应用一次。
        clipped.drawLayer { layer in draw(layer) }
      }
    }

    return Group {
      if showsHighlight(at: progress) && animatesHighlight && !reduceMotion {
        TimelineView(.animation(minimumInterval: EdgeProgressHighlight.frameInterval)) { _ in
          frame(elapsed: ProcessInfo.processInfo.systemUptime - highlightEpoch)
        }
      } else {
        frame(elapsed: nil)
      }
    }
    .allowsHitTesting(false)
  }
}

// Non-overlapping rectangles keep translucent corners from accumulating opacity.
private struct BorderRail {
  let frame: CGRect
  let thickness: CGFloat
  let rects: [CGRect]
  let lengths: [Double]

  init(frame: CGRect, thickness: CGFloat) {
    self.frame = frame
    let x = frame.minX, y = frame.minY
    let w = frame.width, h = frame.height
    let t = min(thickness, min(w, h) / 3)
    self.thickness = t
    rects = [
      CGRect(x: x, y: y, width: w, height: t),
      CGRect(x: x + w - t, y: y + t, width: t, height: h - t),
      CGRect(x: x, y: y + h - t, width: w - t, height: t),
      CGRect(x: x, y: y + t, width: t, height: h - 2 * t),
    ]
    lengths = rects.enumerated().map { $0.offset.isMultiple(of: 2) ? $0.element.width : $0.element.height }
  }

  var path: Path {
    var path = Path()
    rects.forEach { path.addRect($0) }
    return path
  }

  func band(from start: CGFloat, to end: CGFloat) -> Path {
    let inset = start * thickness
    return BorderRail(frame: frame.insetBy(dx: inset, dy: inset), thickness: (end - start) * thickness).path
  }

  func fillProgress(_ context: GraphicsContext, length: Double, fill: Color, track: Color, roundTip: Bool) {
    var remaining = length
    var trackPath = Path()
    var fillPath = Path()
    for (side, sideLength) in lengths.enumerated() {
      let split = min(remaining, sideLength)
      remaining -= split
      let curved = roundTip && split > 0 && split < sideLength
      if split < sideLength {
        trackPath.addRect(curved ? rects[side] : portion(side: side, along: split...sideLength))
      }
      if split > 0 {
        if curved {
          fillPath.addPath(roundedProgress(side: side, length: split))
        } else {
          fillPath.addRect(portion(side: side, along: 0...split))
        }
      }
    }
    context.fill(trackPath, with: .color(track))
    context.fill(fillPath, with: .color(fill))
  }

  private func roundedProgress(side: Int, length: Double) -> Path {
    let radius = min(length, thickness / 2)
    let center = length - radius
    let ellipse = CGAffineTransform(a: radius, b: 0, c: 0, d: thickness / 2,
                                    tx: center, ty: thickness / 2)
    return Path { path in
      path.move(to: .zero)
      path.addRelativeArc(center: .zero, radius: 1, startAngle: .degrees(-90),
                          delta: .degrees(180), transform: ellipse)
      path.addLine(to: CGPoint(x: 0, y: thickness))
      path.closeSubpath()
    }.applying(stripTransform(side: side))
  }

  func fill(_ context: GraphicsContext, runs: [ScreenEdgeRun], color: (SegmentKind?, Bool) -> Color) {
    for piece in projectScreenEdgeRuns(runs, lengths: lengths) {
      guard piece.end > piece.begin else { continue }
      let area = portion(side: piece.side, along: piece.begin...piece.end)
      context.fill(Path(area), with: .color(color(piece.kind, piece.elapsed)))
    }
  }

  func fillTransitions(_ context: GraphicsContext, stops: [ScreenEdgeColorStop]) {
    guard stops.count > 2 else { return }
    let perimeter = lengths.reduce(0, +)
    var blended = context
    // 渐变替换交界处的原色和透明度，使其余像素与纯色模式一致。
    blended.blendMode = .copy
    var distance = 0.0
    for (side, length) in lengths.enumerated() {
      defer { distance += length }
      for index in stride(from: 1, to: stops.count - 1, by: 2) {
        let before = stops[index], after = stops[index + 1]
        let transitionStart = before.position * perimeter - distance
        let transitionEnd = after.position * perimeter - distance
        let begin = max(0, transitionStart)
        let end = min(length, transitionEnd)
        guard end > begin else { continue }
        let area = portion(side: side, along: begin...end)
        blended.fill(Path(area), with: .linearGradient(
          Gradient(colors: [before.rgba.swiftUIColor, after.rgba.swiftUIColor]),
          startPoint: point(side: side, distance: transitionStart),
          endPoint: point(side: side, distance: transitionEnd)
        ))
      }
    }
  }

  func drawHighlight(
    _ context: GraphicsContext, progress: Double, elapsed: TimeInterval?, preview: Bool,
    style: WidgetStyle.ScreenEdgeStyle, tint: (Double) -> Color
  ) {
    let perimeter = lengths.reduce(0, +)
    let phase = preview ? EdgeProgressHighlight.steadyPhase : EdgeProgressHighlight.desktopPhase(elapsed: elapsed)
    let light = EdgeProgressHighlight(perimeter: perimeter, thickness: thickness, progress: progress, phase: phase)
    let dark = Color(.sRGB, red: 18 / 255, green: 24 / 255, blue: 38 / 255)
    var sideStart = 0.0
    for (side, length) in lengths.enumerated() {
      defer { sideStart += length }
      let sideEnd = sideStart + length
      let tailStart = max(sideStart, light.head - light.tailLength)
      let tailEnd = min(sideEnd, light.head)
      if tailEnd > tailStart {
        let tail = (tailStart - sideStart)...(tailEnd - sideStart)
        let samples = (0...24).map { index in
          let location = Double(index) / 24
          let position = tailStart + location * (tailEnd - tailStart)
          return (position: position, location: location, sample: light.sample(at: position))
        }
        if preview {
          let pad = style == .solid ? 0.22 : 0.08
          let tip = light.head - max(2.5, thickness * 0.9)
          let opacity = EdgeProgressHighlight.previewOpacity(elapsed: elapsed)
          let core = samples.map { point in
            let brightness = point.position >= tip ? max(point.sample.core, 0.92) : point.sample.core
            return Gradient.Stop(color: .white.opacity(brightness * opacity), location: point.location)
          }
          shade(context, side: side, along: tail, cross: pad...(1 - pad), stops: core)
        } else {
          var energized = context
          energized.blendMode = .plusLighter
          let boost = samples.map { point in
            Gradient.Stop(color: tint(point.position / perimeter).opacity(0.24 * point.sample.boost),
                          location: point.location)
          }
          shade(energized, side: side, along: tail, stops: boost)

          let core = samples.map { point in
            Gradient.Stop(color: .white.opacity(point.sample.core), location: point.location)
          }
          let split = min(tailEnd, max(tailStart, light.head - light.nearFrontLength))
          var lit = context
          lit.clip(to: Path(portion(side: side, along: tail)))
          lit.clipToLayer { mask in
            for (begin, end) in [(tailStart, split), (split, tailEnd)] where end > begin {
              let area = portion(side: side, along: (begin - sideStart)...(end - sideStart))
              let position = (begin + end) / 2
              let stops = (0...8).map { index in
                let fraction = Double(index) / 8
                return Gradient.Stop(color: .white.opacity(light.crossOpacity(at: fraction, position: position)),
                                     location: fraction)
              }
              let across = side.isMultiple(of: 2)
                ? (CGPoint(x: area.midX, y: area.minY), CGPoint(x: area.midX, y: area.maxY))
                : (CGPoint(x: area.minX, y: area.midY), CGPoint(x: area.maxX, y: area.midY))
              mask.fill(Path(area), with: .linearGradient(Gradient(stops: stops),
                startPoint: across.0, endPoint: across.1), style: FillStyle(antialiased: false))
            }
          }
          shade(lit, side: side, along: tail, stops: core)
        }
      }

      let leadStart = max(sideStart, light.head)
      let leadEnd = min(sideEnd, light.head + light.leadLength)
      if leadEnd > leadStart {
        let lip = (0...8).map { index in
          let location = Double(index) / 8
          let position = max(light.head.nextUp, leadStart + location * (leadEnd - leadStart))
          let opacity = preview ? 165.0 / 255.0 : light.sample(at: position).lip
          return Gradient.Stop(color: dark.opacity(opacity), location: location)
        }
        shade(context, side: side, along: (leadStart - sideStart)...(leadEnd - sideStart), stops: lip)
      }
    }
  }

  private func shade(
    _ context: GraphicsContext, side: Int, along: ClosedRange<Double>,
    cross: ClosedRange<Double> = 0...1, stops: [Gradient.Stop]
  ) {
    let area = portion(side: side, along: along, cross: cross)
    context.fill(Path(area), with: .linearGradient(Gradient(stops: stops),
      startPoint: point(side: side, distance: along.lowerBound),
      endPoint: point(side: side, distance: along.upperBound)), style: FillStyle(antialiased: false))
  }

  private func portion(side: Int, along: ClosedRange<Double>, cross: ClosedRange<Double> = 0...1) -> CGRect {
    CGRect(x: along.lowerBound, y: thickness * cross.lowerBound,
           width: along.upperBound - along.lowerBound,
           height: thickness * (cross.upperBound - cross.lowerBound))
      .applying(stripTransform(side: side))
  }

  private func point(side: Int, distance: Double) -> CGPoint {
    CGPoint(x: distance, y: thickness / 2).applying(stripTransform(side: side))
  }

  private func stripTransform(side: Int) -> CGAffineTransform {
    let rect = rects[side]
    switch side {
    case 0: return CGAffineTransform(translationX: rect.minX, y: rect.minY)
    case 1: return CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: rect.minX, ty: rect.minY)
    case 2: return CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: rect.maxX, ty: rect.minY)
    default: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: rect.minX, ty: rect.maxY)
    }
  }
}
