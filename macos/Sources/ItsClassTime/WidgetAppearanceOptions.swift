import ClassTimeEngine
import SwiftUI

enum WidgetAppearanceSection: String, CaseIterable {
  case shape = "款式与尺寸"
  case palette = "皮肤与配色"
  case outfits = "套装"
}

@MainActor
final class OutfitNameDraft: ObservableObject, Identifiable {
  enum Operation {
    case create(view: PresentationSettings.ViewMode, style: WidgetStyle)
    case rename(String)
  }

  let id = UUID()
  let operation: Operation
  @Published var name: String
  @Published var error = ""

  var originalName: String? {
    if case .rename(let original) = operation { return original }
    return nil
  }

  init(operation: Operation) {
    self.operation = operation
    switch operation {
    case .create: name = ""
    case .rename(let original): name = original
    }
  }
}

struct WidgetAppearanceOptions: View {
  @ObservedObject var viewModel: SettingsViewModel
  @ObservedObject private var services = Services.shared
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let presentation = viewModel.effectivePreviewPresentation
    VStack(alignment: .leading, spacing: 12) {
      switch viewModel.appearanceSection {
      case .shape:
        shapeOptions(presentation)
      case .palette:
        paletteOptions(presentation.style.colors)
      case .outfits:
        outfitOptions(services.config.widgetOutfits, current: presentation)
      }
    }
    .sheet(item: $viewModel.outfitNameDraft) { draft in
      OutfitNameSheet(draft: draft, onSave: { viewModel.saveOutfit(draft) },
                      onCancel: { viewModel.outfitNameDraft = nil })
    }
    .alert("删除套装", isPresented: Binding(
      get: { viewModel.outfitRemovalConfirmation != nil },
      set: { if !$0 { viewModel.outfitRemovalConfirmation = nil } }
    ), presenting: viewModel.outfitRemovalConfirmation) { confirmation in
      Button("取消", role: .cancel) {}
        .keyboardShortcut(.defaultAction)
      Button("删除", role: .destructive) { viewModel.removeOutfit(confirmation) }
    } message: { confirmation in
      Text("删除「\(confirmation.outfit.name)」？当前组件外观会保留。")
    }
  }

  private func styleBinding<T>(_ field: WritableKeyPath<WidgetStyle, T>) -> Binding<T> {
    Binding(
      get: { viewModel.effectivePreviewPresentation.style[keyPath: field] },
      set: { value in viewModel.editWidgetStyle { $0[keyPath: field] = value } }
    )
  }

  private func styleGallery<Style: Hashable>(
    _ title: String, view: PresentationSettings.ViewMode,
    field: WritableKeyPath<WidgetStyle, Style>, choices: [(title: String, value: Style)]
  ) -> some View {
    let selection = styleBinding(field)
    let variants = choices.map { choice in
      var sample = WidgetStyle()
      if view == .bar { sample.barLengthDip = PresentationSettings.minBarLength }
      if view == .ring { sample.ringReadout = .progress }
      sample[keyPath: field] = choice.value
      return (title: choice.title, value: choice.value, style: sample)
    }
    let tiles = ForEach(variants, id: \.value) { variant in
      let selected = selection.wrappedValue == variant.value
      appearanceGalleryButton(variant.title, selected: selected, action: {
        if selection.wrappedValue != variant.value { selection.wrappedValue = variant.value }
      }) {
        WidgetAppearanceThumbnail(view: view, style: variant.style, now: WidgetExample.styleThumbnailNow)
          .frame(minWidth: 92, maxWidth: 116)
          .overlay(alignment: .topTrailing) {
            if selected {
              Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
          }
      }
    }
    return VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.headline)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { tiles }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 8)], spacing: 8) { tiles }
      }
    }
  }

  private func dimension(
    _ title: String, _ field: WritableKeyPath<WidgetStyle, Int>, _ range: ClosedRange<Int>,
    displayedValue: ((PresentationSettings) -> Int)? = nil
  ) -> some View {
    let value = Binding(
      get: {
        let presentation = viewModel.effectivePreviewPresentation
        return displayedValue?(presentation) ?? presentation.style[keyPath: field]
      },
      set: { next in viewModel.editWidgetStyle(debounce: true) { $0[keyPath: field] = next } }
    )
    return VStack(alignment: .leading, spacing: 4) {
      Text(title)
      HStack(spacing: 8) {
        Slider(
          value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
          in: Double(range.lowerBound)...Double(range.upperBound),
          step: 1
        )
        .accessibilityLabel(title)
        .accessibilityValue("\(value.wrappedValue) 点")
        WidgetDimensionInput(title: title, value: value, limits: range)
          .fixedSize()
        Text("pt").foregroundStyle(.secondary)
      }
    }
  }

  private func shapeOptions(_ presentation: PresentationSettings) -> some View {
    let style = presentation.style
    return SettingsCard {
      VStack(alignment: .leading, spacing: 12) {
        switch presentation.view {
        case .bar:
          styleGallery("长条样式", view: .bar, field: \.barStyle,
                       choices: [("经典分节", .classic), ("色块", .blocks), ("细线", .fineLine)])
          dimension("长条长度", \.barLengthDip, 240...1600) { $0.effectiveBarLength }
          dimension("长条厚度", \.barThicknessDip, 24...60) { $0.style.barThickness(vertical: $0.edge.isSide) }
          dimension("外壳圆角", \.barCornerDip, 0...30) { presentation in
            let style = presentation.style
            return style.barCornerDip < 0 ? Int(style.barCorner(vertical: presentation.edge.isSide)) : style.barCornerDip
          }
          dimension("分节间距", \.barGapDip, 0...16)
        case .ring:
          styleGallery("圆环样式", view: .ring, field: \.ringStyle,
                       choices: [("经典圆环", .classic), ("刻度仪表", .instrument), ("圆角方盘", .roundedSquare)])
          dimension("盘面大小", \.ringDiameterDip, 112...256)
          dimension("环线粗细", \.ringStrokeDip, 3...14)
          Picker("中心读数", selection: styleBinding(\.ringReadout)) {
            Text("剩余时间").tag(WidgetStyle.RingReadout.remaining)
            Text("进度百分比").tag(WidgetStyle.RingReadout.progress)
            Text("结束时间").tag(WidgetStyle.RingReadout.endTime)
          }
        case .screenEdge:
          styleGallery("边框样式", view: .screenEdge, field: \.screenEdgeStyle,
                       choices: [("实线", .solid), ("双轨", .doubleRail), ("柔光", .softLine)])
          dimension("边框粗细", \.screenEdgeThickness, 4...24)
          dimension("离屏幕边缘", \.screenEdgeInsetDip, 0...32)
          if presentation.scope == .allDay {
            Picker("全天配色", selection: styleBinding(\.screenEdgeColors)) {
              Text("按时段分色").tag(PresentationSettings.ScreenEdgeColors.schedule)
              Text("跟随当前时段").tag(PresentationSettings.ScreenEdgeColors.currentState)
            }
            if style.screenEdgeColors == .schedule {
              Toggle("平滑颜色交界", isOn: styleBinding(\.screenEdgeGradient))
            }
          }
          Toggle("高亮进度前沿", isOn: styleBinding(\.screenEdgeHighlight))
        }
        Button("恢复形态默认值") {
          viewModel.editWidgetStyle { $0.resetShape(presentation.view) }
        }
      }
    }
  }

  private func paletteOptions(_ colors: WidgetColors) -> some View {
    let highContrast = contrast == .increased
    let activeSkin = WidgetPresets.skins.first { $0.colors == colors }
    let summary = highContrast ? "macOS 增强对比度已启用，组件使用系统颜色。"
      : activeSkin.map { "当前使用 \($0.name)" } ?? "当前使用自定义配色"
    let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
    let edgePalette = ScreenEdgePalette(colors: colors, highContrast: highContrast, colorScheme: colorScheme)
    let selected = viewModel.selectedWidgetColor
    return VStack(alignment: .leading, spacing: 12) {
      SettingsCard {
        VStack(alignment: .leading, spacing: 10) {
          Text("组件皮肤").font(.headline)
          Text(summary).font(.callout).foregroundStyle(.secondary)
          LazyVGrid(columns: columns, spacing: 8) {
            ForEach(WidgetPresets.skins) { skin in
              appearanceGalleryButton(skin.name, selected: skin.id == activeSkin?.id, action: {
                viewModel.editWidgetStyle { $0.colors = skin.colors }
              }) {
                HStack(spacing: 3) {
                  ForEach(SegmentKind.allCases, id: \.self) { kind in
                    colorSwatch(WidgetPalette.configuredColor(kind, colors: skin.colors, highContrast: highContrast),
                                width: 15)
                  }
                }
              }
            }
          }
        }
      }
      SettingsCard {
        VStack(alignment: .leading, spacing: 10) {
          Text("逐项配色").font(.headline)
          LazyVGrid(columns: columns, spacing: 8) {
            ForEach(WidgetColors.Field.allCases, id: \.self) { field in
              appearanceGalleryButton(field.title, selected: field == selected, action: {
                viewModel.selectedWidgetColor = field
              }) {
                colorSwatch(field.swatchColor(colors, edgePalette: edgePalette, highContrast: highContrast), width: 26)
                  .frame(maxWidth: .infinity)
                  .overlay(alignment: .trailing) {
                    if field == selected {
                      Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                    }
                  }
              }
            }
          }
          .accessibilityElement(children: .contain)
          .accessibilityLabel("选择要调整的颜色")
          selectedColorEditor(selected, colors: colors, edgePalette: edgePalette, highContrast: highContrast)
        }
      }
    }
  }

  private func colorSwatch(_ color: Color, width: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: 4)
      .fill(color)
      .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.22)) }
      .frame(width: width, height: 17)
      .accessibilityHidden(true)
  }

  private func selectedColorEditor(
    _ field: WidgetColors.Field, colors: WidgetColors, edgePalette: ScreenEdgePalette, highContrast: Bool
  ) -> some View {
    let inherited = colors[field].isEmpty
    let effective = field.swatchColor(colors, edgePalette: edgePalette, highContrast: highContrast)
    let appearance = WidgetPalette.appearance(colorScheme, highContrast: highContrast)
    let value = inherited ? WidgetPalette.hexString(from: effective, appearance: appearance) : colors[field]
    let hex = Binding(
      get: { viewModel.effectivePreviewPresentation.style.colors[field] },
      set: { editColor($0, field: field, debounce: true) }
    )
    let picker = Binding(
      get: { WidgetPalette.color(fromHex: hex.wrappedValue) ?? effective },
      set: { color in
        let value = WidgetPalette.hexString(from: color)
        if !value.isEmpty { hex.wrappedValue = value }
      }
    )
    let adjustedInk = field == .inkColor && !highContrast && WidgetPalette.color(fromHex: colors[field]).map { ink in
      [.barBackground, .ringBackground].contains { WidgetPalette.ink(colors, background: $0) != ink }
    } == true
    let summary = field.title + (inherited ? " · 默认 #" : " · #") + value
      + (adjustedInk ? " · 对比度较低时自动换用可读文字" : "")

    return VStack(alignment: .leading, spacing: 8) {
      Text(summary).font(.callout).foregroundStyle(.secondary)
      HStack {
        ColorPicker("打开取色器", selection: picker, supportsOpacity: false)
          .accessibilityLabel("\(field.title)取色器")
        HexColorInput(title: field.title, value: hex)
          .frame(width: 96)
          .id(field)
        Spacer()
        Button("恢复所选颜色默认值") { editColor("", field: field, debounce: false) }
          .disabled(inherited)
          .accessibilityLabel("恢复\(field.title)默认颜色")
      }
    }
  }

  private func editColor(_ hex: String, field: WidgetColors.Field, debounce: Bool) {
    guard viewModel.selectedSection == .appearance, viewModel.appearanceSection == .palette,
          viewModel.selectedWidgetColor == field else { return }
    viewModel.editWidgetStyle(debounce: debounce) { $0.colors[field] = hex }
  }

  private func outfitOptions(_ saved: [WidgetOutfit], current: PresentationSettings) -> some View {
    let selected = saved.first { $0.name == viewModel.selectedOutfitName } ?? saved.first
    return VStack(spacing: 12) {
      SettingsCard {
        VStack(alignment: .leading, spacing: 10) {
          Text("内置套装").font(.headline)
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 8)], alignment: .leading) {
            ForEach(WidgetPresets.outfits) { outfit in
              appearanceGalleryButton(outfit.name, selected: current.view == outfit.view && current.style == outfit.style,
                                      action: { viewModel.applyOutfit(outfit) }) {
                WidgetAppearanceThumbnail(view: outfit.view, style: outfit.style)
              }
            }
          }
        }
      }
      SettingsCard {
        VStack(alignment: .leading, spacing: 10) {
          Text("个人套装").font(.headline)
          if let selected {
            Picker("已保存的套装", selection: Binding(
              get: { saved.first { $0.name == viewModel.selectedOutfitName }?.name ?? selected.name },
              set: { viewModel.selectedOutfitName = $0 }
            )) {
              ForEach(saved) { Text($0.name).tag($0.name) }
            }
            HStack(spacing: 8) {
              WidgetAppearanceThumbnail(view: selected.view, style: selected.style)
                .frame(width: 116)
              Text(outfitViewName(selected.view))
                .font(.callout)
                .foregroundStyle(Color.secondary)
              Spacer(minLength: 0)
            }
            HStack {
              Button("应用套装") { viewModel.applyOutfit(selected) }
              Button("重命名") { viewModel.outfitNameDraft = OutfitNameDraft(operation: .rename(selected.name)) }
              Button("删除", role: .destructive) {
                viewModel.requestOutfitRemoval(selected)
              }
            }
          } else {
            Text("还没有保存的套装")
              .font(.callout)
              .foregroundStyle(.secondary)
          }
          Button("保存当前套装", action: viewModel.beginSavingCurrentOutfit)
            .disabled(saved.count >= WidgetOutfit.maxSaved)
          if let notice = viewModel.outfitRemovalNotice {
            Label(notice.message, systemImage: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
              .font(.callout)
              .foregroundStyle(notice.isError ? Color.orange : Color.secondary)
          }
        }
      }
    }
    .foregroundStyle(Color.primary)
  }

  private func outfitViewName(_ mode: PresentationSettings.ViewMode) -> String {
    switch mode {
    case .bar: return "分节长条"
    case .ring: return "圆环"
    case .screenEdge: return "屏幕边框"
    }
  }
}

@MainActor
func appearanceGalleryButton<Graphic: View>(
  _ name: String, selected: Bool, action: @escaping () -> Void, @ViewBuilder graphic: () -> Graphic
) -> some View {
  appearanceGalleryButton(selected: selected, action: action) {
    VStack(spacing: 4) {
      graphic()
      Text(name)
        .font(.callout)
        .foregroundStyle(Color.primary)
    }
  }
}

@MainActor
func appearanceGalleryButton<Label: View>(
  selected: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> Label
) -> some View {
  Button(action: action) {
    label()
      .frame(maxWidth: .infinity)
      .padding(8)
      .background(
        selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.04),
        in: RoundedRectangle(cornerRadius: 9)
      )
      .contentShape(Rectangle())
  }
  .buttonStyle(.plain)
  .accessibilityAddTraits(selected ? .isSelected : [])
}

private struct OutfitNameSheet: View {
  @ObservedObject var draft: OutfitNameDraft
  let onSave: () -> Void
  let onCancel: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(draft.originalName == nil ? "保存当前套装" : "重命名套装").font(.headline)
      NameTextField(text: $draft.name, placeholder: "套装名称", accessibilityLabel: "套装名称",
                    maximumTypedLength: WidgetOutfit.maxNameLength, onSubmit: onSave)
      if !draft.error.isEmpty { Text(draft.error).foregroundStyle(.red).font(.callout) }
      HStack {
        Spacer()
        Button("取消", action: onCancel).keyboardShortcut(.cancelAction)
        Button("保存", action: onSave).keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 340)
  }
}

private extension WidgetColors.Field {
  var title: String {
    switch self {
    case .focusColor: return "上课"
    case .restColor: return "短课间"
    case .longRestColor: return "长休息"
    case .lunchColor: return "午休"
    case .barBackground: return "长条底色"
    case .ringBackground: return "圆环底色"
    case .trackColor: return "进度底轨"
    case .inkColor: return "组件文字"
    }
  }

  func swatchColor(_ colors: WidgetColors, edgePalette: ScreenEdgePalette, highContrast: Bool) -> Color {
    switch self {
    case .focusColor: return edgePalette.color(kind: .focus, elapsed: true).swiftUIColor
    case .restColor: return edgePalette.color(kind: .shortBreak, elapsed: true).swiftUIColor
    case .longRestColor: return edgePalette.color(kind: .longBreak, elapsed: true).swiftUIColor
    case .lunchColor: return edgePalette.color(kind: .lunch, elapsed: true).swiftUIColor
    case .barBackground, .ringBackground:
      let override = highContrast ? nil : WidgetPalette.color(fromHex: colors[self])
      return override ?? Color(nsColor: .windowBackgroundColor)
    case .trackColor: return edgePalette.track.swiftUIColor
    case .inkColor:
      return WidgetPalette.ink(highContrast ? WidgetColors() : colors, background: .ringBackground)
    }
  }
}

private enum WidgetPresets {
  struct Skin: Identifiable {
    let name: String
    let colors: WidgetColors
    var id: String { name }

    init(_ name: String, _ values: [String] = []) {
      self.name = name
      let fields: [WidgetColors.Field] = [
        .barBackground, .ringBackground, .focusColor, .restColor,
        .longRestColor, .lunchColor, .trackColor, .inkColor,
      ]
      var colors = WidgetColors()
      for (field, value) in zip(fields, values) { colors[field] = value }
      self.colors = colors
    }
  }

  static let skins = [
    Skin("系统经典"),
    Skin("午夜蓝", ["15243A", "15243A", "79ACFF", "53D6BD", "A89AFB", "F4C377", "42536D", "EEF4FF"]),
    Skin("薄荷", ["EBF7F1", "EBF7F1", "087D67", "408CBB", "7663A7", "AC5A1E", "ABC7BB", "19372D"]),
    Skin("砂岩", ["FAF0E3", "FAF0E3", "A54E38", "39766E", "81649A", "BD7723", "DCCCBD", "442C23"]),
    Skin("鸢尾", ["281F3C", "281F3C", "C1A5FF", "6ED2CB", "F59DC1", "F4CA78", "5E4A76", "FCF3FF"]),
    Skin("极光", ["142A30", "142A30", "54DEB4", "7BBFFF", "AFA6FC", "FFCD82", "45616A", "F3FFFD"]),
    Skin("铅笔", ["252C35", "252C35", "EFF3F8", "B5C1CF", "9CA9BC", "D9C489", "5D6775", "F5F7FA"]),
    Skin("樱雾", ["FFF1F5", "FFF1F5", "A94172", "326F8A", "6B60AB", "AA602C", "DABCC9", "421F35"]),
  ]

  static let outfits: [WidgetOutfit] = [
    outfit("系统经典", .bar, 0) { _ in },
    outfit("蓝调长条", .bar, 1) {
      $0.barStyle = .blocks
      $0.barLengthDip = 760
      $0.barThicknessDip = 46
      $0.barCornerDip = 10
      $0.barGapDip = 7
    },
    outfit("薄荷细线", .bar, 2) {
      $0.barStyle = .fineLine
      $0.barLengthDip = 460
      $0.barThicknessDip = 25
      $0.barCornerDip = 5
    },
    outfit("砂岩仪表", .ring, 3) {
      $0.ringStyle = .instrument
      $0.ringReadout = .progress
      $0.ringDiameterDip = 178
      $0.ringStrokeDip = 6
    },
    outfit("鸢尾方盘", .ring, 4) {
      $0.ringStyle = .roundedSquare
      $0.ringDiameterDip = 186
      $0.ringStrokeDip = 9
    },
    outfit("极光双轨", .screenEdge, 5) {
      $0.screenEdgeStyle = .doubleRail
      $0.screenEdgeThickness = 14
      $0.screenEdgeInsetDip = 8
    },
  ]

  private static func outfit(_ name: String, _ view: PresentationSettings.ViewMode, _ skin: Int,
                             _ configure: (inout WidgetStyle) -> Void) -> WidgetOutfit {
    var style = WidgetStyle()
    style.colors = skins[skin].colors
    configure(&style)
    return WidgetOutfit(name: name, view: view, style: style)
  }
}

enum WidgetExample {
  static let now = WallClock(year: 2026, month: 1, day: 5, hour: 9, minute: 20)
  static let styleThumbnailNow: WallClock = {
    var clock = now
    clock.minute = 23
    return clock
  }()
  static let segments: [Segment] = [
    segment("第一节", .focus, 8, 0, 8, 45),
    segment("课间", .shortBreak, 8, 45, 8, 55),
    segment("第二节", .focus, 8, 55, 9, 40),
    segment("长休息", .longBreak, 9, 40, 10, 5),
    segment("第三节", .focus, 10, 5, 10, 50),
    segment("午休", .lunch, 10, 55, 12, 15),
    segment("第四节", .focus, 12, 15, 13, 0),
  ]

  private static func segment(_ label: String, _ kind: SegmentKind,
                              _ startHour: Int, _ startMinute: Int, _ endHour: Int, _ endMinute: Int) -> Segment {
    Segment(id: label, label: label, kind: kind, start: TimeOfDay(hour: startHour, minute: startMinute),
            end: TimeOfDay(hour: endHour, minute: endMinute))
  }
}
