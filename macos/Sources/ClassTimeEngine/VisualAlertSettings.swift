public struct VisualAlertSettings: Equatable, Sendable {
  public enum ClockStyle: String, CaseIterable, Sendable {
    case digital = "digital_3d"
    case mechanical = "mechanical_3d"
    case panel = "panel_3d"
    case roman = "roman_3d"
  }

  public enum Position: String, CaseIterable, Sendable {
    case topCenter = "top_center"
    case topRight = "top_right"
    case topLeft = "top_left"
  }

  public enum Skin: String, CaseIterable, Sendable {
    case graphite, ivory
    case vintageGold = "vintage_gold"
    case cyberNeon = "cyber_neon"
    case retroMatrix = "retro_matrix"
    case oceanBlue = "ocean_blue"
  }

  public enum ColorField: String, CaseIterable, Sendable {
    case body = "dropClockBodyColor"
    case face = "dropClockFaceColor"
    case ink = "dropClockTextColor"
    case accent = "dropClockAccentColor"
    case flash = "screenEdgeFlashColor"
  }

  public var screenEdgeFlash = false
  public var dropClockAlert = false
  public var style: ClockStyle = .digital
  public var position: Position = .topCenter
  public var skin: Skin = .graphite
  public var scalePercent = 100
  public var holdSeconds = 4
  private var colors: [ColorField: String] = [:]

  public init() {}

  public var hasEnabledEffect: Bool { screenEdgeFlash || dropClockAlert }

  public subscript(field: ColorField) -> String {
    get { colors[field] ?? "" }
    set { colors[field] = isValidHexColor(newValue) ? newValue.uppercased() : nil }
  }

  public mutating func resetColors() {
    colors.removeAll()
  }
}
