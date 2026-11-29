import QuartzCore
import SwiftUI

struct EdgeFlashMotion {
  let reduceMotion: Bool

  var duration: TimeInterval { reduceMotion ? 1.2 : 3 }

  func opacity(at elapsed: TimeInterval) -> Double {
    guard elapsed >= 0, elapsed < duration else { return 0 }
    if reduceMotion { return 155.0 / 255 }
    let progress = elapsed / duration
    let wave = sin(3 * .pi * progress)
    return (255 * wave * wave * (1 - 0.18 * progress)).rounded() / 255
  }

  func apply(to layer: CALayer) {
    layer.opacity = Float(opacity(at: 0))
    guard !reduceMotion else { return }

    let frameCount = 180
    let pulse = CAKeyframeAnimation(keyPath: "opacity")
    pulse.values = (0...frameCount).map { frame in
      opacity(at: duration * Double(frame) / Double(frameCount))
    }
    pulse.duration = duration
    pulse.calculationMode = .linear
    pulse.timingFunction = CAMediaTimingFunction(name: .linear)
    layer.add(pulse, forKey: "edgePulse")
  }
}

struct EdgeAccentView: View {
  let color: Color
  var maximumDepth: CGFloat = 76

  var body: some View {
    Canvas { context, size in
      let depth = min(maximumDepth, min(size.width, size.height) / 4)
      guard depth > 0 else { return }
      let bounds = CGRect(origin: .zero, size: size)
      let outside = corners(of: bounds)
      let inside = corners(of: bounds.insetBy(dx: depth, dy: depth))
      let gradient = edgeGradient(depth: depth)
      var edgeContext = context
      // Side paths share their diagonal boundaries. Copying keeps those pixels from accumulating opacity.
      edgeContext.blendMode = .copy
      for index in outside.indices {
        let next = (index + 1) % outside.count
        let path = Path { path in
          path.addLines([outside[index], outside[next], inside[next], inside[index]])
          path.closeSubpath()
        }
        edgeContext.fill(path, with: .linearGradient(
          gradient, startPoint: midpoint(outside[index], outside[next]),
          endPoint: midpoint(inside[index], inside[next])
        ), style: FillStyle(antialiased: false))
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func edgeGradient(depth: CGFloat) -> Gradient {
    let rim = min(4 / depth, 0.25)
    let rimStops = [
      Gradient.Stop(color: color.opacity(0.94), location: 0),
      Gradient.Stop(color: color.opacity(0.82), location: rim),
    ]
    let glowStops = (1...24).map { sample in
      let progress = CGFloat(sample) / 24
      let alpha = 0.80 * pow(1 - progress, 2.35)
      return Gradient.Stop(color: color.opacity(alpha), location: rim + (1 - rim) * progress)
    }
    return Gradient(stops: rimStops + glowStops)
  }

  private func corners(of rect: CGRect) -> [CGPoint] {
    [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
     CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
  }

  private func midpoint(_ first: CGPoint, _ second: CGPoint) -> CGPoint {
    CGPoint(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
  }
}
