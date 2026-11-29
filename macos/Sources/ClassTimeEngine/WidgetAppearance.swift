import Foundation

public struct WidgetColors: Equatable, Sendable {
  public enum Field: String, CaseIterable, Sendable {
    case focusColor, restColor, longRestColor, lunchColor
    case barBackground, ringBackground, trackColor, inkColor
  }

  private var overrides: [Field: String] = [:]

  public init() {}

  public subscript(field: Field) -> String {
    get { overrides[field] ?? "" }
    set { overrides[field] = isValidHexColor(newValue) ? newValue.uppercased() : nil }
  }
}

public struct WidgetStyle: Equatable, Sendable {
  public enum BarStyle: String, CaseIterable, Sendable {
    case classic, blocks
    case fineLine = "fine_line"
  }

  public enum RingStyle: String, CaseIterable, Sendable {
    case classic, instrument
    case roundedSquare = "rounded_square"
  }

  public enum RingReadout: String, CaseIterable, Sendable {
    case remaining, progress
    case endTime = "end_time"
  }

  public enum ScreenEdgeStyle: String, CaseIterable, Sendable {
    case solid
    case doubleRail = "double_rail"
    case softLine = "soft_line"
  }

  public var barStyle: BarStyle = .classic
  public var barLengthDip = PresentationSettings.defaultBarLength
  public var barThicknessDip = 0
  public var barCornerDip = -1
  public var barGapDip = 5
  public var ringStyle: RingStyle = .classic
  public var ringReadout: RingReadout = .remaining
  public var ringDiameterDip = 156
  public var ringStrokeDip = 7
  public var screenEdgeStyle: ScreenEdgeStyle = .solid
  public var screenEdgeThickness = PresentationSettings.defaultScreenEdgeThickness
  public var screenEdgeInsetDip = 0
  public var screenEdgeColors: PresentationSettings.ScreenEdgeColors = .schedule
  public var screenEdgeGradient = true
  public var screenEdgeHighlight = true
  public var colors = WidgetColors()

  public init() {}

  public func barThickness(vertical: Bool) -> Int {
    barThicknessDip == 0 ? (vertical ? 34 : 32) : barThicknessDip
  }

  public func barCorner(vertical: Bool) -> Double {
    let radius = Double(barThickness(vertical: vertical)) / 2
    return barCornerDip == -1 ? radius : min(radius, Double(barCornerDip))
  }

  public mutating func resetShape(_ view: PresentationSettings.ViewMode) {
    let defaults = WidgetStyle()
    switch view {
    case .bar:
      barStyle = defaults.barStyle
      barLengthDip = defaults.barLengthDip
      barThicknessDip = defaults.barThicknessDip
      barCornerDip = defaults.barCornerDip
      barGapDip = defaults.barGapDip
    case .ring:
      ringStyle = defaults.ringStyle
      ringReadout = defaults.ringReadout
      ringDiameterDip = defaults.ringDiameterDip
      ringStrokeDip = defaults.ringStrokeDip
    case .screenEdge:
      screenEdgeStyle = defaults.screenEdgeStyle
      screenEdgeThickness = defaults.screenEdgeThickness
      screenEdgeInsetDip = defaults.screenEdgeInsetDip
      screenEdgeColors = defaults.screenEdgeColors
      screenEdgeGradient = defaults.screenEdgeGradient
      screenEdgeHighlight = defaults.screenEdgeHighlight
    }
  }
}

public struct WidgetOutfit: Equatable, Sendable, Identifiable {
  public struct ID: Hashable, Sendable {
    // Windows compares saved names by their UTF-8 bytes.
    private let bytes: Data

    public init(name: String) {
      bytes = Data(name.utf8)
    }
  }

  public static let maxSaved = 32
  public static let maxNameLength = 36
  // The Windows configuration reader accepts longer pasted names within this UTF-8 limit.
  public static let maxStoredNameBytes = 4 * maxNameLength

  public var id: ID { ID(name: name) }
  public var name: String
  public var view: PresentationSettings.ViewMode
  public var style: WidgetStyle

  public init(name: String, view: PresentationSettings.ViewMode, style: WidgetStyle) {
    self.name = name
    self.view = view
    self.style = style
  }

  public static func == (lhs: WidgetOutfit, rhs: WidgetOutfit) -> Bool {
    lhs.id == rhs.id && lhs.view == rhs.view && lhs.style == rhs.style
  }

  public static func cleanedName(_ name: String) -> String? {
    let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty, cleaned.utf8.count <= maxStoredNameBytes,
          cleaned.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil else {
      return nil
    }
    return cleaned
  }

  public func applying(to presentation: PresentationSettings) -> PresentationSettings {
    var result = presentation
    result.view = view
    result.style = style
    return result
  }
}
