import ClassTimeEngine
import SwiftUI

struct VisualAlertOptions: View {
  @ObservedObject var viewModel: SettingsViewModel
  @ObservedObject private var services = Services.shared
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let config = services.config
    let settings = viewModel.effectiveVisualAlertSettings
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
          Button("测试视觉提醒") {
            viewModel.commitWidgetStyle()
            viewModel.commitVisualAlertColors()
            viewModel.visualFeedback = viewModel.onTestVisual()
          }
            .adaptiveGlassButton(prominent: true)
          if !viewModel.visualFeedback.isEmpty {
            Text(viewModel.visualFeedback).font(.caption).foregroundStyle(.secondary)
          }
        }
      }

      if settings.dropClockAlert { clockOptions() }
      colorOptions(settings)
    }
  }

  private func update(_ change: (inout VisualAlertSettings) -> Void) {
    services.updateNotifications { change(&$0.visuals) }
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

  private func colorOptions(_ settings: VisualAlertSettings) -> some View {
    let field = viewModel.selectedVisualAlertColor
    let value = settings[field]
    let custom = Binding(
      get: { !viewModel.effectiveVisualAlertSettings[field].isEmpty },
      set: { setCustomColor($0, for: field) }
    )
    return SettingsCard {
      VStack(alignment: .leading, spacing: 10) {
        Text("提醒配色").font(.headline)
        Picker("选择要调整的颜色", selection: $viewModel.selectedVisualAlertColor) {
          ForEach(VisualAlertSettings.ColorField.allCases, id: \.self) { choice in
            Text(choice.title).tag(choice)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        AlignedToggleRow(title: "自定义该项颜色", description: "关闭时自动跟随当前皮肤或当前时段颜色",
                         isOn: custom)
        Text(value.isEmpty ? field.defaultHint : "当前使用自定义颜色 #\(value)")
          .font(.callout).foregroundStyle(.secondary)
        if !value.isEmpty { colorEditor(field) }
        Button("恢复默认颜色", action: viewModel.resetVisualAlertColors)
      }
    }
  }

  private func colorEditor(_ field: VisualAlertSettings.ColorField) -> some View {
    let hex = Binding(
      get: { viewModel.effectiveVisualAlertSettings[field] },
      set: { value in
        guard isEditingColor(field), !viewModel.effectiveVisualAlertSettings[field].isEmpty,
              isValidHexColor(value) else { return }
        viewModel.editVisualAlertColor(field, hex: value, debounce: true)
      }
    )
    return HStack(spacing: 12) {
      ColorPicker("打开取色器", selection: Binding(
        get: { WidgetPalette.color(fromHex: hex.wrappedValue) ?? .primary },
        set: { hex.wrappedValue = WidgetPalette.hexString(from: $0) }
      ), supportsOpacity: false)
      .accessibilityLabel("\(field.title)取色器")
      HexColorInput(title: field.title, value: hex)
        .frame(width: 96)
        .id(field)
      Spacer()
    }
  }

  private func isEditingColor(_ field: VisualAlertSettings.ColorField) -> Bool {
    viewModel.selectedSection == .visualAlerts && viewModel.selectedVisualAlertColor == field
  }

  private func setCustomColor(_ enabled: Bool, for field: VisualAlertSettings.ColorField) {
    guard isEditingColor(field) else { return }
    let settings = viewModel.effectiveVisualAlertSettings
    let isCustom = !settings[field].isEmpty
    guard enabled != isCustom else { return }
    if enabled {
      let now = nowClock()
      let kind = evaluate(services.plan(for: now).segments, now: now).current?.kind ?? .focus
      let highContrast = contrast == .increased
      let stageColor = WidgetPalette.configuredColor(
        kind, colors: services.config.presentation.style.colors, highContrast: highContrast
      )
      let palette = ClockPalette(settings: settings, stageColor: stageColor)
      let appearance = WidgetPalette.appearance(colorScheme, highContrast: highContrast)
      let hex = WidgetPalette.hexString(from: field.defaultColor(palette, stageColor), appearance: appearance)
      if !hex.isEmpty { viewModel.editVisualAlertColor(field, hex: hex, debounce: false) }
    } else {
      viewModel.editVisualAlertColor(field, hex: "", debounce: false)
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
    case .ink: return "数字 / 指针"
    case .accent: return "强调色"
    case .flash: return "闪光"
    }
  }

  var defaultHint: String {
    switch self {
    case .body: return "默认跟随所选皮肤的机身色，深浅色会自动适配高光与立体侧壁。"
    case .face: return "默认跟随所选皮肤的盘面色，控制翻页数字牌面与机械表盘底色。"
    case .ink: return "默认按盘面与皮肤匹配数字、刻度、指针与文字颜色。"
    case .accent: return "默认跟随到点时所处时段的颜色，控制冒号、秒针、灯带与徽标。"
    case .flash: return "默认跟随到点时所处时段的颜色，控制四边柔光呼吸光带。"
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
