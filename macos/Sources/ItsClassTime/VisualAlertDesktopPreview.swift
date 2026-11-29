import ClassTimeEngine
import SwiftUI

struct VisualAlertDesktopPreview: View {
  @Environment(\.colorSchemeContrast) private var contrast
  let presentation: PresentationSettings
  let snapshot: Snapshot
  let now: WallClock
  let alert: BoundaryAlert
  let settings: VisualAlertSettings
  let stageColor: Color

  var body: some View {
    DesktopPreviewFrame(menuBarMode: presentation.menuBarDisplay, snapshot: snapshot, now: now,
                        usesFullDisplay: settings.hasEnabledEffect && presentation.usesFullDisplay) { size in
      if settings.hasEnabledEffect {
        ZStack {
          if settings.screenEdgeFlash {
            let color = contrast == .increased
              ? Color.primary : WidgetPalette.color(fromHex: settings[.flash]) ?? stageColor
            EdgeAccentView(color: color, maximumDepth: 12)
          }
          if settings.dropClockAlert { clock(in: size) }
        }
        .frame(width: size.width, height: size.height)
      } else {
        Text("开启上方「全屏边缘闪光提醒」或「掉落 3D 放大时钟提醒」即可在此实时预览。")
          .font(.callout)
          .foregroundStyle(contrast == .increased ? Color(nsColor: .textColor) : .white.opacity(0.88))
          .multilineTextAlignment(.center)
          .padding(16)
      }
    }
  }

  @ViewBuilder
  private func clock(in size: CGSize) -> some View {
    let design = VisualClockCard.nominalSize(for: settings.style)
    let inset: CGFloat = 7
    let largestRatio: CGFloat = 1.25
    let base = min(settings.style.isDial ? 0.53 : 0.65,
                   (size.width - 2 * inset) / (design.width * largestRatio),
                   (size.height - 2 * inset) / (design.height * largestRatio))
    let scale = base * CGFloat(settings.scalePercent) / 100
    if scale > 0 {
      VisualClockCard(alert: alert, settings: settings, stageColor: stageColor)
        .frame(width: design.width * scale, height: design.height * scale)
        .padding(inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: settings.position.alignment)
    }
  }
}

private extension VisualAlertSettings.Position {
  var alignment: Alignment {
    switch self {
    case .topCenter: return .top
    case .topRight: return .topTrailing
    case .topLeft: return .topLeading
    }
  }
}
