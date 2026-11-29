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
          Text(previewCaption(settings, alert: alert, hasSegment: snapshot.current != nil || snapshot.next != nil))
            .font(.callout).foregroundStyle(.secondary)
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

  private func previewCaption(_ settings: VisualAlertSettings, alert: BoundaryAlert, hasSegment: Bool) -> String {
    let effect = if settings.dropClockAlert {
      "\(settings.style.title) · \(settings.scalePercent)% · \(settings.holdSeconds) 秒"
    } else {
      settings.screenEdgeFlash ? "仅边缘闪光" : "视觉提醒已关闭"
    }
    let detail = hasSegment ? "\(alert.body) · \(alert.rangeText)" : alert.body
    return "实时效果预览 · \(effect) · \(alert.stageBadge)（\(detail)）"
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
        clockStyleGallery()
        clockParameter("时钟大小", selection: binding(\.scalePercent),
                       choices: [("75%", 75), ("100%", 100), ("125%", 125)])
        clockParameter("停留时间", selection: binding(\.holdSeconds),
                       choices: [("2 秒", 2), ("4 秒", 4), ("8 秒", 8)])
        clockParameter("掉落位置", selection: binding(\.position),
                       choices: [("顶部居中", .topCenter), ("右上角", .topRight), ("左上角", .topLeft)])
        clockSkinGallery()
      }
    }
  }

  private func clockParameter<Value: Hashable>(
    _ title: String, selection: Binding<Value>, choices: [(label: String, value: Value)]
  ) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.callout)
      Picker(title, selection: selection) {
        ForEach(choices, id: \.value) { choice in
          Text(choice.label).tag(choice.value)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
    }
  }

  private func clockStyleGallery() -> some View {
    let selection = binding(\.style)
    let tiles = ForEach(VisualAlertSettings.ClockStyle.allCases, id: \.self) { style in
      let selected = selection.wrappedValue == style
      appearanceGalleryButton(style.title, selected: selected, action: {
        if selection.wrappedValue != style { selection.wrappedValue = style }
      }) {
        ClockStyleThumbnail(style: style)
          .overlay(alignment: .topTrailing) {
            if selected {
              Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
          }
      }
    }
    return VStack(alignment: .leading, spacing: 8) {
      Text("3D 时钟样式").font(.headline)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { tiles }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) { tiles }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("3D 时钟样式")
    }
  }

  private func clockSkinGallery() -> some View {
    let selection = binding(\.skin)
    let tiles = ForEach(VisualAlertSettings.Skin.allCases, id: \.self) { skin in
      let selected = selection.wrappedValue == skin
      appearanceGalleryButton(selected: selected, action: {
        if selection.wrappedValue != skin { selection.wrappedValue = skin }
      }) {
        HStack(spacing: 7) {
          ClockSkinSwatches(skin: skin)
          Text(skin.title)
            .font(.callout)
            .lineLimit(1)
          Image(systemName: "checkmark")
            .font(.system(size: 11, weight: .semibold))
            .opacity(selected ? 1 : 0)
            .accessibilityHidden(true)
        }
        .frame(minHeight: 22)
      }
      .accessibilityLabel(skin.title)
    }
    let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
    return VStack(alignment: .leading, spacing: 8) {
      Text("3D 时钟皮肤").font(.headline)
      LazyVGrid(columns: columns, spacing: 6) { tiles }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("3D 时钟皮肤")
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

private struct ClockSkinSwatches: View {
  let skin: VisualAlertSettings.Skin

  var body: some View {
    var sample = VisualAlertSettings()
    sample.skin = skin
    let palette = ClockPalette(settings: sample, stageColor: .accentColor)
    return HStack(spacing: 2) {
      swatch(palette.body)
      swatch(palette.face)
      swatch(palette.faceInk)
    }
    .accessibilityHidden(true)
  }

  private func swatch(_ color: Color) -> some View {
    Circle()
      .fill(color)
      .overlay { Circle().strokeBorder(.primary.opacity(0.28), lineWidth: 0.75) }
      .frame(width: 9, height: 9)
  }
}

private struct ClockStyleThumbnail: View {
  let style: VisualAlertSettings.ClockStyle
  @Environment(\.colorSchemeContrast) private var contrast

  private let surface = Color(nsColor: .windowBackgroundColor)
  private var outline: Color { .primary.opacity(contrast == .increased ? 1 : 0.57) }

  var body: some View {
    Group {
      switch style {
      case .digital:
        HStack(spacing: 4) {
          digits("09", width: 29)
          digits("20", width: 29)
        }
      case .mechanical: dial("12")
      case .panel: digits("09:20", width: 70)
      case .roman: dial("XII")
      }
    }
    .foregroundStyle(Color.primary)
    .frame(width: 96, height: 39)
    .accessibilityHidden(true)
  }

  private func digits(_ text: String, width: CGFloat) -> some View {
    Text(text)
      .font(.system(size: 16, weight: .semibold, design: .monospaced))
      .lineLimit(1)
      .frame(width: width, height: 27)
      .background(surface, in: RoundedRectangle(cornerRadius: 4))
      .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(outline) }
  }

  private func dial(_ numeral: String) -> some View {
    ZStack(alignment: .top) {
      Circle().fill(surface)
      Circle().strokeBorder(outline)
      Text(numeral)
        .font(.system(size: 8, weight: .semibold))
        .padding(.top, 4)
      Path { hands in
        hands.move(to: CGPoint(x: 12, y: 14))
        hands.addLine(to: CGPoint(x: 18, y: 19))
        hands.addLine(to: CGPoint(x: 25, y: 16))
      }
      .stroke(Color.primary, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
    }
    .frame(width: 36, height: 36)
  }
}

private extension VisualAlertSettings.ClockStyle {
  var title: String {
    switch self {
    case .digital: return "翻页数字"
    case .mechanical: return "机械表盘"
    case .panel: return "电子面板"
    case .roman: return "罗马表盘"
    }
  }
}

private extension VisualAlertSettings.Skin {
  var title: String {
    switch self {
    case .graphite: return "深邃金属"
    case .ivory: return "象牙白瓷"
    case .vintageGold: return "复古金铜"
    case .cyberNeon: return "霓虹赛博"
    case .retroMatrix: return "复古荧光"
    case .oceanBlue: return "海洋蔚蓝"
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
