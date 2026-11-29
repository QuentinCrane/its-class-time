import ClassTimeEngine
import SwiftUI

struct VisualAlertOptions: View {
  @ObservedObject var viewModel: SettingsViewModel
  @ObservedObject private var services = Services.shared
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let config = services.config
    let settings = config.notifications.visuals
    let now = nowClock()
    let snapshot = evaluate(services.plan(for: now).segments, now: now)
    let alert = BoundaryAlert.preview(snapshot: snapshot, now: now)
    let stageColor = WidgetPalette.configuredColor(
      alert.accentKind, colors: config.presentation.style.colors, highContrast: false
    )
    let flashColor = contrast == .increased
      ? Color.primary : WidgetPalette.color(fromHex: settings[.flash]) ?? stageColor
    VStack(alignment: .leading, spacing: 12) {
      if !services.settingsWriteError.isEmpty {
        Text(services.settingsWriteError).foregroundStyle(.orange)
      }
      SettingsCard {
        VStack(alignment: .leading, spacing: 12) {
          Text("到点效果").font(.headline)
          Toggle("全屏边缘闪光提醒", isOn: binding(\.screenEdgeFlash))
          Text("到点时在目标显示器四边发出 3 次柔和阶段色呼吸光带，鼠标点击完全穿透。")
            .font(.caption).foregroundStyle(.secondary)
          Toggle("掉落 3D 放大时钟提醒", isOn: binding(\.dropClockAlert))
          Text("系统通知获准投递后显示已开启的效果。暂停提醒时，作息继续运行。")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      SettingsCard {
        VStack(alignment: .leading, spacing: 12) {
          Text("预览与测试").font(.headline)
          if settings.hasEnabledEffect {
            ZStack {
              RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.065))
              if settings.screenEdgeFlash {
                EdgeAccentView(color: flashColor, maximumDepth: 12)
                  .clipShape(RoundedRectangle(cornerRadius: 10))
              }
              if settings.dropClockAlert {
                let size = VisualClockCard.nominalSize(for: settings.style)
                let factor = (settings.style.isDial ? 0.53 : 0.65) * CGFloat(settings.scalePercent) / 100
                VisualClockCard(alert: alert, settings: settings, stageColor: stageColor)
                  .frame(width: size.width * factor, height: size.height * factor)
                  .padding(7)
                  .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: settings.position.alignment)
              }
            }
            .frame(height: settings.dropClockAlert ? 220 : 164)
          }
          Button("测试视觉提醒") { viewModel.visualFeedback = viewModel.onTestVisual() }
            .adaptiveGlassButton(prominent: true)
            .disabled(!settings.hasEnabledEffect)
          if !viewModel.visualFeedback.isEmpty {
            Text(viewModel.visualFeedback).font(.caption).foregroundStyle(.secondary)
          }
        }
      }

      if settings.dropClockAlert { clockOptions() }
      if settings.hasEnabledEffect { colorOptions(settings, stageColor: stageColor) }
    }
  }

  private func update(_ change: (inout VisualAlertSettings) -> Void) {
    var next = services.config.notifications
    change(&next.visuals)
    services.updateNotifications(next)
  }

  private func binding<T>(_ field: WritableKeyPath<VisualAlertSettings, T>) -> Binding<T> {
    Binding(get: { services.config.notifications.visuals[keyPath: field] },
            set: { value in update { $0[keyPath: field] = value } })
  }

  private func clockOptions() -> some View {
    SettingsCard {
      VStack(alignment: .leading, spacing: 12) {
        Text("放大时钟").font(.headline)
        Picker("3D 时钟样式", selection: binding(\.style)) {
          Text("翻页数字").tag(VisualAlertSettings.ClockStyle.digital)
          Text("机械表盘").tag(VisualAlertSettings.ClockStyle.mechanical)
          Text("电子面板").tag(VisualAlertSettings.ClockStyle.panel)
          Text("罗马表盘").tag(VisualAlertSettings.ClockStyle.roman)
        }
        Picker("时钟大小", selection: binding(\.scalePercent)) {
          ForEach([75, 100, 125], id: \.self) { Text("\($0)%").tag($0) }
        }
        Picker("停留时间", selection: binding(\.holdSeconds)) {
          ForEach([2, 4, 8], id: \.self) { Text("\($0) 秒").tag($0) }
        }
        Picker("掉落位置", selection: binding(\.position)) {
          Text("顶部居中").tag(VisualAlertSettings.Position.topCenter)
          Text("右上角").tag(VisualAlertSettings.Position.topRight)
          Text("左上角").tag(VisualAlertSettings.Position.topLeft)
        }
        Picker("3D 时钟皮肤", selection: binding(\.skin)) {
          Text("深邃金属").tag(VisualAlertSettings.Skin.graphite)
          Text("象牙白瓷").tag(VisualAlertSettings.Skin.ivory)
          Text("复古金铜").tag(VisualAlertSettings.Skin.vintageGold)
          Text("霓虹赛博").tag(VisualAlertSettings.Skin.cyberNeon)
          Text("复古荧光").tag(VisualAlertSettings.Skin.retroMatrix)
          Text("海洋蔚蓝").tag(VisualAlertSettings.Skin.oceanBlue)
        }
      }
    }
  }

  private func colorOptions(_ settings: VisualAlertSettings, stageColor: Color) -> some View {
    SettingsCard {
      VStack(alignment: .leading, spacing: 10) {
        Text("提醒配色").font(.headline)
        if settings.dropClockAlert {
          Text("默认数字、指针和说明文字会随皮肤、盘面和机身颜色调整。")
            .font(.caption).foregroundStyle(.secondary)
        }
        ForEach(VisualAlertSettings.ColorField.allCases, id: \.self) { field in
          if field == .flash ? settings.screenEdgeFlash : settings.dropClockAlert {
            HStack {
              ColorPicker(field.title, selection: Binding(
                get: {
                  let current = services.config.notifications.visuals
                  let palette = ClockPalette(settings: current, stageColor: stageColor)
                  return WidgetPalette.color(fromHex: current[field]) ?? field.defaultColor(palette, stageColor)
                },
                set: { color in
                  let hex = WidgetPalette.hexString(from: color)
                  guard !hex.isEmpty else { return }
                  update { $0[field] = hex }
                }
              ), supportsOpacity: false)
              Spacer()
              Button("恢复默认") { update { $0[field] = "" } }
                .disabled(settings[field].isEmpty)
                .accessibilityLabel("恢复\(field.title)默认色")
            }
          }
        }
        Button("恢复默认颜色") { update { $0.resetColors() } }
      }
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

private extension VisualAlertSettings.ColorField {
  var title: String {
    switch self {
    case .body: return "机身"
    case .face: return "盘面"
    case .ink: return "数字与指针"
    case .accent: return "强调色"
    case .flash: return "闪光"
    }
  }

  func defaultColor(_ palette: ClockPalette, _ stageColor: Color) -> Color {
    switch self {
    case .body: return palette.body
    case .face: return palette.face
    case .ink: return palette.faceInk
    case .accent: return palette.accent
    case .flash: return stageColor
    }
  }
}
