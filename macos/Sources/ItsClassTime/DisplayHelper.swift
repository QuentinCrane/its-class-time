// 显示器识别、枚举与通用配色工具：
// 严格遵循 Apple AppKit 官方文档：NSScreen.screens.first 为系统主显示器（带菜单栏、原点 (0,0)），
// 不误用 NSScreen.main（其仅代表当前键盘焦点所在屏幕）。
import AppKit
import ClassTimeEngine
import ColorSync
import SwiftUI

private let displayUUIDPrefix = "display-uuid-"

struct DisplayChoice: Identifiable, Equatable {
  let id: String
  let label: String
  let isPrimary: Bool
  let frame: NSRect
  var legacyID: String? = nil

  func matches(_ savedID: String) -> Bool {
    id == savedID || legacyID == savedID ||
      (savedID.hasPrefix(displayUUIDPrefix) && id == savedID.lowercased())
  }
}

@MainActor
enum DisplayCatalog {
  /// 系统主显示器（带菜单栏、原点 (0, 0)）。
  static var primaryScreen: NSScreen? {
    NSScreen.screens.first
  }

  static func screenIdentifier(_ screen: NSScreen) -> String {
    if let number = displayNumber(screen) {
      return "display-\(number)"
    }
    return screen.localizedName
  }

  private static func displayNumber(_ screen: NSScreen) -> CGDirectDisplayID? {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
  }

  static func savedScreenIdentifier(_ screen: NSScreen) -> String {
    guard let number = displayNumber(screen), number != kCGNullDirectDisplay,
          let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
          CGDisplayGetDisplayIDFromUUID(uuid) == number,
          let value = CFUUIDCreateString(nil, uuid) else {
      return screenIdentifier(screen)
    }
    return displayUUIDPrefix + (value as String).lowercased()
  }

  static func findScreen(id: String) -> NSScreen? {
    let screens = NSScreen.screens
    if id.hasPrefix(displayUUIDPrefix) {
      let value = String(id.dropFirst(displayUUIDPrefix.count))
      guard let parsed = UUID(uuidString: value),
            let uuid = CFUUIDCreateFromString(nil, parsed.uuidString as CFString) else { return screens.first }
      let number = CGDisplayGetDisplayIDFromUUID(uuid)
      guard number != kCGNullDirectDisplay else { return screens.first }
      return screens.first { displayNumber($0) == number } ?? screens.first
    }
    guard !id.isEmpty else { return screens.first }
    return screens.first { screenIdentifier($0) == id } ?? screens.first
  }

  static func widgetFrame(_ screen: NSScreen, presentation: PresentationSettings) -> NSRect {
    presentation.usesFullDisplay ? screen.frame : screen.visibleFrame
  }

  static func panelBehavior(hideInFullscreen: Bool) -> NSWindow.CollectionBehavior {
    [.canJoinAllSpaces, .stationary, .ignoresCycle,
     hideInFullscreen ? .fullScreenNone : .fullScreenAuxiliary]
  }

  static func hasFullscreenWindow(on screen: NSScreen) -> Bool {
    guard NSApp?.isActive != true,
          let top = primaryScreen?.frame.maxY,
          let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
          ) as? [[String: Any]] else { return false }
    let frame = screen.frame
    let bounds = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
    let target = bounds.insetBy(dx: 2, dy: 2)
    let ownProcessID = ProcessInfo.processInfo.processIdentifier
    let normalLayer = Int(CGWindowLevelForKey(.normalWindow))
    // Quartz 已按从前到后的顺序返回可见窗口。
    for window in windows {
      guard window[kCGWindowLayer as String] as? Int == normalLayer,
            window[kCGWindowOwnerPID as String] as? Int32 != ownProcessID,
            (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
            let raw = window[kCGWindowBounds as String] as? [String: Any],
            let rect = CGRect(dictionaryRepresentation: raw as CFDictionary),
            !rect.intersection(bounds).isEmpty else { continue }
      return rect.contains(target)
    }
    return false
  }

  static func nearestScreen(to bounds: NSRect) -> NSScreen? {
    func distanceSquared(to screen: NSScreen) -> CGFloat {
      let frame = screen.frame
      let dx = max(0, frame.minX - bounds.maxX, bounds.minX - frame.maxX)
      let dy = max(0, frame.minY - bounds.maxY, bounds.minY - frame.maxY)
      return dx * dx + dy * dy
    }
    return NSScreen.screens.min {
      distanceSquared(to: $0) < distanceSquared(to: $1)
    }
  }

  static func enumerateDisplays() -> [DisplayChoice] {
    let screens = NSScreen.screens
    let primary = screens.first
    let primaryFrame = primary?.frame

    var choices: [DisplayChoice] = screens.enumerated().map { idx, screen in
      let isPrimary = (idx == 0)
      let id = savedScreenIdentifier(screen)
      let legacyID = screenIdentifier(screen)
      let frame = screen.frame
      let width = Int(frame.width.rounded())
      let height = Int(frame.height.rounded())
      let name = screen.localizedName.isEmpty ? "显示器 \(idx + 1)" : screen.localizedName
      var label = name
      if isPrimary {
        label += "（系统主屏）"
      }
      label += " · \(width) × \(height)"

      // AppKit 全局屏幕坐标系：X 向右递增，Y 向上递增。
      if !isPrimary, let pf = primaryFrame {
        if frame.maxX <= pf.minX {
          label += " · 主屏左侧"
        } else if frame.minX >= pf.maxX {
          label += " · 主屏右侧"
        } else if frame.minY >= pf.maxY {
          label += " · 主屏上方"
        } else if frame.maxY <= pf.minY {
          label += " · 主屏下方"
        }
      }

      return DisplayChoice(id: id, label: label, isPrimary: isPrimary, frame: frame,
                           legacyID: id == legacyID ? nil : legacyID)
    }

    choices.sort { lhs, rhs in
      if lhs.isPrimary != rhs.isPrimary { return lhs.isPrimary }
      return lhs.id < rhs.id
    }
    return choices
  }
}

struct RGBAColor: Equatable {
  var r: Double
  var g: Double
  var b: Double
  var a: Double

  var swiftUIColor: Color {
    Color(.sRGB, red: r, green: g, blue: b, opacity: a)
  }
}

struct ScreenEdgeColorStop {
  var position: Double
  var rgba: RGBAColor
}

struct ScreenEdgePalette {
  static let defaultTrack = RGBAColor(r: 100.0 / 255, g: 117.0 / 255, b: 137.0 / 255, a: 172.0 / 255)

  let track: RGBAColor
  private let stageColors: [SegmentKind: RGBAColor]

  @MainActor
  init(colors: WidgetColors, highContrast: Bool, colorScheme: ColorScheme) {
    let appearance = WidgetPalette.appearance(colorScheme, highContrast: highContrast)

    func resolved(_ color: NSColor) -> RGBAColor {
      var rgb: NSColor?
      if let appearance {
        appearance.performAsCurrentDrawingAppearance { rgb = color.usingColorSpace(.sRGB) }
      } else {
        rgb = color.usingColorSpace(.sRGB)
      }
      let value = rgb ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
      return RGBAColor(r: value.redComponent, g: value.greenComponent, b: value.blueComponent, a: 1)
    }

    let foreground = highContrast ? resolved(.labelColor) : nil
    if var ink = foreground {
      ink.a = 110.0 / 255
      track = ink
    } else if let custom = WidgetPalette.nsColor(fromHex: colors[.trackColor]) {
      track = resolved(custom)
    } else {
      track = Self.defaultTrack
    }

    stageColors = Dictionary(uniqueKeysWithValues: SegmentKind.allCases.map { kind in
      (kind, foreground ?? resolved(WidgetPalette.kindNSColor(kind, colors: colors)))
    })
  }

  func color(kind: SegmentKind?, elapsed: Bool) -> RGBAColor {
    var color = kind.flatMap { stageColors[$0] } ?? track
    if !elapsed {
      color.a = kind == nil ? floor(track.a * 255 / 2) / 255 : 112.0 / 255
    }
    return color
  }

  func stops(runs: [ScreenEdgeRun]) -> [ScreenEdgeColorStop] {
    buildScreenEdgeBlendStops(runs).map { stop in
      ScreenEdgeColorStop(position: stop.position, rgba: color(kind: stop.kind, elapsed: stop.elapsed))
    }
  }
}

extension WidgetPalette {
  @MainActor
  static func appearance(_ colorScheme: ColorScheme, highContrast: Bool) -> NSAppearance? {
    let dark = colorScheme == .dark
    let name: NSAppearance.Name = highContrast
      ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
      : (dark ? .darkAqua : .aqua)
    return NSAppearance(named: name)
  }

  static func parseHexRGB(_ hex: String) -> (r: Int, g: Int, b: Int)? {
    guard isValidHexColor(hex) else { return nil }
    let bytes = Array(hex.utf8)
    func nibble(_ c: UInt8) -> Int {
      if c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") { return Int(c - UInt8(ascii: "0")) }
      if c >= UInt8(ascii: "a") && c <= UInt8(ascii: "f") { return Int(c - UInt8(ascii: "a")) + 10 }
      return Int(c - UInt8(ascii: "A")) + 10
    }
    return (
      r: nibble(bytes[0]) * 16 + nibble(bytes[1]),
      g: nibble(bytes[2]) * 16 + nibble(bytes[3]),
      b: nibble(bytes[4]) * 16 + nibble(bytes[5])
    )
  }

  static func color(fromHex hex: String) -> Color? {
    guard let rgb = parseHexRGB(hex) else { return nil }
    return Color(
      .sRGB,
      red: Double(rgb.r) / 255.0,
      green: Double(rgb.g) / 255.0,
      blue: Double(rgb.b) / 255.0,
      opacity: 1.0
    )
  }

  static func nsColor(fromHex hex: String) -> NSColor? {
    guard let rgb = parseHexRGB(hex) else { return nil }
    return NSColor(
      srgbRed: CGFloat(rgb.r) / 255.0,
      green: CGFloat(rgb.g) / 255.0,
      blue: CGFloat(rgb.b) / 255.0,
      alpha: 1.0
    )
  }

  static func hexString(from color: Color, appearance: NSAppearance? = nil) -> String {
    guard let appearance else { return hexString(from: NSColor(color)) }
    var hex = ""
    appearance.performAsCurrentDrawingAppearance { hex = hexString(from: NSColor(color)) }
    return hex
  }

  static func hexString(from nsColor: NSColor) -> String {
    guard let converted = nsColor.usingColorSpace(.sRGB) else { return "" }
    let r = Int((max(0, min(1, converted.redComponent)) * 255.0).rounded())
    let g = Int((max(0, min(1, converted.greenComponent)) * 255.0).rounded())
    let b = Int((max(0, min(1, converted.blueComponent)) * 255.0).rounded())
    return String(format: "%02X%02X%02X", r, g, b)
  }

  @MainActor
  static func systemBackgroundHex() -> String {
    var resolved = NSColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 1.0)
    if let app = NSApp {
      app.effectiveAppearance.performAsCurrentDrawingAppearance {
        if let c = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) {
          resolved = c
        }
      }
    } else if let c = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) {
      resolved = c
    }
    return hexString(from: resolved)
  }

  static func screenEdgeColorAt(stops: [ScreenEdgeColorStop], position: Double) -> Color {
    guard !stops.isEmpty else { return .clear }
    if position <= stops[0].position {
      return stops[0].rgba.swiftUIColor
    }
    for i in 1..<stops.count {
      if position <= stops[i].position {
        let before = stops[i - 1]
        let after = stops[i]
        let dist = after.position - before.position
        let t = dist > 0 ? (position - before.position) / dist : 1.0
        let mixed = RGBAColor(
          r: before.rgba.r + (after.rgba.r - before.rgba.r) * t,
          g: before.rgba.g + (after.rgba.g - before.rgba.g) * t,
          b: before.rgba.b + (after.rgba.b - before.rgba.b) * t,
          a: before.rgba.a + (after.rgba.a - before.rgba.a) * t
        )
        return mixed.swiftUIColor
      }
    }
    return stops.last!.rgba.swiftUIColor
  }
}
