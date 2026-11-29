// 「显示与位置」实时预览与显示形式选择器：
// - 与真实作息引擎、当前时钟、配色、长条长度/背景色、边框粗细/分色、贴边位置和自动隐藏完全同步。
// - 包含左侧“组件细节近景”与右侧“缩放桌面位置示意”，预览计时器仅在设置窗口可见且显示页激活时运行。
import AppKit
import ClassTimeEngine
import SwiftUI

struct ViewModeChoiceGrid: View {
  let selected: PresentationSettings.ViewMode
  let clearGlass: Bool
  let onSelect: (PresentationSettings.ViewMode) -> Void

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) {
        choiceCards
      }
      VStack(spacing: 8) {
        choiceCards
      }
    }
  }

  @ViewBuilder
  private var choiceCards: some View {
    choiceButton(mode: .bar, title: "分节长条")
    choiceButton(mode: .ring, title: "圆环")
    choiceButton(mode: .screenEdge, title: "屏幕边框")
  }

  @ViewBuilder
  private func choiceButton(mode: PresentationSettings.ViewMode, title: String) -> some View {
    let active = (selected == mode)
    Button {
      onSelect(mode)
    } label: {
      VStack(spacing: 8) {
        miniGraphic(mode: mode, active: active)
          .frame(width: 96, height: 32)
        Text(title)
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundStyle(active ? Color.accentColor : Color.primary)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 10)
      .padding(.horizontal, 8)
      .background(
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .fill(active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
          .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
              .stroke(
                active ? Color.accentColor : Color.primary.opacity(0.12),
                lineWidth: active ? 1.5 : 1.0
              )
          )
      )
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
    .accessibilityAddTraits(active ? .isSelected : [])
  }

  @ViewBuilder
  private func miniGraphic(mode: PresentationSettings.ViewMode, active: Bool) -> some View {
    let tint = active ? Color.accentColor : Color.secondary
    switch mode {
    case .bar:
      HStack(spacing: 4) {
        ForEach(0..<5, id: \.self) { idx in
          Capsule()
            .fill(tint.opacity(idx < 3 ? 1.0 : 0.32))
            .frame(width: 14, height: 7)
        }
      }
    case .ring:
      ZStack {
        Circle()
          .stroke(tint.opacity(0.28), lineWidth: 4.5)
        Circle()
          .trim(from: 0, to: 0.68)
          .stroke(tint, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
          .rotationEffect(.degrees(-90))
      }
      .frame(width: 26, height: 26)
    case .screenEdge:
      RoundedRectangle(cornerRadius: 4, style: .continuous)
        .stroke(tint, lineWidth: 3)
        .frame(width: 62, height: 26)
    }
  }
}

struct DisplayLivePreviewCard: View {
  let presentation: PresentationSettings
  let segments: [Segment]
  let now: WallClock
  let hovered: Bool
  let clearGlass: Bool
  let animatesHighlight: Bool
  let onHoverChange: (Bool) -> Void

  var body: some View {
    let state = buildWidgetState(segments: segments, now: now, scope: presentation.scope)
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("实时预览")
          .font(.system(size: 15, weight: .semibold))
        Spacer()
        Text(liveSummaryText(state: state))
          .font(.system(size: 12))
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      HStack(spacing: 12) {
        // 左侧：组件细节近景（与真实有效作息和外观设置同步）
        LiveComponentDetailPreview(
          presentation: presentation,
          segments: segments,
          state: state,
          now: now,
          hovered: hovered,
          animatesHighlight: animatesHighlight
        )
        .frame(maxWidth: .infinity)
        .frame(height: 112)
        .background(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.055))
            .overlay(
              RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.09), lineWidth: 0.7)
            )
        )

        // 右侧：缩放 macOS 桌面位置示意
        LiveDesktopPositionPreview(
          presentation: presentation,
          segments: segments,
          state: state,
          now: now,
          hovered: hovered,
          animatesHighlight: animatesHighlight
        )
        .frame(width: 214, height: 112)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .adaptiveGlassCard(cornerRadius: LiquidGlassCapabilities.isAvailable ? 16 : 12, clearStyle: clearGlass)
    .help("位置为缩放示意；自动隐藏时悬停查看展开效果。")
    .background(
      ActiveAlwaysHoverTracker { inside, _ in
        onHoverChange(inside)
      }
    )
  }

  private func liveSummaryText(state: WidgetState) -> String {
    let snap = state.snapshot
    if let cur = snap.current {
      let total = cur.durationMinutes
      let elapsed = Int((Double(total) * snap.progress).rounded())
      let name = (cur.kind == .focus && cur.focusOrdinal > 0)
        ? "第 \(cur.focusOrdinal) 节"
        : Formatters.segmentKindLabel(cur.kind)
      return "当前：\(name) · 已过 \(Formatters.percent(snap.progress))（\(Formatters.minutes(elapsed)) / \(Formatters.minutes(total))）"
    }
    if let nxt = snap.next {
      return "未在时段内 · 下一个 \(nxt.label) \(Formatters.clock(nxt.start))–\(Formatters.clock(nxt.end))"
    }
    return snap.hasSchedule ? "今日计划已结束。" : "今天没有安排的时段。"
  }
}

struct WidgetAppearanceThumbnail: View {
  let view: PresentationSettings.ViewMode
  let style: WidgetStyle
  var now = WidgetExample.now

  private var previewPresentation: PresentationSettings {
    var preview = PresentationSettings()
    preview.view = view
    preview.style = style
    preview.visible = true
    preview.flushWithEdge = false
    preview.style.screenEdgeHighlight = false
    return preview
  }

  var body: some View {
    let presentation = previewPresentation
    let segments = WidgetExample.segments
    let state = buildWidgetState(segments: segments, now: now, scope: presentation.scope)
    LiveComponentDetailPreview(
      presentation: presentation, segments: segments, state: state, now: now, hovered: true,
      animatesHighlight: false
    )
    .frame(height: 56)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

// MARK: - 左侧近景预览

private struct LiveComponentDetailPreview: View {
  let presentation: PresentationSettings
  let segments: [Segment]
  let state: WidgetState
  let now: WallClock
  let hovered: Bool
  let animatesHighlight: Bool

  var body: some View {
    GeometryReader { geometry in
      if presentation.visible {
        if presentation.view == .screenEdge {
          ScreenEdgePerimeterView(presentation: presentation, segments: segments, now: now,
                                  progress: state.edgeProgress, scale: 0.55, isPreview: true,
                                  animatesHighlight: animatesHighlight)
            .padding(8)
        } else {
          ScaledWidgetPreview(presentation: presentation, segments: segments, now: now,
                              collapsed: presentation.autoHideAtEdge && !hovered,
                              available: CGSize(width: max(1, geometry.size.width - 20),
                                                height: max(1, geometry.size.height - 16)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      } else {
        Text("桌面组件已隐藏")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }
}

private struct ScaledWidgetPreview: View {
  let presentation: PresentationSettings
  let segments: [Segment]
  let now: WallClock
  let collapsed: Bool
  let available: CGSize

  var designSize: CGSize {
    let side = presentation.edge.isSide
    if collapsed { return side ? CGSize(width: 12, height: 84) : CGSize(width: 84, height: 12) }
    if presentation.view == .ring {
      let diameter = CGFloat(presentation.style.ringDiameterDip)
      return CGSize(width: diameter, height: diameter)
    }
    let length = CGFloat(presentation.effectiveBarLength)
    let thickness = CGFloat(presentation.style.barThickness(vertical: side))
    return side ? CGSize(width: thickness, height: length) : CGSize(width: length, height: thickness)
  }

  private var scale: CGFloat {
    min(1, available.width / designSize.width, available.height / designSize.height)
  }

  var renderedSize: CGSize {
    CGSize(width: designSize.width * scale, height: designSize.height * scale)
  }

  var body: some View {
    let model = OverlayStateModel()
    model.isPreview = true
    model.apply(presentation: presentation, segments: segments, now: now)
    model.collapsed = collapsed
    return Color.clear
      .frame(width: renderedSize.width, height: renderedSize.height)
      .overlay {
        Group {
          if collapsed {
            CollapsedHandleView(model: model)
          } else if presentation.view == .ring {
            FloatingRingView(model: model)
          } else {
            FloatingBarView(model: model)
          }
        }
        .frame(width: designSize.width, height: designSize.height)
        .scaleEffect(scale)
        .accessibilityHidden(true)
      }
  }
}

// MARK: - 右侧缩放桌面位置示意

private struct LiveDesktopPositionPreview: View {
  @Environment(\.colorSchemeContrast) private var contrast
  let presentation: PresentationSettings
  let segments: [Segment]
  let state: WidgetState
  let now: WallClock
  let hovered: Bool
  let animatesHighlight: Bool

  var body: some View {
    let highContrast = contrast == .increased
    let ink = highContrast ? Color(nsColor: .textColor) : .white
    DesktopPreviewFrame(menuBarMode: presentation.menuBarDisplay, snapshot: state.snapshot, now: now,
                        usesFullDisplay: presentation.visible && presentation.usesFullDisplay) { size in
      if !presentation.visible {
        Text("已隐藏")
          .font(.system(size: 10, weight: .medium))
          .foregroundStyle(ink.opacity(highContrast ? 1 : 0.75))
      } else if presentation.view == .screenEdge {
        ScreenEdgePerimeterView(presentation: presentation, segments: segments, now: now,
                                progress: state.edgeProgress, scale: 0.35, isPreview: true,
                                animatesHighlight: animatesHighlight)
      } else {
        positionedOverlay(in: size)
      }
    }
  }

  private func positionedOverlay(in size: CGSize) -> some View {
    let side = presentation.edge.isSide
    let collapsed = presentation.autoHideAtEdge && !hovered
    let inset: CGFloat = (presentation.flushWithEdge || collapsed) ? 1 : 5
    let scale = min(size.width / 1_440, size.height / 900)
    let preview = ScaledWidgetPreview(
      presentation: presentation, segments: segments, now: now, collapsed: collapsed,
      available: CGSize(width: max(1, size.width - inset * 2), height: max(1, size.height - inset * 2))
    )
    let target = CGSize(width: preview.designSize.width * scale, height: preview.designSize.height * scale)
    let widget = ScaledWidgetPreview(presentation: presentation, segments: segments, now: now,
                                     collapsed: collapsed, available: target)
    let half = CGSize(width: widget.renderedSize.width / 2, height: widget.renderedSize.height / 2)
    let x: CGFloat
    let y: CGFloat
    if side {
      x = presentation.edge == .left ? inset + half.width : size.width - inset - half.width
      y = min(max(size.height / 2 - CGFloat(presentation.offsetY) * scale, half.height), size.height - half.height)
    } else {
      x = min(max(size.width / 2 + CGFloat(presentation.offsetX) * scale, half.width), size.width - half.width)
      y = presentation.edge == .top ? inset + half.height : size.height - inset - half.height
    }
    return widget.position(x: x, y: y)
  }
}

struct DesktopPreviewFrame<Content: View>: View {
  @Environment(\.colorSchemeContrast) private var contrast
  let menuBarMode: PresentationSettings.MenuBarDisplayMode
  let snapshot: Snapshot
  let now: WallClock
  let usesFullDisplay: Bool
  @ViewBuilder let content: (CGSize) -> Content

  var body: some View {
    let highContrast = contrast == .increased
    let surface = Color(nsColor: .windowBackgroundColor)
    let ink = highContrast ? Color(nsColor: .textColor) : .white
    let menuBarMockLabel = Formatters.menuBarTitle(mode: menuBarMode, snapshot: snapshot, now: now)
    ZStack {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(
          highContrast ? AnyShapeStyle(ink) : AnyShapeStyle(LinearGradient(
            colors: [
              Color(red: 0.11, green: 0.17, blue: 0.27),
              Color(red: 0.16, green: 0.25, blue: 0.39),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          ))
        )

      VStack(spacing: 0) {
        // 顶部 macOS 菜单栏示意
        HStack(spacing: 3) {
          Circle().fill(ink.opacity(highContrast ? 1 : 0.55)).frame(width: 3.5, height: 3.5)
          Spacer()
          HStack(spacing: 2.5) {
            ZStack {
              Circle().stroke(ink.opacity(highContrast ? 0.55 : 0.35), lineWidth: 1.0)
              Circle()
                .trim(from: 0, to: CGFloat(snapshot.current != nil ? max(0.08, snapshot.progress) : 0.6))
                .stroke(ink, style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            }
            .frame(width: 6.5, height: 6.5)
            if !menuBarMockLabel.isEmpty {
              Text(menuBarMockLabel)
                .font(.system(size: 6.8, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(ink.opacity(highContrast ? 1 : 0.92))
            }
          }
          .padding(.horizontal, 4)
          .padding(.vertical, 1)
          .background(Capsule().fill(ink.opacity(highContrast ? 0 : 0.16)))
        }
        .padding(.horizontal, 6)
        .frame(height: 13)
        .background(highContrast ? surface : Color.black.opacity(0.26))
        .overlay(alignment: .bottom) {
          if highContrast { ink.frame(height: 1) }
        }

        // 工作区（按真实偏移与尺寸缩放）
        GeometryReader { geo in
          ZStack {
            if highContrast {
              surface
            } else {
              LinearGradient(
                colors: [
                  Color(red: 0.15, green: 0.23, blue: 0.37),
                  Color(red: 0.20, green: 0.30, blue: 0.44),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
              )
            }

            if !usesFullDisplay { content(geo.size) }
          }
        }

        // 底部 Dock 示意
        HStack(spacing: 3) {
          ForEach(0..<4, id: \.self) { _ in
            RoundedRectangle(cornerRadius: 1.5)
              .fill(ink.opacity(highContrast ? 1 : 0.55))
              .frame(width: 6, height: 4.5)
          }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(Capsule().fill(ink.opacity(highContrast ? 0 : 0.18)))
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity)
        .background(highContrast ? surface : Color.black.opacity(0.16))
        .overlay(alignment: .top) {
          if highContrast { ink.frame(height: 1) }
        }
      }
      .overlay {
        if usesFullDisplay { GeometryReader { content($0.size) } }
      }
      .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
      .padding(4)
    }
  }
}
