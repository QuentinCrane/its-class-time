import AppKit
import ClassTimeEngine
import QuartzCore
import SwiftUI

extension BoundaryAlert {
  static func preview(snapshot: Snapshot, now: WallClock) -> BoundaryAlert {
    let currentTime = TimeOfDay(hour: now.hour, minute: now.minute)
    if let segment = snapshot.current ?? snapshot.next {
      let isCurrent = snapshot.current != nil
      let stage: String
      if segment.kind == .focus {
        stage = isCurrent ? "第 \(segment.focusOrdinal) 节" : "即将上课"
      } else {
        stage = Formatters.segmentKindLabel(segment.kind)
      }
      return BoundaryAlert(
        title: "阶段到点预览", body: segment.label, stageBadge: stage, rangeText: Formatters.range(segment),
        clockTime: isCurrent ? currentTime : segment.start, accentKind: segment.kind
      )
    }
    return BoundaryAlert(
      title: "开始啦", body: "到点时将以这种视觉效果提醒你", stageBadge: "第 1 节",
      rangeText: "08:00–08:45", clockTime: currentTime, accentKind: .focus
    )
  }
}

@MainActor
final class VisualAlertController {
  private var flashPanel: NonActivatingPanel?
  private var clockPanel: NonActivatingPanel?
  private var flashEnd: DispatchWorkItem?
  private var clockEnd: DispatchWorkItem?
  private var clockDeadline: TimeInterval?
  private var clockRemaining: TimeInterval = 0
  private var clockHasEntered = false

  func showBoundary(_ alert: BoundaryAlert) {
    let config = Services.shared.config
    guard config.notifications.enabled, !config.notifications.muted else { return }
    show(alert, config: config)
  }

  func showPreview() -> String {
    let config = Services.shared.config
    guard config.notifications.visuals.hasEnabledEffect else { return "请先开启一种到点效果。" }
    let now = nowClock()
    let snapshot = evaluate(Services.shared.plan(for: now).segments, now: now)
    if show(BoundaryAlert.preview(snapshot: snapshot, now: now), config: config) {
      return "已预览视觉效果。悬停可以留住时钟，点击即可关闭。"
    }
    return "当前显示器无法显示视觉效果。"
  }

  func stop() {
    flashEnd?.cancel()
    flashEnd = nil
    flashPanel?.close()
    flashPanel = nil
    dismissClock(animated: false)
  }

  @discardableResult
  private func show(_ alert: BoundaryAlert, config: AppConfig) -> Bool {
    let settings = config.notifications.visuals
    let presentation = config.presentation
    guard settings.hasEnabledEffect, let screen = DisplayCatalog.findScreen(id: presentation.monitorId),
          !presentation.hideInFullscreen || !DisplayCatalog.hasFullscreenWindow(on: screen) else { return false }

    stop()
    let area = DisplayCatalog.widgetFrame(screen, presentation: presentation)
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    let accent = WidgetPalette.configuredColor(
      alert.accentKind, colors: presentation.style.colors, highContrast: highContrast
    )
    if settings.screenEdgeFlash {
      let flash = highContrast ? accent : (WidgetPalette.color(fromHex: settings[.flash]) ?? accent)
      showFlash(in: area, color: flash, reduceMotion: reduceMotion, hideInFullscreen: presentation.hideInFullscreen)
    }
    if settings.dropClockAlert {
      showClock(in: area, alert: alert, settings: settings, accent: accent, reduceMotion: reduceMotion,
                hideInFullscreen: presentation.hideInFullscreen)
    }
    return true
  }

  private func panel(frame: NSRect, title: String, level: NSWindow.Level,
                     hideInFullscreen: Bool) -> NonActivatingPanel {
    let panel = NonActivatingPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false, allowFullScreenFrame: true
    )
    panel.title = title
    panel.isReleasedWhenClosed = false
    panel.level = level
    panel.collectionBehavior = DisplayCatalog.panelBehavior(hideInFullscreen: hideInFullscreen)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hidesOnDeactivate = false
    return panel
  }

  private func showFlash(in bounds: NSRect, color: Color, reduceMotion: Bool, hideInFullscreen: Bool) {
    let panel = panel(frame: bounds, title: "ClassTime Edge Accent", level: .statusBar,
                      hideInFullscreen: hideInFullscreen)
    panel.ignoresMouseEvents = true
    let view = NSHostingView(rootView: EdgeAccentView(color: color))
    view.sizingOptions = []
    view.frame = NSRect(origin: .zero, size: bounds.size)
    view.wantsLayer = true
    panel.contentView = view
    flashPanel = panel
    panel.orderFrontRegardless()

    let duration: TimeInterval = reduceMotion ? 1.2 : 2.45
    if !reduceMotion {
      let pulse = CAKeyframeAnimation(keyPath: "opacity")
      pulse.values = [0, 0.88, 0.16, 0.88, 0.16, 0.88, 0]
      pulse.duration = duration
      pulse.timingFunctions = (0..<6).map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
      view.layer?.opacity = 0
      view.layer?.add(pulse, forKey: "edgePulse")
    } else {
      view.layer?.opacity = 0.62
    }
    let end = DispatchWorkItem { [weak self, weak panel] in
      guard let self, let panel, self.flashPanel === panel else { return }
      panel.close()
      self.flashPanel = nil
      self.flashEnd = nil
    }
    flashEnd = end
    DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: end)
  }

  private func showClock(in area: NSRect, alert: BoundaryAlert, settings: VisualAlertSettings, accent: Color,
                         reduceMotion: Bool, hideInFullscreen: Bool) {
    let design = VisualClockCard.nominalSize(for: settings.style)
    let scale = min(CGFloat(settings.scalePercent) / 100, (area.width - 28) / design.width,
                    (area.height - 32) / design.height)
    guard scale > 0 else { return }
    let size = CGSize(width: design.width * scale, height: design.height * scale)
    let x: CGFloat
    switch settings.position {
    case .topLeft: x = area.minX + 14
    case .topRight: x = area.maxX - size.width - 14
    case .topCenter: x = area.midX - size.width / 2
    }
    let target = NSRect(x: x, y: area.maxY - size.height - 12, width: size.width, height: size.height)
    let initial = reduceMotion ? target : target.offsetBy(dx: 0, dy: min(64, size.height / 2))
    let panel = panel(frame: initial, title: "ClassTime Visual Clock", level: .floating,
                      hideInFullscreen: hideInFullscreen)
    let faceStart = !reduceMotion && settings.style != .panel ? ProcessInfo.processInfo.systemUptime : nil
    let root = VisualClockCard(alert: alert, settings: settings, stageColor: accent, faceStart: faceStart)
      .background {
        ActiveAlwaysHoverTracker { [weak self] inside, _ in self?.setClockHovered(inside) }
      }
      .accessibilityAction(named: Text("关闭时钟")) { [weak self] in self?.dismissClock(animated: true) }
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    host.frame = NSRect(origin: .zero, size: size)
    host.autoresizingMask = [.width, .height]
    panel.contentView = host
    panel.acceptsMouseMovedEvents = true
    panel.onMouseUpEvent = { [weak self] _ in self?.dismissClock(animated: true) }
    clockPanel = panel
    clockRemaining = TimeInterval(settings.holdSeconds)
    clockHasEntered = false
    panel.alphaValue = reduceMotion ? 1 : 0
    panel.orderFrontRegardless()
    if reduceMotion {
      finishClockEntrance(for: panel)
    } else {
      let entranceDuration: TimeInterval = 0.42
      host.wantsLayer = true
      var perspective = CATransform3DIdentity
      perspective.m34 = -1 / 450
      let tilted = CATransform3DRotate(perspective, 0.48, 1, 0, 0)
      let turn = CABasicAnimation(keyPath: "transform")
      turn.fromValue = NSValue(caTransform3D: CATransform3DScale(tilted, 0.82, 0.82, 1))
      turn.toValue = NSValue(caTransform3D: CATransform3DIdentity)
      turn.duration = entranceDuration
      turn.timingFunction = CAMediaTimingFunction(name: .easeOut)
      host.layer?.add(turn, forKey: "clockEntrance")
      NSAnimationContext.runAnimationGroup { context in
        context.duration = entranceDuration
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().setFrame(target, display: true)
        panel.animator().alphaValue = 1
      }
      // Finalize the frame even if AppKit suppresses the window animation.
      DispatchQueue.main.asyncAfter(deadline: .now() + entranceDuration) { [weak self, weak panel] in
        guard let self, let panel, self.clockPanel === panel else { return }
        panel.setFrame(target, display: true)
        panel.alphaValue = 1
        if faceStart == nil { self.finishClockEntrance(for: panel) }
      }
      if let faceStart {
        let elapsed = ProcessInfo.processInfo.systemUptime - faceStart
        let remaining = max(entranceDuration, ClockFaceMotion.duration - elapsed)
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self, weak panel] in
          guard let panel else { return }
          self?.finishClockEntrance(for: panel)
        }
      }
    }
  }

  private func finishClockEntrance(for panel: NonActivatingPanel) {
    guard clockPanel === panel else { return }
    clockHasEntered = true
    if !panel.frame.contains(NSEvent.mouseLocation) { scheduleClockEnd() }
  }

  private func setClockHovered(_ hovered: Bool) {
    guard clockPanel != nil else { return }
    if hovered {
      if let deadline = clockDeadline {
        clockRemaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
      }
      clockEnd?.cancel()
      clockEnd = nil
      clockDeadline = nil
    } else {
      scheduleClockEnd()
    }
  }

  private func scheduleClockEnd() {
    guard clockHasEntered, clockEnd == nil, let panel = clockPanel else { return }
    clockDeadline = ProcessInfo.processInfo.systemUptime + clockRemaining
    let end = DispatchWorkItem { [weak self, weak panel] in
      guard let self, let panel, self.clockPanel === panel else { return }
      self.dismissClock(animated: true)
    }
    clockEnd = end
    DispatchQueue.main.asyncAfter(deadline: .now() + clockRemaining, execute: end)
  }

  private func dismissClock(animated: Bool) {
    clockEnd?.cancel()
    clockEnd = nil
    clockDeadline = nil
    guard let panel = clockPanel else { return }
    clockPanel = nil
    if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      panel.ignoresMouseEvents = true
      let exitDuration: TimeInterval = 0.28
      NSAnimationContext.runAnimationGroup { context in
        context.duration = exitDuration
        panel.animator().alphaValue = 0
        panel.animator().setFrame(panel.frame.offsetBy(dx: 0, dy: 32), display: true)
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + exitDuration) { panel.close() }
    } else {
      panel.close()
    }
  }
}

struct EdgeAccentView: View {
  let color: Color

  var body: some View {
    Canvas { context, size in
      let width = min(22, min(size.height, size.width) / 9)
      let rect = CGRect(origin: .zero, size: size).insetBy(dx: width / 4, dy: width / 4)
      var glow = context
      glow.addFilter(.blur(radius: width / 2))
      glow.stroke(Path(rect), with: .color(color.opacity(0.57)), lineWidth: width)
      context.stroke(Path(rect), with: .color(color.opacity(0.48)), lineWidth: width / 4)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

struct VisualClockCard: View {
  let alert: BoundaryAlert
  let settings: VisualAlertSettings
  let stageColor: Color
  var faceStart: TimeInterval? = nil
  @Environment(\.colorSchemeContrast) private var contrast

  private static let inset: CGFloat = 8
  private static let detailsHeight: CGFloat = 74

  static func nominalSize(for style: VisualAlertSettings.ClockStyle) -> CGSize {
    CGSize(width: style.isDial ? 236 : 268, height: faceHeight(for: style) + detailsHeight + 3 * inset)
  }

  private static func faceHeight(for style: VisualAlertSettings.ClockStyle) -> CGFloat {
    style.isDial ? 202 : 110
  }

  private var heading: String {
    alert.stageBadge == alert.title ? alert.title : "\(alert.stageBadge) · \(alert.title)"
  }

  private var additionalRange: String {
    alert.body.contains(alert.rangeText) ? "" : alert.rangeText
  }

  var body: some View {
    let palette = ClockPalette(settings: settings, stageColor: stageColor, highContrast: contrast == .increased)
    let nominal = Self.nominalSize(for: settings.style)
    let faceHeight = Self.faceHeight(for: settings.style)
    let faceWidth = settings.style.isDial ? faceHeight : nominal.width - 2 * Self.inset
    GeometryReader { geometry in
      let scale = min(geometry.size.width / nominal.width, geometry.size.height / nominal.height)
      VStack(spacing: Self.inset) {
        clockFace(palette)
          .frame(width: faceWidth, height: faceHeight)
        VStack(spacing: 3) {
          Text(heading)
            .font(.system(size: 15, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
          Text(alert.body)
            .font(.system(size: 12))
            .lineLimit(2)
            .multilineTextAlignment(.center)
          if !additionalRange.isEmpty {
            Text(additionalRange)
              .font(.system(size: 11, design: .monospaced))
              .foregroundStyle(palette.ink.opacity(0.8))
          }
        }
        .foregroundStyle(palette.ink)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .frame(height: Self.detailsHeight)
        .background(palette.body, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
          RoundedRectangle(cornerRadius: 12).strokeBorder(palette.accent.opacity(0.48), lineWidth: 1)
        }
      }
      .padding(Self.inset)
      .frame(width: nominal.width, height: nominal.height)
      .scaleEffect(scale)
      .frame(width: geometry.size.width, height: geometry.size.height)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("作息时钟 \(alert.clockTime.descriptionText)，\(heading)，\(alert.body) \(additionalRange)")
  }

  @ViewBuilder
  private func clockFace(_ palette: ClockPalette) -> some View {
    if let faceStart {
      AnimatedClockFace(time: alert.clockTime, settings: settings, palette: palette, startedAt: faceStart)
    } else {
      VisualClockFace(time: alert.clockTime, settings: settings, palette: palette, motion: .settled)
    }
  }
}

private struct AnimatedClockFace: View {
  let time: TimeOfDay
  let settings: VisualAlertSettings
  let palette: ClockPalette
  let startedAt: TimeInterval
  // Select the SwiftUI property wrapper on Command Line Tools without the State macro plugin.
  private typealias ViewState = State<TimeInterval?>
  @ViewState private var elapsed: TimeInterval? = nil

  var body: some View {
    let currentElapsed = elapsed ?? (ProcessInfo.processInfo.systemUptime - startedAt)
    VisualClockFace(time: time, settings: settings, palette: palette,
                    motion: ClockFaceMotion(elapsed: currentElapsed))
      .task(id: startedAt) {
        // Drive only the brief entrance, even when the AppKit host is inactive.
        while !Task.isCancelled {
          let currentElapsed = ProcessInfo.processInfo.systemUptime - startedAt
          elapsed = currentElapsed
          let remaining = ClockFaceMotion.duration - currentElapsed
          guard remaining > 0 else { return }
          do {
            try await Task.sleep(for: .seconds(min(1.0 / 60, remaining)))
          } catch {
            return
          }
        }
      }
  }
}

struct ClockFaceMotion {
  static let duration: TimeInterval = 1.15
  static let settled = Self(elapsed: duration)
  private let entryProgress: Double

  init(elapsed: TimeInterval) {
    entryProgress = min(max(elapsed / Self.duration, 0), 1)
  }

  var flipProgress: Double {
    min(max((entryProgress - 0.35) / 0.60, 0), 1)
  }

  var dialSweepDegrees: Double {
    let progress = min(max((entryProgress - 0.25) / 0.75, 0), 1)
    let remaining = progress - 1
    let overshoot = 1.70158
    let eased = 1 + (overshoot + 1) * remaining * remaining * remaining + overshoot * remaining * remaining
    return -42 * (1 - eased)
  }
}

struct VisualClockFace: View {
  let time: TimeOfDay
  let settings: VisualAlertSettings
  let palette: ClockPalette
  let motion: ClockFaceMotion

  var body: some View {
    GeometryReader { geometry in
      let unit = min(geometry.size.width, geometry.size.height)
      let shell: AnyShape = settings.style.isDial
        ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: unit * 0.16))
      ZStack {
        shell
          .fill(.linearGradient(colors: [palette.body, palette.body.opacity(0.84)],
                                startPoint: .topLeading, endPoint: .bottomTrailing))
          .shadow(color: .black.opacity(0.36), radius: 6, y: 4)
        shell.stroke(palette.accent.opacity(0.60), lineWidth: 1)
        if settings.style.isDial {
          DialFace(time: time, roman: settings.style == .roman, palette: palette,
                   sweepDegrees: motion.dialSweepDegrees)
            .padding(unit * 0.095)
        } else {
          digitalFace(palette, unit: unit)
            .padding(unit * 0.12)
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("作息时钟 \(time.descriptionText)")
  }

  @ViewBuilder
  private func digitalFace(_ palette: ClockPalette, unit: CGFloat) -> some View {
    if settings.style == .panel {
      Text(time.descriptionText)
        .font(.system(size: unit * 0.4, weight: .semibold, design: .monospaced))
        .lineLimit(1).minimumScaleFactor(0.5)
        .foregroundStyle(palette.ink)
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.face, in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .bottom) {
          Capsule().fill(palette.accent).frame(height: 2).padding(.horizontal, 9).padding(.bottom, 6)
        }
    } else {
      let minutesPerDay = 24 * 60
      let previous = (time.totalMinutes + minutesPerDay - 1) % minutesPerDay
      HStack(spacing: 5) {
        FlipTile(value: time.hour, previous: previous / 60, progress: motion.flipProgress,
                 palette: palette, unit: unit)
        FlipTile(value: time.minute, previous: previous % 60, progress: motion.flipProgress,
                 palette: palette, unit: unit)
      }
    }
  }
}

private struct FlipTile: View {
  let value: Int
  let previous: Int
  let progress: Double
  let palette: ClockPalette
  let unit: CGFloat

  var body: some View {
    GeometryReader { geometry in
      let halfHeight = geometry.size.height / 2
      ZStack {
        palette.face
        if value == previous || progress >= 0.999 {
          digits(value)
        } else if progress < 0.5 {
          let fold = cos(progress * .pi)
          half(value, height: halfHeight, alignment: .top, brightness: 0.92)
          half(previous, height: halfHeight, alignment: .bottom, brightness: 0.95)
          half(previous, height: halfHeight, alignment: .top, brightness: 0.65 + 0.35 * fold)
            .scaleEffect(x: 1, y: fold, anchor: .center)
        } else {
          let unfold = sin((progress - 0.5) * .pi)
          half(value, height: halfHeight, alignment: .top, brightness: 0.98)
          half(previous, height: halfHeight, alignment: .bottom, brightness: 0.65)
          half(value, height: halfHeight, alignment: .bottom, brightness: 0.72 + 0.28 * unfold)
            .scaleEffect(x: 1, y: unfold, anchor: .center)
        }
        Rectangle().fill(palette.body.opacity(0.6)).frame(height: 1)
      }
      .clipShape(RoundedRectangle(cornerRadius: unit * 0.09))
    }
  }

  private func digits(_ value: Int) -> some View {
    Text(String(format: "%02d", value))
      .font(.system(size: unit * 0.43, weight: .bold, design: .monospaced))
      .lineLimit(1)
      .minimumScaleFactor(0.55)
      .foregroundStyle(palette.ink)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func half(_ value: Int, height: CGFloat, alignment: Alignment, brightness: Double) -> some View {
    digits(value)
      .opacity(brightness)
      .background(palette.face)
      .mask(alignment: alignment) { Rectangle().frame(height: height) }
  }
}

private struct DialFace: View {
  let time: TimeOfDay
  let roman: Bool
  let palette: ClockPalette
  let sweepDegrees: Double

  private let romanNumbers = ["XII", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X", "XI"]

  var body: some View {
    GeometryReader { geometry in
      let radius = min(geometry.size.width, geometry.size.height) / 2
      let minuteAngle = Double(time.minute) * 6 + sweepDegrees
      let hourAngle = Double(time.hour % 12) * 30 + minuteAngle / 12
      ZStack {
        Circle().fill(palette.face)
        Circle().strokeBorder(palette.accent.opacity(0.65), lineWidth: 1)
        ForEach(0..<60, id: \.self) { tick in
          Capsule().fill(palette.ink.opacity(tick.isMultiple(of: 5) ? 0.88 : 0.35))
            .frame(width: tick.isMultiple(of: 5) ? 1.5 : 0.8, height: radius * 0.08)
            .offset(y: -radius * 0.89)
            .rotationEffect(.degrees(Double(tick) * 6))
        }
        ForEach(0..<12, id: \.self) { hour in
          let angle = Double(hour) * .pi / 6
          Text(roman ? romanNumbers[hour] : String(hour == 0 ? 12 : hour))
            .font(.system(size: radius * 0.17, weight: .semibold, design: roman ? .serif : .rounded))
            .foregroundStyle(palette.ink)
            .offset(x: sin(angle) * radius * 0.68, y: -cos(angle) * radius * 0.68)
        }
        Text(time.descriptionText)
          .font(.system(size: radius * 0.14, weight: .medium, design: .monospaced))
          .foregroundStyle(palette.ink)
          .offset(y: radius * 0.32)
        hand(length: radius * 0.53, width: radius * 0.065, angle: hourAngle, color: palette.ink)
        hand(length: radius * 0.76, width: radius * 0.043, angle: minuteAngle, color: palette.ink)
        hand(length: radius * 0.80, width: radius * 0.02, angle: sweepDegrees, color: palette.accent)
        Circle().fill(palette.accent).frame(width: radius * 0.10)
      }
    }
  }

  private func hand(length: CGFloat, width: CGFloat, angle: Double, color: Color) -> some View {
    Capsule().fill(color).frame(width: width, height: length)
      .offset(y: -length / 2)
      .rotationEffect(.degrees(angle))
  }
}

struct ClockPalette {
  let body: Color
  let face: Color
  let ink: Color
  let accent: Color

  init(settings: VisualAlertSettings, stageColor: Color, highContrast: Bool = false) {
    if highContrast {
      body = Color(nsColor: .windowBackgroundColor)
      face = Color(nsColor: .textBackgroundColor)
      ink = .primary
      accent = .primary
      return
    }

    let colors: (String, String, String, String?) = switch settings.skin {
    case .graphite: ("252B36", "171B23", "F3F7FF", nil)
    case .ivory: ("EEE7DB", "FFF9EC", "372F2C", "8B5E45")
    case .vintageGold: ("58401C", "2D2117", "FFE2A1", "CD974A")
    case .cyberNeon: ("221933", "160D28", "EEEAFF", "F768D7")
    case .retroMatrix: ("203126", "13221A", "B2F89B", "62D272")
    case .oceanBlue: ("153B52", "0C2837", "C7F4FF", "4FBDDD")
    }
    body = WidgetPalette.color(fromHex: settings[.body].isEmpty ? colors.0 : settings[.body]) ?? .black
    face = WidgetPalette.color(fromHex: settings[.face].isEmpty ? colors.1 : settings[.face]) ?? .black
    ink = WidgetPalette.color(fromHex: settings[.ink].isEmpty ? colors.2 : settings[.ink]) ?? .white
    accent = WidgetPalette.color(fromHex: settings[.accent].isEmpty ? (colors.3 ?? "") : settings[.accent])
      ?? stageColor
  }
}

extension VisualAlertSettings.ClockStyle {
  var isDial: Bool { self == .mechanical || self == .roman }
}
