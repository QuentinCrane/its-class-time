import Foundation

struct EdgeProgressHighlight {
  struct Sample {
    var boost = 0.0
    var core = 0.0
    var lip = 0.0
  }

  static let frameInterval: TimeInterval = 0.07
  static let steadyPhase = 0.65

  let head: Double
  let tailLength: Double
  let leadLength: Double
  var nearFrontLength: Double { max(2.5, thickness * 0.35) }
  private let headSpan: Double
  private let thickness: Double
  private let phase: Double
  private let flash: Double

  init(perimeter: Double, thickness: Double, progress: Double, phase: Double) {
    self.thickness = thickness
    head = perimeter * progress
    leadLength = max(2, thickness * 0.32)
    headSpan = max(6, thickness * 2.2)
    let minimumTail = max(24, headSpan + 4)
    tailLength = min(max(minimumTail, thickness * 9), max(minimumTail, perimeter * 0.14))
    self.phase = phase - floor(phase)
    let fromPeak = abs(self.phase - Self.steadyPhase)
    let flashDistance = min(fromPeak, 1 - fromPeak)
    flash = exp(-(flashDistance * flashDistance) / (2 * 0.13 * 0.13))
  }

  static func isVisible(enabled: Bool, highContrast: Bool, hasPlan: Bool, progress: Double) -> Bool {
    enabled && !highContrast && hasPlan && progress > 0.0001 && progress < 0.9999
  }

  static func desktopPhase(elapsed: TimeInterval?) -> Double {
    guard let elapsed else { return steadyPhase }
    return elapsed.truncatingRemainder(dividingBy: 2.35) / 2.35
  }

  static func previewOpacity(elapsed: TimeInterval?) -> Double {
    guard let elapsed else { return 1 }
    let beat = (elapsed / 0.68).truncatingRemainder(dividingBy: 2)
    let amount = 1 - abs(beat - 1)
    return 0.30 + 0.70 * (1 - cos(.pi * amount)) / 2
  }

  func sample(at position: Double) -> Sample {
    let distance = head - position
    guard distance >= -leadLength, distance <= tailLength else { return Sample() }
    if distance < 0 {
      let amount = 1 + distance / leadLength
      return Sample(lip: amount * amount * (0.38 + 0.24 * flash))
    }

    let pulse = 0.28 + 0.72 * flash
    let tail = 1 - distance / tailLength
    let activeSpan = headSpan * (0.75 + 0.45 * flash)
    let core = max(0, 1 - distance / activeSpan)
    var sample = Sample(boost: tail * tail * (0.45 + 0.55 * pulse), core: core * core * pulse)

    if phase <= 0.72 {
      let sweep = phase / 0.72
      let delta = distance - tailLength * (1 - sweep)
      let width = max(5, thickness * 1.35)
      let wave = sin(.pi * sweep) * exp(-(delta * delta) / (2 * width * width))
      sample.boost = max(sample.boost, 0.75 * wave)
      sample.core = max(sample.core, 0.85 * wave)
    }
    return sample
  }

  func crossOpacity(at fraction: Double, position: Double) -> Double {
    let distanceFromCenter = abs(2 * fraction - 1)
    let falloff = thickness <= 5 ? 0.55 : 0.80
    let opacity = max(0.20, 1 - falloff * distanceFromCenter * distanceFromCenter)
    let distance = head - position
    return distance >= 0 && distance <= nearFrontLength ? max(0.72, opacity) : opacity
  }
}
