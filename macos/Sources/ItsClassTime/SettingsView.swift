import AppKit
import ClassTimeEngine
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
  case schedule
  case timeline
  case timetable
  case templates
  case display
  case appearance
  case notifications
  case visualAlerts
  case general

  var id: String { rawValue }
  var hasDisplayPreview: Bool { self == .display || self == .appearance }

  var title: String {
    switch self {
    case .schedule: return "作息计划"
    case .timeline: return "时间轴"
    case .timetable: return "课表预览"
    case .templates: return "模板管理"
    case .display: return "显示与位置"
    case .appearance: return "组件外观"
    case .notifications: return "通知"
    case .visualAlerts: return "视觉提醒"
    case .general: return "常规"
    }
  }

  var icon: String {
    switch self {
    case .schedule: return "calendar.badge.clock"
    case .timeline: return "timeline.selection"
    case .timetable: return "calendar"
    case .templates: return "folder"
    case .display: return "menubar.dock.rectangle"
    case .appearance: return "paintpalette"
    case .notifications: return "bell.badge"
    case .visualAlerts: return "sparkles"
    case .general: return "gearshape"
    }
  }
}

private let appVersionString = "0.1.2"

// MARK: - 新增模板 Sheet 状态

@MainActor
final class AddTemplateViewModel: ObservableObject, Identifiable {
  let id = UUID()
  let sourceTemplate: Schedule?
  @Published var name: String = "新模板"
  @Published var copyCurrent: Bool
  @Published var errorText: String = ""

  let onCreated: (String) -> Void
  let onCancel: () -> Void

  init(sourceTemplate: Schedule?, onCreated: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
    self.sourceTemplate = sourceTemplate
    copyCurrent = sourceTemplate != nil
    self.onCreated = onCreated
    self.onCancel = onCancel
  }

  func submit() {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      errorText = "请输入模板名称。"
      return
    }
    var err = ""
    guard Services.shared.addTemplate(
      name: trimmed, copyCurrent: copyCurrent, matching: sourceTemplate, error: &err
    ) else {
      errorText = "创建模板失败：\(err)"
      return
    }
    let msg = Services.shared.usingTodayOverride
      ? "新模板已创建；今天仍按临时计划执行。"
      : "新模板已创建并开始使用。"
    onCreated(msg)
  }
}

// MARK: - 设置主 ViewModel

@MainActor
final class SettingsViewModel: ObservableObject {
  enum TestNotificationState: Equatable {
    case ready, sending, finished(String)

    var feedback: String {
      switch self {
      case .ready: return "尚未发送测试通知。"
      case .sending: return "正在发送测试通知…"
      case .finished(let message): return message
      }
    }
  }

  struct OutfitRemovalConfirmation {
    let id = UUID()
    let outfit: WidgetOutfit
  }

  struct OutfitRemovalNotice {
    let message: String
    let isError: Bool
  }

  @Published var selectedSection: SettingsSection? = .schedule {
    didSet {
      syncPreviewTimer()
    }
  }
  @Published var viewingTodayPlan: Bool = false
  @Published var noticeText: String = ""
  @Published var noticeIsError: Bool = false
  @Published var activeEditor: SegmentEditorViewModel?
  @Published var addTemplateSheet: AddTemplateViewModel?
  @Published var restoreConfirmation: Schedule?
  @Published var previewHovered: Bool = false
  @Published private(set) var testNotificationState: TestNotificationState = .ready
  @Published var visualFeedback = ""
  @Published var selectedVisualAlertColor: VisualAlertSettings.ColorField = .body
  @Published private var pendingVisualAlertColors: [VisualAlertSettings.ColorField: String] = [:]
  private var visualAlertColorWorkItem: DispatchWorkItem?
  private let onTestVisual: () -> String

  // 模板重命名防抖
  @Published var templateNameDraft: String = ""
  private var templateRenameTargetId: String = ""
  private var templateRenameBase: String = ""
  private var templateRenameWorkItem: DispatchWorkItem?

  // 显示页防抖与实时预览状态
  @Published var displays: [DisplayChoice] = []
  @Published var previewNow: WallClock = nowClock()
  @Published var previewExample = false {
    didSet { syncPreviewTimer() }
  }
  @Published var appearanceSection: WidgetAppearanceSection = .shape
  @Published var selectedWidgetColor: WidgetColors.Field = .focusColor
  @Published private var pendingWidgetStyle: WidgetStyle?
  @Published var selectedOutfitID: WidgetOutfit.ID?
  @Published var outfitNameDraft: OutfitNameDraft?
  @Published var outfitRemovalConfirmation: OutfitRemovalConfirmation?
  @Published private(set) var outfitRemovalNotice: OutfitRemovalNotice?
  private var widgetStyleWorkItem: DispatchWorkItem?
  @Published private(set) var isWindowVisible: Bool = false
  private var previewTimer: Timer?

  let timelineModel = TimelineEditorViewModel()

  init(onTestVisual: @escaping () -> String) {
    self.onTestVisual = onTestVisual
    displays = DisplayCatalog.enumerateDisplays()
    syncDraftsFromConfig()
  }

  func setWindowVisible(_ visible: Bool) {
    isWindowVisible = visible
    syncPreviewTimer()
  }

  func refreshDisplays() {
    let current = DisplayCatalog.enumerateDisplays()
    if displays != current {
      displays = current
    }
  }

  func displayChoice(for savedID: String) -> DisplayChoice? {
    displays.first { $0.matches(savedID) }
  }

  func selectDisplay(_ id: String) {
    refreshDisplays()
    guard id.isEmpty || displays.contains(where: { $0.id == id }) else { return }
    let services = Services.shared
    var presentation = services.config.presentation
    guard presentation.monitorId != id else { return }
    presentation.monitorId = id
    services.updatePresentation(presentation)
  }

  func sendTestNotification() {
    guard testNotificationState != .sending else { return }
    testNotificationState = .sending
    Task { [weak self] in
      let feedback = await NotificationService.shared.sendTestNotification()
      self?.testNotificationState = .finished(feedback)
    }
  }

  func syncDraftsFromConfig() {
    let cfg = Services.shared.config
    if let tpl = selectedTemplate(cfg) {
      if templateRenameTargetId != tpl.id {
        templateRenameTargetId = tpl.id
        templateRenameBase = tpl.name
        templateNameDraft = tpl.name
      } else if templateRenameWorkItem == nil && templateNameDraft != tpl.name {
        templateRenameBase = tpl.name
        templateNameDraft = tpl.name
      }
    }
  }

  var effectivePreviewPresentation: PresentationSettings {
    var pres = Services.shared.config.presentation
    if let pendingWidgetStyle { pres.style = pendingWidgetStyle }
    return pres
  }

  var effectiveVisualAlertSettings: VisualAlertSettings {
    var settings = Services.shared.config.notifications.visuals
    for (field, hex) in pendingVisualAlertColors { settings[field] = hex }
    return settings
  }

  var isLivePreviewActive: Bool {
    isWindowVisible && selectedSection?.hasDisplayPreview == true && !previewExample
  }

  // —— 在设置窗口显示实际进度时刷新预览 ——

  private func syncPreviewTimer() {
    if isLivePreviewActive {
      previewNow = nowClock()
      if previewTimer == nil {
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
          Task { @MainActor in
            guard let self, self.isLivePreviewActive else {
              self?.stopPreviewTimer()
              return
            }
            self.previewNow = nowClock()
          }
        }
        timer.tolerance = 0.2
        previewTimer = timer
      }
    } else {
      stopPreviewTimer()
    }
  }

  private func stopPreviewTimer() {
    previewTimer?.invalidate()
    previewTimer = nil
  }

  // —— 模板重命名防抖 ——

  func updateTemplateNameDraft(_ text: String) {
    templateNameDraft = text
    templateRenameWorkItem?.cancel()
    templateRenameWorkItem = nil

    let currentId = Services.shared.config.selectedTemplateId
    templateRenameTargetId = currentId
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed == templateRenameBase { return }

    let item = DispatchWorkItem { [weak self] in
      self?.commitTemplateName()
    }
    templateRenameWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
  }

  func commitTemplateName() {
    templateRenameWorkItem?.cancel()
    templateRenameWorkItem = nil
    let trimmed = templateNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !templateRenameTargetId.isEmpty, !trimmed.isEmpty, trimmed != templateRenameBase else {
      return
    }
    if Services.shared.renameTemplate(id: templateRenameTargetId, name: trimmed) {
      templateRenameBase = trimmed
      noticeText = ""
      noticeIsError = false
    } else {
      templateNameDraft = templateRenameBase
      noticeText = "无法保存模板名称，请检查配置文件夹的写入权限。"
      noticeIsError = true
    }
  }

  func editWidgetStyle(debounce: Bool = false, _ edit: (inout WidgetStyle) -> Void) {
    var style = effectivePreviewPresentation.style
    edit(&style)
    pendingWidgetStyle = style
    widgetStyleWorkItem?.cancel()
    if debounce {
      let work = DispatchWorkItem { [weak self] in self?.commitWidgetStyle() }
      widgetStyleWorkItem = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    } else {
      commitWidgetStyle()
    }
  }

  @discardableResult
  func commitWidgetStyle() -> Bool {
    widgetStyleWorkItem?.cancel()
    widgetStyleWorkItem = nil
    guard let style = pendingWidgetStyle else { return true }
    var presentation = Services.shared.config.presentation
    presentation.style = style
    let saved = Services.shared.updatePresentation(presentation)
    pendingWidgetStyle = nil
    return saved
  }

  func selectWidgetView(_ view: PresentationSettings.ViewMode) {
    commitWidgetStyle()
    var presentation = Services.shared.config.presentation
    presentation.view = view
    Services.shared.updatePresentation(presentation)
  }

  func applyOutfit(_ outfit: WidgetOutfit) {
    widgetStyleWorkItem?.cancel()
    widgetStyleWorkItem = nil
    pendingWidgetStyle = nil
    let presentation = outfit.applying(to: Services.shared.config.presentation)
    Services.shared.updatePresentation(presentation)
  }

  func beginSavingCurrentOutfit() {
    let services = Services.shared
    guard outfitNameDraft == nil, services.config.widgetOutfits.count < WidgetOutfit.maxSaved,
          commitWidgetStyle() else { return }
    let appearance = services.config.presentation
    outfitNameDraft = OutfitNameDraft(operation: .create(view: appearance.view, style: appearance.style))
  }

  func saveOutfit(_ draft: OutfitNameDraft) {
    guard outfitNameDraft === draft else { return }
    guard let name = WidgetOutfit.cleanedName(draft.name) else {
      draft.error = "请输入单行套装名称，最多 \(WidgetOutfit.maxStoredNameBytes) 个 UTF-8 字节。"
      return
    }
    let services = Services.shared
    var outfits = services.config.widgetOutfits
    let id = WidgetOutfit.ID(name: name)
    let originalID = draft.originalName.map { WidgetOutfit.ID(name: $0) }
    guard id == originalID || !outfits.contains(where: { $0.id == id }) else {
      draft.error = "已存在同名套装。"
      return
    }
    switch draft.operation {
    case .rename:
      guard let index = outfits.firstIndex(where: { $0.id == originalID }) else {
        draft.error = "该套装已不存在。"
        return
      }
      outfits[index].name = name
    case .create(let view, let style):
      guard outfits.count < WidgetOutfit.maxSaved else {
        draft.error = "个人套装最多可保存 \(WidgetOutfit.maxSaved) 套。"
        return
      }
      outfits.append(WidgetOutfit(name: name, view: view, style: style))
    }
    guard services.updateWidgetOutfits(outfits) else {
      draft.error = "无法保存套装，请检查配置文件夹的写入权限。"
      return
    }
    selectedOutfitID = id
    outfitRemovalNotice = nil
    outfitNameDraft = nil
  }

  func requestOutfitRemoval(_ outfit: WidgetOutfit) {
    guard outfitRemovalConfirmation == nil else { return }
    guard Services.shared.config.widgetOutfits.contains(outfit) else {
      outfitRemovalNotice = OutfitRemovalNotice(message: Services.staleDeleteTargetMessage, isError: true)
      return
    }
    outfitRemovalNotice = nil
    outfitRemovalConfirmation = OutfitRemovalConfirmation(outfit: outfit)
  }

  func removeOutfit(_ confirmation: OutfitRemovalConfirmation) {
    guard outfitRemovalConfirmation?.id == confirmation.id else { return }
    outfitRemovalConfirmation = nil

    let services = Services.shared
    var error = ""
    if services.removeWidgetOutfit(matching: confirmation.outfit, error: &error) {
      selectedOutfitID = services.config.widgetOutfits.first?.id
      outfitRemovalNotice = OutfitRemovalNotice(message: "套装已删除。", isError: false)
    } else {
      outfitRemovalNotice = OutfitRemovalNotice(message: error, isError: true)
    }
  }

  func flushPendingCommits() {
    commitTemplateName()
    commitWidgetStyle()
    commitVisualAlertColors()
  }

  func editVisualAlertColor(_ field: VisualAlertSettings.ColorField, hex: String, debounce: Bool) {
    guard effectiveVisualAlertSettings[field] != hex else { return }
    pendingVisualAlertColors[field] = hex
    if !debounce {
      commitVisualAlertColors()
      return
    }
    visualAlertColorWorkItem?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.commitVisualAlertColors() }
    visualAlertColorWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
  }

  @discardableResult
  func commitVisualAlertColors() -> Bool {
    visualAlertColorWorkItem?.cancel()
    visualAlertColorWorkItem = nil
    guard !pendingVisualAlertColors.isEmpty else { return true }
    let saved = Services.shared.updateNotifications { settings in
      for (field, hex) in pendingVisualAlertColors { settings.visuals[field] = hex }
    }
    pendingVisualAlertColors.removeAll()
    return saved
  }

  func testVisualAlert() {
    let savedStyle = commitWidgetStyle()
    let savedColors = commitVisualAlertColors()
    guard savedStyle, savedColors else {
      visualFeedback = "配色保存失败，请检查配置文件夹的写入权限后重新测试。"
      return
    }
    visualFeedback = onTestVisual()
  }

  func resetVisualAlertColors() {
    visualAlertColorWorkItem?.cancel()
    visualAlertColorWorkItem = nil
    Services.shared.updateNotifications { $0.visuals.resetColors() }
    pendingVisualAlertColors.removeAll()
  }

  // —— 弹窗与编辑器入口 ——

  func requestPresetRestore(_ displayed: Schedule) {
    let services = Services.shared
    guard selectedTemplate(services.config) == displayed else {
      noticeIsError = true
      noticeText = Services.stalePresetRestoreMessage
      return
    }
    commitTemplateName()
    restoreConfirmation = findTemplate(services.config, id: displayed.id)
  }

  func performPresetRestore(_ template: Schedule) {
    var error = ""
    guard Services.shared.restorePreset(matching: template, error: &error) else {
      noticeIsError = true
      noticeText = error
      return
    }
    templateRenameWorkItem?.cancel()
    templateRenameWorkItem = nil
    syncDraftsFromConfig()
    noticeIsError = false
    noticeText = "模板已恢复为随包预设。"
  }

  func openAddTemplate(from templateId: String?) {
    commitTemplateName()
    let config = Services.shared.config
    addTemplateSheet = AddTemplateViewModel(
      sourceTemplate: templateId.flatMap { findTemplate(config, id: $0) },
      onCreated: { [weak self] message in
        self?.viewingTodayPlan = false
        self?.syncDraftsFromConfig()
        self?.noticeIsError = false
        self?.noticeText = message
        self?.addTemplateSheet = nil
      },
      onCancel: { [weak self] in
        self?.addTemplateSheet = nil
      }
    )
  }

  func openEditor(
    segment: Segment?, defaultPermanent: Bool, planClock: WallClock,
    planConfig: AppConfig, clock: EditorClockField? = nil
  ) {
    let mode: SegmentEditorMode = segment.map { .edit($0) } ?? .create(startMinute: nil)
    presentEditor(mode: mode, defaultPermanent: defaultPermanent, planClock: planClock, planConfig: planConfig)
    if let clock { activeEditor?.presentClock(clock) }
  }

  func openNewEditorAt(
    minute: Int, defaultPermanent: Bool, planClock: WallClock, planConfig: AppConfig
  ) {
    presentEditor(
      mode: .create(startMinute: minute), defaultPermanent: defaultPermanent, planClock: planClock, planConfig: planConfig
    )
  }

  func openDuplicateEditor(
    segment: Segment, defaultPermanent: Bool, planClock: WallClock, planConfig: AppConfig
  ) {
    presentEditor(
      mode: .duplicate(segment), defaultPermanent: defaultPermanent, planClock: planClock, planConfig: planConfig
    )
  }

  private func presentEditor(
    mode: SegmentEditorMode, defaultPermanent: Bool, planClock: WallClock, planConfig: AppConfig
  ) {
    let scope: SaveScope = defaultPermanent ? .permanent : .todayOnly
    activeEditor = SegmentEditorViewModel(
      mode: mode,
      initialScope: scope,
      planClock: planClock,
      planConfig: planConfig,
      onSaved: { [weak self] message in
        self?.noticeIsError = false
        self?.noticeText = message
        self?.activeEditor = nil
      },
      onCancel: { [weak self] in
        self?.activeEditor = nil
      }
    )
  }

  func applyTimelineDragEdit(
    segmentId: String, startMinute: Int, endMinute: Int, planClock: WallClock, target: SchedulePlanTarget
  ) {
    let scope = target.scope
    let visibleScope: SaveScope = viewingTodayPlan ? .todayOnly : .permanent
    guard isWindowVisible, selectedSection == .timeline, scope == visibleScope else { return }
    let permanent = scope == .permanent
    let services = Services.shared
    guard permanent || planClock.dateKey == services.todayKey else {
      noticeIsError = true
      noticeText = Services.staleTodayPlanMessage
      return
    }
    let cfg = services.config
    guard target == SchedulePlanTarget(config: cfg, scope: scope, dateKey: planClock.dateKey) else {
      noticeIsError = true
      noticeText = Services.staleTimelinePlanMessage
      return
    }
    var base = scope.segments(in: cfg, at: planClock)

    guard let idx = base.firstIndex(where: { $0.id == segmentId }) else {
      noticeIsError = true
      noticeText = "所选计划里没有这个时段，已恢复原时间。"
      return
    }
    guard let start = TimeOfDay.fromTotalMinutes(startMinute),
          let end = TimeOfDay.fromTotalMinutes(endMinute),
          end.totalMinutes > start.totalMinutes else {
      noticeIsError = true
      noticeText = "调整后的时间不合法，已恢复原时间。"
      return
    }
    base[idx].start = start
    base[idx].end = end
    let sorted = sortedByStart(base)
    guard validateSegments(sorted) else {
      noticeIsError = true
      noticeText = "调整后的时段与其他时段重叠，已恢复原时间。"
      return
    }
    var err = ""
    guard services.applyScheduleEdit(
      sorted, scope: scope, dateKey: planClock.dateKey, timelineTarget: target, error: &err
    ) else {
      noticeIsError = true
      noticeText = err
      return
    }
    noticeIsError = false
    if permanent {
      noticeText = services.usingTodayOverride
        ? "时间轴调整已保存到常规模板；今天仍按临时计划执行。"
        : "时间轴调整已保存到常规模板。"
    } else {
      noticeText = "时间轴调整已保存到今天的计划。"
    }
  }


}

// MARK: - 时段编辑器 ViewModel（支持新增 / 复制 / 编辑，1 分钟精确输入绝不静默取整）

enum EditorClockField {
  case start, end

  var title: String { self == .start ? "开始时间" : "结束时间" }
}

enum SegmentEditorMode {
  case create(startMinute: Int?)
  case duplicate(Segment)
  case edit(Segment)
}

struct SegmentDeleteConfirmation {
  let target: SchedulePlanTarget
  let segment: Segment
  let message: String
}

@MainActor
final class SegmentEditorViewModel: ObservableObject, Identifiable {
  let id = UUID()
  let isNewSegment: Bool
  let titleText: String
  let segmentId: String
  let planClock: WallClock
  let onSaved: (String) -> Void
  let onCancel: () -> Void
  private let openingConfig: AppConfig

  @Published var scope: SaveScope
  @Published var label: String
  @Published var kind: SegmentKind
  @Published var startText: String
  @Published var endText: String
  @Published var durationText: String
  @Published var sliderValue: Double
  @Published var strategy: ShiftStrategy = .keep
  @Published var deleteConfirmation: SegmentDeleteConfirmation?
  @Published var saveErrorText: String = ""
  @Published var clockField: EditorClockField?
  @Published var clockDraft = Date(timeIntervalSinceReferenceDate: 0)

  init(
    mode: SegmentEditorMode,
    initialScope: SaveScope,
    planClock: WallClock,
    planConfig: AppConfig,
    onSaved: @escaping (String) -> Void,
    onCancel: @escaping () -> Void
  ) {
    self.onSaved = onSaved
    self.onCancel = onCancel
    self.scope = initialScope
    self.planClock = planClock
    self.openingConfig = planConfig

    switch mode {
    case .edit(let seg):
      self.isNewSegment = false
      self.titleText = "编辑时段"
      self.segmentId = seg.id
      self.label = seg.label
      self.kind = seg.kind
      self.startText = seg.start.descriptionText
      self.endText = seg.end.descriptionText
      let dur = max(1, seg.durationMinutes)
      self.durationText = "\(dur)"
      let maxVal = (seg.kind == .focus) ? 180.0 : 240.0
      self.sliderValue = min(maxVal, max(5.0, Double(dur)))

    case .duplicate(let seg):
      self.isNewSegment = true
      self.titleText = "复制时段"
      self.segmentId = "seg-\(UUID().uuidString)"
      self.label = seg.label
      self.kind = seg.kind
      let dur = min(1439, max(1, seg.durationMinutes))
      // 优先接在原时段之后；当天放不下则退回与原时段相同的起点。
      var startMin = seg.end.totalMinutes
      if startMin + dur > 1439 {
        startMin = seg.start.totalMinutes
      }
      startMin = min(max(0, startMin), 1439 - dur)
      let startTod = TimeOfDay.fromTotalMinutes(startMin) ?? TimeOfDay(hour: 8, minute: 0)
      let endTod = TimeOfDay.fromTotalMinutes(startMin + dur) ?? TimeOfDay(hour: 8, minute: 45)
      self.startText = startTod.descriptionText
      self.endText = endTod.descriptionText
      self.durationText = "\(dur)"
      let maxVal = (seg.kind == .focus) ? 180.0 : 240.0
      self.sliderValue = min(maxVal, max(5.0, Double(dur)))

    case .create(let requestedMinute):
      self.isNewSegment = true
      self.titleText = "新增时段"
      self.segmentId = "seg-\(UUID().uuidString)"
      let startMin: Int
      if let m = requestedMinute {
        startMin = min(max(0, m), 1438)
      } else {
        startMin = 8 * 60
      }
      let dur = min(45, 1439 - startMin)
      let safeStart = TimeOfDay.fromTotalMinutes(startMin) ?? TimeOfDay(hour: 8, minute: 0)
      let safeEnd = TimeOfDay.fromTotalMinutes(startMin + dur) ?? TimeOfDay(hour: 8, minute: 45)
      self.label = ""
      self.kind = .focus
      self.startText = safeStart.descriptionText
      self.endText = safeEnd.descriptionText
      self.durationText = "\(dur)"
      self.sliderValue = Double(min(180, max(5, dur)))
    }
  }

  func presentClock(_ field: EditorClockField) {
    let text = field == .start ? startText : endText
    let time = TimeOfDay.parse(text) ?? TimeOfDay(hour: 8)
    clockDraft = Date(timeIntervalSinceReferenceDate: Double(time.totalMinutes * 60))
    clockField = field
  }

  func acceptClock(_ field: EditorClockField) {
    let clock = nowClock(at: clockDraft, in: .gmt)
    let text = TimeOfDay(hour: clock.hour, minute: clock.minute).descriptionText
    if field == .start {
      updateStartText(text)
    } else {
      updateEndText(text)
    }
    clockField = nil
  }

  var sliderRange: ClosedRange<Double> {
    (kind == .focus) ? (5.0...180.0) : (5.0...240.0)
  }

  var parsedMinutes: Int? {
    let trimmed = durationText.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, trimmed.count <= 4, trimmed.allSatisfy(\.isNumber),
          let value = Int(trimmed), (1...1439).contains(value) else {
      return nil
    }
    return value
  }

  private var parsedStart: TimeOfDay? {
    TimeOfDay.parse(startText.trimmingCharacters(in: .whitespaces))
  }

  private var parsedEnd: TimeOfDay? {
    TimeOfDay.parse(endText.trimmingCharacters(in: .whitespaces))
  }

  func baseSegments(in config: AppConfig) -> [Segment] {
    sortedByStart(scope.segments(in: config, at: planClock))
  }

  private var isPlanDateCurrent: Bool {
    scope == .permanent || planClock.dateKey == Services.shared.todayKey
  }

  func canDelete(in base: [Segment]) -> Bool {
    !isNewSegment && isPlanDateCurrent && base.contains(where: { $0.id == segmentId })
  }

  var draftSegment: Segment? {
    guard let start = parsedStart, let end = parsedEnd, let minutes = parsedMinutes,
          end.totalMinutes - start.totalMinutes == minutes else {
      return nil
    }
    let trimmedName = label.trimmingCharacters(in: .whitespacesAndNewlines)
    return Segment(
      id: segmentId,
      label: trimmedName.isEmpty ? "未命名时段" : trimmedName,
      kind: kind,
      start: start,
      end: end
    )
  }

  func evaluateDraft(in config: AppConfig, base: [Segment]) -> EditOutcome {
    guard isPlanDateCurrent else {
      return EditOutcome(status: .invalidRange, message: Services.staleTodayPlanMessage)
    }
    let openingTarget = SchedulePlanTarget(config: openingConfig, scope: scope, dateKey: planClock.dateKey)
    guard SchedulePlanTarget(config: config, scope: scope, dateKey: planClock.dateKey) == openingTarget else {
      return EditOutcome(status: .invalidRange, message: Services.staleEditorTargetMessage)
    }
    guard let start = parsedStart else {
      return EditOutcome(status: .invalidRange, message: "开始时间格式应为 HH:mm（00:00–23:59）")
    }
    if let minutes = parsedMinutes, start.totalMinutes + minutes >= 24 * 60 {
      return EditOutcome(status: .invalidDuration, message: "结束时间会超过 23:59，请缩短时长。")
    }
    guard let end = parsedEnd else {
      return EditOutcome(status: .invalidRange, message: "结束时间格式应为 HH:mm（00:00–23:59）")
    }
    guard end.totalMinutes > start.totalMinutes else {
      return EditOutcome(status: .invalidRange, message: "结束时间必须晚于开始时间")
    }
    guard let draft = draftSegment else {
      return EditOutcome(status: .invalidDuration, message: "请输入与起止时间一致的整分钟时长。")
    }
    guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return EditOutcome(status: .invalidRange, message: "名称不能为空")
    }

    if isNewSegment {
      return insertSegment(base, segment: draft)
    }

    let original = scope.segments(in: openingConfig, at: planClock).first { $0.id == segmentId }
    let current = base.first { $0.id == segmentId }
    guard current == original else {
      return EditOutcome(status: .invalidRange, message: Services.staleEditorTargetMessage)
    }
    guard current != nil else {
      return EditOutcome(
        status: .notFound,
        message: "所选计划里没有这个时段。请选择原来的保存范围，或在目标计划中新增时段。"
      )
    }
    let request = EditRequest(
      segmentId: segmentId,
      start: draft.start,
      end: draft.end,
      durationMinutes: nil,
      label: draft.label,
      kind: draft.kind,
      strategy: strategy
    )
    return applyEdit(base, request: request)
  }

  var sliderHintText: String {
    let maxInt = Int(sliderRange.upperBound)
    guard let mins = parsedMinutes else {
      return "请输入 1–1439 之间的整数分钟。滑块每格 5 分钟，范围为 5–\(maxInt) 分钟。"
    }
    if draftSegment != nil && (mins < 5 || mins > maxInt || mins % 5 != 0) {
      return "将按 \(mins) 分钟保存。拖动滑块可按 5 分钟调整。"
    }
    return "滑块每格 5 分钟，数字框精确到 1 分钟。"
  }

  func updateKind(_ newKind: SegmentKind) {
    kind = newKind
    let maxVal = (newKind == .focus) ? 180.0 : 240.0
    if let mins = parsedMinutes {
      sliderValue = min(maxVal, max(5.0, Double(mins)))
    } else {
      sliderValue = min(maxVal, max(5.0, sliderValue))
    }
  }

  func updateMinutesText(_ newText: String) {
    durationText = newText
    updateEndFromDuration()
  }

  func updateFromSlider(_ rawValue: Double) {
    let snapped = Int((rawValue / 5.0).rounded()) * 5
    sliderValue = Double(snapped)
    updateMinutesText("\(snapped)")
  }

  func updateStartText(_ newText: String) {
    startText = newText
    updateEndFromDuration()
  }

  private func updateEndFromDuration() {
    guard let minutes = parsedMinutes else { return }
    let clamped = min(sliderRange.upperBound, max(sliderRange.lowerBound, Double(minutes)))
    if sliderValue != clamped {
      sliderValue = clamped
    }
    guard let start = parsedStart,
          let end = TimeOfDay.fromTotalMinutes(start.totalMinutes + minutes) else { return }
    if endText != end.descriptionText {
      endText = end.descriptionText
    }
  }

  func updateEndText(_ newText: String) {
    endText = newText
    guard let start = parsedStart, let end = parsedEnd,
          end.totalMinutes > start.totalMinutes else {
      return
    }
    let mins = end.totalMinutes - start.totalMinutes
    let minsStr = "\(mins)"
    if durationText != minsStr {
      durationText = minsStr
    }
    sliderValue = min(sliderRange.upperBound, max(sliderRange.lowerBound, Double(mins)))
  }

  func conflictDescription(_ outcome: EditOutcome, base: [Segment]) -> String {
    guard !outcome.conflictIds.isEmpty else {
      return outcome.message
    }
    let names = outcome.conflictIds.map { cid -> String in
      if let found = base.first(where: { $0.id == cid }) {
        return "\(found.label)（\(Formatters.range(found))）"
      }
      return cid
    }
    return "\(outcome.message)（冲突：\(names.joined(separator: "、"))）"
  }

  func commitSave(in config: AppConfig, displayedScope: SaveScope) {
    guard scope == displayedScope else {
      saveErrorText = Services.staleEditorPreviewMessage
      return
    }
    let base = baseSegments(in: config)
    let evaluation = evaluateDraft(in: config, base: base)
    guard evaluation.ok else {
      saveErrorText = conflictDescription(evaluation, base: base)
      return
    }
    var err = ""
    let services = Services.shared
    let target = SchedulePlanTarget(config: config, scope: scope, dateKey: planClock.dateKey)
    if services.saveEditorSegments(evaluation.segments, replacing: base, target: target, at: planClock, error: &err) {
      let msg: String
      if scope == .todayOnly {
        msg = "今日计划已更新；常规模板未改变。"
      } else if services.usingTodayOverride {
        msg = "模板已保存；今天已有临时调整，今日仍按临时方案执行。"
      } else {
        msg = "模板已保存，并会应用到设定的生效星期。"
      }
      onSaved(msg)
    } else {
      saveErrorText = err
    }
  }

  func requestDelete() {
    guard !isNewSegment, deleteConfirmation == nil else { return }
    guard isPlanDateCurrent else {
      saveErrorText = Services.staleTodayPlanMessage
      return
    }
    let config = Services.shared.config
    let base = scope.segments(in: config, at: planClock)
    guard let segment = base.first(where: { $0.id == segmentId }) else {
      saveErrorText = Services.staleDeleteTargetMessage
      return
    }
    let destination = scope == .permanent
      ? (selectedTemplate(config).map { "常规模板「\($0.name)」" } ?? "常规模板")
      : "今天的计划（\(planClock.dateKey)）"
    deleteConfirmation = SegmentDeleteConfirmation(
      target: SchedulePlanTarget(config: config, scope: scope, dateKey: planClock.dateKey),
      segment: segment,
      message: "删除“\(segment.label)”（\(Formatters.range(segment))）？此操作会写入\(destination)，且无法撤销。"
    )
  }

  func performDelete(_ confirmation: SegmentDeleteConfirmation) {
    guard scope == confirmation.target.scope, confirmation.segment.id == segmentId else {
      saveErrorText = Services.staleDeleteTargetMessage
      return
    }
    var err = ""
    if Services.shared.deleteScheduleSegment(
      confirmation.segment, target: confirmation.target, at: planClock, error: &err
    ) {
      onSaved(scope == .todayOnly ? "时段已从今天的计划中删除。" : "时段已从模板中删除。")
    } else {
      saveErrorText = err
    }
  }
}

// MARK: - 根视图（NavigationSplitView + 原生液态玻璃工具栏）

struct SettingsRootView: View {
  @ObservedObject var viewModel: SettingsViewModel
  @ObservedObject private var services = Services.shared
  let onQuit: () -> Void

  var body: some View {
    let _ = services.uiRevision
    let config = services.config
    let pres = config.presentation
    let muted = config.notifications.muted
    let clearGlass = (pres.glassStyle == .clear)
    let section = viewModel.selectedSection ?? .schedule

    NavigationSplitView {
      VStack(spacing: 0) {
        List(SettingsSection.allCases, selection: $viewModel.selectedSection) { item in
          Label(item.title, systemImage: item.icon)
            .tag(item)
        }
        .listStyle(.sidebar)
        .disabled(viewModel.activeEditor != nil)

        HStack {
          Text("ClassTime  ·  v\(appVersionString)")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
          Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
      }
      .navigationSplitViewColumnWidth(min: 196, ideal: 216, max: 240)
    } detail: {
      ZStack {
        WindowTranslucentBackdrop(clearStyle: clearGlass)
          .ignoresSafeArea()

        if let editor = viewModel.activeEditor {
          ScrollView {
            SegmentEditorView(editor: editor, config: config, todayDateKey: services.todayKey)
              .frame(maxWidth: .infinity)
          }
          .scrollContentBackground(.hidden)
        } else if section.hasDisplayPreview {
          DisplaySettingsPage(viewModel: viewModel, showAppearance: section == .appearance)
            .frame(maxWidth: 1040, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 26)
            .padding(.top, 18)
            .padding(.bottom, 20)
        } else {
          ScrollView {
            AdaptiveGlassGroup(spacing: 14) {
              Group {
                switch section {
                case .schedule, .timeline, .timetable, .templates:
                  ScheduleSettingsPage(viewModel: viewModel, section: section)
                case .display, .appearance:
                  EmptyView()
                case .notifications:
                  NotificationsSettingsPage(viewModel: viewModel)
                case .visualAlerts:
                  VisualAlertOptions(viewModel: viewModel)
                case .general:
                  GeneralSettingsPage(onQuit: onQuit)
                }
              }
            }
            .frame(maxWidth: 1000, alignment: .leading)
            .padding(.horizontal, 26)
            .padding(.vertical, 22)
          }
          .scrollContentBackground(.hidden)
          .adaptiveScrollEdgeEffect(for: .top)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .navigationTitle(section.title)
      .toolbar {
        ToolbarItemGroup(placement: .primaryAction) {
          Button {
            var next = services.config.presentation
            next.visible.toggle()
            services.updatePresentation(next)
          } label: {
            Label(
              pres.visible ? "隐藏桌面组件" : "显示桌面组件",
              systemImage: pres.visible ? "rectangle.inset.filled" : "rectangle.dashed"
            )
          }
          .help(pres.visible ? "隐藏桌面悬浮组件" : "显示桌面悬浮组件")

          Button {
            services.updateNotifications { $0.muted.toggle() }
          } label: {
            Label(
              muted ? "恢复提醒" : "暂停提醒",
              systemImage: muted ? "bell.slash.fill" : "bell"
            )
          }
          .help(muted ? "恢复边界系统通知" : "临时暂停边界通知（时间进度继续）")
        }
      }
    }
    .adaptiveClearWindowContainer()
  }
}

// MARK: - 通用液态玻璃卡片、徽标与对齐开关行

struct SettingsCard<Content: View>: View {
  @ObservedObject private var services = Services.shared
  let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    let _ = services.uiRevision
    let clearGlass = (services.config.presentation.glassStyle == .clear)
    let radius: CGFloat = LiquidGlassCapabilities.isAvailable ? 16 : 12
    content
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .adaptiveGlassCard(cornerRadius: radius, clearStyle: clearGlass)
  }
}

private struct StatusChip: View {
  @ObservedObject private var services = Services.shared
  let text: String
  let accent: Bool

  var body: some View {
    let _ = services.uiRevision
    let clearGlass = (services.config.presentation.glassStyle == .clear)
    Text(text)
      .font(.system(size: 12, weight: accent ? .medium : .regular))
      .monospacedDigit()
      .foregroundStyle(accent ? Color.accentColor : Color.secondary)
      .padding(.horizontal, 11)
      .padding(.vertical, 5)
      .adaptiveGlassCapsule(
        tint: accent ? .accentColor : nil,
        clearStyle: clearGlass,
        interactive: false
      )
  }
}

struct AlignedToggleRow: View {
  let title: String
  let description: String
  let systemImage: String?
  @Binding var isOn: Bool

  init(
    title: String,
    description: String = "",
    systemImage: String? = nil,
    isOn: Binding<Bool>
  ) {
    self.title = title
    self.description = description
    self.systemImage = systemImage
    self._isOn = isOn
  }

  var body: some View {
    HStack(spacing: 12) {
      if let systemImage {
        Image(systemName: systemImage)
          .font(.system(size: 17))
          .foregroundStyle(.secondary)
          .frame(width: 24, alignment: .center)
          .accessibilityHidden(true)
      }

      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundStyle(.primary)
        if !description.isEmpty {
          Text(description)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
      }

      Spacer(minLength: 12)

      Toggle("", isOn: $isOn)
        .toggleStyle(.switch)
        .labelsHidden()
        .accessibilityLabel(title)
        .accessibilityHint(description)
    }
    .frame(minHeight: 34)
  }
}

// MARK: - 1. 作息计划页

private struct ScheduleSettingsPage: View {
  @ObservedObject var viewModel: SettingsViewModel
  @ObservedObject private var services = Services.shared
  let section: SettingsSection

  var body: some View {
    let _ = services.uiRevision
    let cfg = services.config
    let template = selectedTemplate(cfg)
    let now = nowClock()
    let todayPlan = effectiveSegments(cfg, now: now)
    let todayHasOverride = todayPlan.fromOverride
    let displayedSegments = sortedByStart(viewModel.viewingTodayPlan
      ? todayPlan.segments : template?.segments ?? [])
    let permanent = !viewModel.viewingTodayPlan

    VStack(alignment: .leading, spacing: 14) {
      if !viewModel.noticeText.isEmpty {
        Label(viewModel.noticeText, systemImage: viewModel.noticeIsError
              ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
          .font(.callout)
          .foregroundStyle(viewModel.noticeIsError ? Color.orange : Color.secondary)
          .accessibilityAddTraits(.updatesFrequently)
      }
      SettingsCard {
        VStack(alignment: .leading, spacing: 10) {
          Picker("模板", selection: Binding(
            get: { services.config.selectedTemplateId },
            set: { id in
              viewModel.commitTemplateName()
              var error = ""
              if services.selectTemplate(id, error: &error) {
                viewModel.syncDraftsFromConfig()
                viewModel.noticeText = ""
              } else {
                showError(error)
              }
            }
          )) {
            ForEach(cfg.templates) { Text($0.name).tag($0.id) }
          }
          .frame(maxWidth: 320)
          if section != .templates {
            Picker("查看的作息计划", selection: $viewModel.viewingTodayPlan) {
              Text("常规模板").tag(false)
              Text(todayHasOverride ? "今天的计划 · 临时" : "今天的计划").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 330)
            Text(templateStatusLine(template, now: now, todayHasOverride: todayHasOverride))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }

      switch section {
      case .schedule:
        let todaySnapshot = evaluate(todayPlan.segments, now: now)
        let todayOverride = cfg.dailyOverrides[now.dateKey]
        let undoHint = todayOverride == nil
          ? "今天没有临时调整可撤销"
          : "撤销今天的临时覆盖，恢复按常规模板执行"
        if permanent, let template { weekdayControls(template) }
        SettingsCard {
          VStack(alignment: .leading, spacing: 12) {
            HStack {
              VStack(alignment: .leading, spacing: 4) {
                Text("时段安排").font(.headline)
                Text(scheduleSummary(at: now, snapshot: todaySnapshot))
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .monospacedDigit()
                  .fixedSize(horizontal: false, vertical: true)
              }
              Spacer()
              Button("新增时段", systemImage: "plus") {
                viewModel.openEditor(segment: nil, defaultPermanent: permanent, planClock: now, planConfig: cfg)
              }
              .adaptiveGlassButton(prominent: true)
            }
            if displayedSegments.isEmpty {
              Text(permanent ? "模板还没有安排时段。" : "今天没有安排的时段。")
                .foregroundStyle(.secondary)
            } else {
              groupedSegmentList(displayedSegments, permanent: permanent, planClock: now, planConfig: cfg)
            }
            Button("撤销今日调整") {
              guard let todayOverride else { return }
              var error = ""
              if services.clearTodayOverride(dateKey: now.dateKey, matching: todayOverride, error: &error) {
                viewModel.noticeIsError = false
                viewModel.noticeText = "已撤销今天的临时调整，恢复按常规模板执行。"
              } else {
                showError(error)
              }
            }
            .disabled(todayOverride == nil)
            .help(undoHint)
            .accessibilityHint(undoHint)
          }
        }
      case .timeline:
        let scope: SaveScope = permanent ? .permanent : .todayOnly
        let target = SchedulePlanTarget(config: cfg, scope: scope, dateKey: now.dateKey)
        SettingsCard {
          InteractiveTimelineView(
            model: viewModel.timelineModel,
            segments: displayedSegments,
            planTarget: target,
            viewingTodayPlan: !permanent,
            snapMinutes: cfg.presentation.timelineSnapMinutes,
            onChangeSnap: { newSnap in
              var next = services.config.presentation
              guard next.timelineSnapMinutes != newSnap else { return }
              next.timelineSnapMinutes = newSnap
              let failureMessage = "拖动步进保存失败，已恢复上次设置。"
              guard services.updatePresentation(next) else {
                showError(failureMessage)
                return
              }
              if viewModel.noticeText == failureMessage {
                viewModel.noticeIsError = false
                viewModel.noticeText = ""
              }
            },
            onCommitDrag: { id, start, end in
              viewModel.applyTimelineDragEdit(
                segmentId: id, startMinute: start, endMinute: end,
                planClock: now, target: target
              )
            },
            onEditSegment: {
              viewModel.openEditor(segment: $0, defaultPermanent: permanent, planClock: now, planConfig: cfg)
            },
            onCreateAtMinute: {
              viewModel.openNewEditorAt(minute: $0, defaultPermanent: permanent, planClock: now, planConfig: cfg)
            },
            onNoticeError: showError
          )
          .id(permanent ? cfg.selectedTemplateId : now.dateKey)
        }
      case .timetable:
        SettingsCard {
          WeeklyTimetableGridView(
            segments: displayedSegments,
            schedule: template,
            permanent: permanent,
            todayDateKey: now.dateKey,
            onEditSegment: {
              viewModel.openEditor(segment: $0, defaultPermanent: permanent, planClock: now, planConfig: cfg)
            }
          )
        }
        SettingsCard {
          VStack(alignment: .leading, spacing: 10) {
            Text("今日概览").font(.headline)
            todayOverviewBody(
              snapshot: evaluate(todayPlan.segments, now: now),
              isRestDay: template?.isActive(on: now.weekday) == false,
              todayHasOverride: todayHasOverride
            )
          }
        }
      case .templates:
        let restorableTemplate = ["high-school", "university"].contains(cfg.selectedTemplateId) ? template : nil
        SettingsCard {
          VStack(alignment: .leading, spacing: 10) {
            TextField("模板名称", text: Binding(
              get: { viewModel.templateNameDraft },
              set: { viewModel.updateTemplateNameDraft($0) }
            ))
            .textFieldStyle(.roundedBorder)
            .onSubmit { viewModel.commitTemplateName() }
            HStack {
              Button("新增模板") { viewModel.openAddTemplate(from: template?.id) }
                .adaptiveGlassButton(prominent: true)
              Button("恢复默认…") {
                if let restorableTemplate { viewModel.requestPresetRestore(restorableTemplate) }
              }
              .disabled(restorableTemplate == nil)
              .help("仅内置高中和大学模板可恢复预设")
            }
          }
        }
      default:
        EmptyView()
      }
    }
    .onAppear { viewModel.syncDraftsFromConfig() }
    .sheet(item: $viewModel.addTemplateSheet) { AddTemplateSheet(model: $0) }
    .alert("恢复默认作息", isPresented: Binding(
      get: { viewModel.restoreConfirmation != nil },
      set: { if !$0 { viewModel.restoreConfirmation = nil } }
    ), presenting: viewModel.restoreConfirmation) { template in
      Button("取消", role: .cancel) {}
      Button("恢复默认", role: .destructive) {
        viewModel.performPresetRestore(template)
      }
    } message: { template in
      Text("「\(template.name)」的名称、重复星期和自定义时段会恢复为随包预设。今天的临时调整会保留。")
    }
  }

  private func weekdayControls(_ template: Schedule) -> some View {
    SettingsCard {
      VStack(alignment: .leading, spacing: 10) {
        Text("模板重复星期").font(.headline)
        HStack(spacing: 6) {
          ForEach(1...7, id: \.self) { day in
            let active = template.isActive(on: day)
            Toggle(Formatters.weekdayLabel(day), isOn: Binding(
              get: { findTemplate(services.config, id: template.id)?.isActive(on: day) ?? false },
              set: { enabled in
                saveWeekdays(for: template.id) { days in
                  days.removeAll { $0 == day }
                  if enabled { days.append(day) }
                }
              }
            ))
            .toggleStyle(.button)
            .tint(active ? .accentColor : nil)
          }
        }
        HStack {
          Button("周一至周五") { saveWeekdays(for: template.id) { $0 = Array(1...5) } }
          Button("周末") { saveWeekdays(for: template.id) { $0 = [6, 7] } }
          Button("每天") { saveWeekdays(for: template.id) { $0 = Array(1...7) } }
        }
      }
    }
  }

  private func saveWeekdays(for templateId: String, _ update: (inout [Int]) -> Void) {
    guard !viewModel.viewingTodayPlan else { return }
    var error = ""
    if services.updateActiveWeekdays(for: templateId, error: &error, update) {
      viewModel.noticeText = ""
      viewModel.noticeIsError = false
    } else {
      showError(error)
    }
  }

  private func showError(_ message: String) {
    viewModel.noticeText = message
    viewModel.noticeIsError = true
  }

  private func templateStatusLine(_ template: Schedule?, now: WallClock, todayHasOverride: Bool) -> String {
    if todayHasOverride { return "今天使用临时调整。" }
    if template?.isActive(on: now.weekday) == true { return "今天按常规模板执行。" }
    return "今天没有安排。"
  }

  private func scheduleSummary(at now: WallClock, snapshot: Snapshot) -> String {
    let date = "今天 \(now.month)/\(now.day) · "
    if let current = snapshot.current {
      let kind = current.kind == .focus && current.focusOrdinal > 0
        ? "第 \(current.focusOrdinal) 节"
        : Formatters.segmentKindLabel(current.kind)
      return "\(date)\(kind) \(Formatters.range(current))"
    }
    if let next = snapshot.next {
      return "\(date)下一段 \(Formatters.clock(next.start))"
    }
    return date + (snapshot.hasSchedule ? "作息已结束" : "没有安排")
  }

  private struct SegmentGroup: Identifiable {
    let id: String
    let title: String
    let tint: Color
    let items: [(segment: Segment, ordinal: Int)]
  }

  private func buildGroups(_ sorted: [Segment]) -> [SegmentGroup] {
    var groups: [SegmentGroup] = []
    var ordinal = 0
    for seg in sorted {
      if seg.kind == .focus { ordinal += 1 }
      let groupTitle: String = {
        if seg.kind == .lunch { return "午休" }
        if seg.start.hour < 12 { return "上午" }
        if seg.start.hour < 18 { return "下午" }
        return "晚上"
      }()
      let item = (segment: seg, ordinal: seg.kind == .focus ? ordinal : 0)
      if let last = groups.last, last.title == groupTitle {
        groups[groups.count - 1] = SegmentGroup(
          id: last.id,
          title: last.title,
          tint: last.tint,
          items: last.items + [item]
        )
      } else {
        groups.append(
          SegmentGroup(
            id: "\(groups.count)-\(groupTitle)",
            title: groupTitle,
            tint: WidgetPalette.kindColor(seg.kind),
            items: [item]
          )
        )
      }
    }
    return groups
  }

  @ViewBuilder
  private func groupedSegmentList(
    _ sorted: [Segment], permanent: Bool, planClock: WallClock, planConfig: AppConfig
  ) -> some View {
    let groups = buildGroups(sorted)
    VStack(alignment: .leading, spacing: 10) {
      ForEach(groups) { group in
        VStack(alignment: .leading, spacing: 5) {
          Text(group.title)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(group.tint)
            .padding(.leading, 2)
            .padding(.top, 2)

          ForEach(group.items, id: \.segment.id) { entry in
            SegmentRowView(
              segment: entry.segment,
              focusOrdinal: entry.ordinal,
              onEdit: {
                viewModel.openEditor(
                  segment: entry.segment, defaultPermanent: permanent, planClock: planClock, planConfig: planConfig
                )
              },
              onEditTime: { field in
                viewModel.openEditor(
                  segment: entry.segment, defaultPermanent: permanent, planClock: planClock,
                  planConfig: planConfig, clock: field
                )
              },
              onDuplicate: {
                viewModel.openDuplicateEditor(
                  segment: entry.segment, defaultPermanent: permanent, planClock: planClock, planConfig: planConfig
                )
              }
            )
          }
        }
      }
    }
  }

  private func todayOverviewBody(
    snapshot: Snapshot, isRestDay: Bool, todayHasOverride: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if !snapshot.hasSchedule {
        if todayHasOverride {
          Text("今天的计划为空。").font(.system(size: 12.5)).foregroundStyle(.secondary)
        } else if isRestDay {
          Text("今天未启用此模板（休息日）。").font(.system(size: 12.5)).foregroundStyle(.secondary)
        } else {
          Text("今天没有安排的时段。").font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
      } else if let current = snapshot.current {
        let total = current.durationMinutes
        let elapsed = Int((Double(total) * snapshot.progress).rounded())
        Text("当前：\(overviewName(current))")
          .font(.system(size: 13.5, weight: .semibold))
        Text("进行 \(Formatters.minutes(elapsed)) / \(Formatters.minutes(total))（\(Formatters.percent(snapshot.progress))），结束于 \(Formatters.clock(current.end))")
          .font(.system(size: 12))
          .monospacedDigit()
          .foregroundStyle(.secondary)
        if let next = snapshot.next {
          Text("下一时段 \(overviewName(next)) \(Formatters.clock(next.start))")
            .font(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      } else if let next = snapshot.next {
        Text("未在时段内 · 下一个 \(next.label) \(Formatters.range(next))")
          .font(.system(size: 13.5, weight: .medium))
      } else {
        Text("今天到此结束。")
          .font(.system(size: 13.5, weight: .medium))
      }
    }
  }

  private func overviewName(_ segment: SegmentRef) -> String {
    if segment.kind == .focus && segment.focusOrdinal > 0 {
      return "第 \(segment.focusOrdinal) 节 · \(segment.label)"
    }
    return segment.label
  }
}

private struct SegmentRowView: View {
  let segment: Segment
  let focusOrdinal: Int
  let onEdit: () -> Void
  let onEditTime: (EditorClockField) -> Void
  let onDuplicate: () -> Void

  var body: some View {
    let kindColor = WidgetPalette.kindColor(segment.kind)
    let badgeText = (segment.kind == .focus && focusOrdinal > 0)
      ? "第 \(focusOrdinal) 节"
      : Formatters.segmentKindLabel(segment.kind)

    HStack(spacing: 12) {
      Text(badgeText)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(kindColor)
        .padding(.vertical, 3)
        .frame(width: 54, alignment: .center)
        .background(
          Capsule()
            .fill(kindColor.opacity(0.16))
        )

      VStack(alignment: .leading, spacing: 2) {
        Text(segment.label)
          .font(.system(size: 13.5, weight: .semibold))
        HStack(spacing: 4) {
          Button(segment.start.descriptionText) { onEditTime(.start) }
            .buttonStyle(.link)
            .accessibilityLabel("编辑 \(segment.label) 开始时间 \(segment.start.descriptionText)")
          Text("–")
          Button(segment.end.descriptionText) { onEditTime(.end) }
            .buttonStyle(.link)
            .accessibilityLabel("编辑 \(segment.label) 结束时间 \(segment.end.descriptionText)")
          Text("· \(Formatters.minutes(segment.durationMinutes))")
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .foregroundStyle(.secondary)
      }

      Spacer()

      HStack(spacing: 6) {
        Button("编辑", action: onEdit)
          .controlSize(.small)
          .accessibilityLabel("编辑 \(segment.label)")
        Button("复制", action: onDuplicate)
          .controlSize(.small)
          .accessibilityLabel("复制 \(segment.label)")
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(
      RoundedRectangle(cornerRadius: 9, style: .continuous)
        .fill(kindColor.opacity(0.07))
        .overlay(
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .stroke(kindColor.opacity(0.20), lineWidth: 1)
        )
    )
  }
}

// MARK: - 新增模板 Sheet

private struct AddTemplateSheet: View {
  @ObservedObject var model: AddTemplateViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("新增模板")
        .font(.system(size: 19, weight: .semibold))

      VStack(alignment: .leading, spacing: 5) {
        Text("模板名称")
          .font(.system(size: 12.5, weight: .medium))
        NameTextField(text: $model.name, placeholder: "新模板", accessibilityLabel: "新模板名称",
                      maximumTypedLength: 80, onSubmit: model.submit)
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("创建方式")
          .font(.system(size: 12.5, weight: .medium))
        Picker("模板创建方式", selection: $model.copyCurrent) {
          if let source = model.sourceTemplate {
            Text("复制「\(source.name)」的时段和生效星期").tag(true)
          }
          Text("空白模板（默认周一至周五生效）").tag(false)
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()
      }

      Text("创建后立即切换到新模板；若今天有临时调整，今天仍按临时计划执行。")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)

      if !model.errorText.isEmpty {
        Text(model.errorText)
          .font(.system(size: 12.5))
          .foregroundStyle(.red)
      }

      HStack {
        Spacer()
        Button("取消") {
          model.onCancel()
        }
        .adaptiveGlassButton(prominent: false)
        .keyboardShortcut(.cancelAction)

        Button("创建并使用") {
          model.submit()
        }
        .adaptiveGlassButton(prominent: true)
        .keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 420)
    .adaptiveTranslucentSheet()
  }
}

// MARK: - 时段编辑工作台（1 分钟数字框 + 5 分钟滑块双向同步 + 上下文变更/冲突预览）

private struct SegmentEditorLayout: Layout {
  static let maximumEditorWidth: CGFloat = 720
  static let editorPadding: CGFloat = 22

  private let minimumFormWidth: CGFloat = 320
  private let previewColumnWidth: CGFloat = 276
  private let spacing: CGFloat = 18

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let maximumWidth = Self.maximumEditorWidth - 2 * Self.editorPadding
    let width = min(proposal.width ?? maximumWidth, maximumWidth)
    let (columns, form, preview) = proposals(for: width)
    let formHeight = subviews[0].sizeThatFits(form).height
    let previewHeight = subviews[1].sizeThatFits(preview).height
    let height = columns ? max(formHeight, previewHeight) : formHeight + spacing + previewHeight
    return CGSize(width: width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let (columns, form, preview) = proposals(for: bounds.width)
    subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: form)
    let previewOrigin = columns
      ? CGPoint(x: bounds.maxX - previewColumnWidth, y: bounds.minY)
      : CGPoint(x: bounds.minX, y: bounds.minY + subviews[0].sizeThatFits(form).height + spacing)
    subviews[1].place(at: previewOrigin, anchor: .topLeading, proposal: preview)
  }

  private func proposals(for width: CGFloat) -> (columns: Bool, form: ProposedViewSize, preview: ProposedViewSize) {
    let columns = width >= minimumFormWidth + spacing + previewColumnWidth
    let formWidth = columns ? width - spacing - previewColumnWidth : width
    let previewWidth = columns ? previewColumnWidth : width
    return (columns, ProposedViewSize(width: formWidth, height: nil), ProposedViewSize(width: previewWidth, height: nil))
  }
}

private struct SegmentEditorView: View {
  @ObservedObject var editor: SegmentEditorViewModel
  let config: AppConfig
  let todayDateKey: String

  var body: some View {
    let base = editor.baseSegments(in: config)
    let evaluation = editor.evaluateDraft(in: config, base: base)
    let warnsAboutOverride = editor.scope == .permanent && hasOverride(config, dateKey: todayDateKey)
    let scopeHint = saveScopeHint(warnsAboutOverride: warnsAboutOverride)

    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(editor.titleText)
          .font(.system(size: 20, weight: .semibold))
        Spacer()
        Picker("保存作用范围", selection: $editor.scope) {
          Text("仅今天").tag(SaveScope.todayOnly)
          Text("永久修改模板").tag(SaveScope.permanent)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 240)
        .accessibilityLabel("保存作用范围")
      }

      Group {
        if warnsAboutOverride {
          Label(scopeHint, systemImage: "info.circle.fill")
            .foregroundStyle(Color.accentColor)
        } else {
          Text(scopeHint)
            .foregroundStyle(.secondary)
        }
      }
      .font(.system(size: 12))

      Divider()

      SegmentEditorLayout() {
        // 左侧表单
        VStack(alignment: .leading, spacing: 12) {
          HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
              Text("名称")
                .font(.system(size: 12.5, weight: .medium))
              TextField("例如：第 3 节 / 午休", text: $editor.label)
                .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
              Text("类型")
                .font(.system(size: 12.5, weight: .medium))
              Picker(
                "类型",
                selection: Binding(
                  get: { editor.kind },
                  set: { editor.updateKind($0) }
                )
              ) {
                Text("上课").tag(SegmentKind.focus)
                Text("课间").tag(SegmentKind.shortBreak)
                Text("长休息").tag(SegmentKind.longBreak)
                Text("午休").tag(SegmentKind.lunch)
              }
              .labelsHidden()
              .frame(width: 115)
            }
          }

          HStack(spacing: 12) {
            clockInput(.start, text: Binding(get: { editor.startText }, set: editor.updateStartText))
            clockInput(.end, text: Binding(get: { editor.endText }, set: editor.updateEndText))
          }

          VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
              Text("时长（分钟）")
                .font(.system(size: 12.5, weight: .medium))
              TextField(
                "分钟",
                text: Binding(
                  get: { editor.durationText },
                  set: { editor.updateMinutesText($0) }
                )
              )
              .textFieldStyle(.roundedBorder)
              .font(.system(size: 13, design: .monospaced))
              .frame(width: 78)
              .accessibilityLabel("时长（分钟）")
            }

            Slider(
              value: Binding(
                get: { editor.sliderValue },
                set: { editor.updateFromSlider($0) }
              ),
              in: editor.sliderRange,
              step: 5
            )
            .accessibilityLabel("调整时长（每格 5 分钟）")

            Text(editor.sliderHintText)
              .font(.system(size: 11.5))
              .foregroundStyle(.secondary)
          }

          if !editor.isNewSegment {
            VStack(alignment: .leading, spacing: 6) {
              Text("后续时段")
                .font(.system(size: 12.5, weight: .medium))
              Picker("后续时段", selection: $editor.strategy) {
                Text("顺延后续时段").tag(ShiftStrategy.shift)
                Text("保持原时间").tag(ShiftStrategy.keep)
              }
              .pickerStyle(.radioGroup)
              .labelsHidden()
            }
          }

          if !evaluation.ok {
            Label(editor.conflictDescription(evaluation, base: base), systemImage: "xmark.octagon.fill")
              .font(.system(size: 12.5, weight: .medium))
              .foregroundStyle(.red)
              .padding(10)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                  .fill(Color.red.opacity(0.10))
              )
          } else if !editor.saveErrorText.isEmpty {
            Text(editor.saveErrorText)
              .font(.system(size: 12.5))
              .foregroundStyle(.red)
          }

          Divider()
          editorActions(canSave: evaluation.ok, canDelete: editor.canDelete(in: base))
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        // 宽窗并排展示，窄窗把实时预览移到表单下方。
        editorContextualPreview(evaluation: evaluation, base: base)
          .padding(12)
          .frame(maxWidth: .infinity, alignment: .topLeading)
          .adaptiveGlassCard(
            cornerRadius: 12,
            clearStyle: config.presentation.glassStyle == .clear
          )
      }
    }
    .padding(SegmentEditorLayout.editorPadding)
    .frame(maxWidth: SegmentEditorLayout.maximumEditorWidth)
    .alert("删除时段", isPresented: Binding(
      get: { editor.deleteConfirmation != nil },
      set: { if !$0 { editor.deleteConfirmation = nil } }
    ), presenting: editor.deleteConfirmation) { confirmation in
      Button("取消", role: .cancel) {}
      Button("删除", role: .destructive) {
        editor.performDelete(confirmation)
      }
    } message: { confirmation in
      Text(confirmation.message)
    }
  }

  private func saveScopeHint(warnsAboutOverride: Bool) -> String {
    if editor.scope == .todayOnly {
      return "修改用于 \(editor.planClock.dateKey) 的临时计划。"
    }

    let template = selectedTemplate(config)
    let weekdays = (1...7)
      .filter { template?.isActive(on: $0) == true }
      .map(Formatters.weekdayLabel)
      .joined(separator: "、")
    let summary = weekdays.isEmpty ? "模板当前没有设置重复星期。" : "模板每周 \(weekdays) 生效。"
    return warnsAboutOverride ? "\(summary) 今天按临时计划执行。" : summary
  }

  private func editorActions(canSave: Bool, canDelete: Bool) -> some View {
    let displayedScope = editor.scope
    return HStack {
      if canDelete {
        Button(role: .destructive) {
          editor.requestDelete()
        } label: {
          Label("删除时段", systemImage: "trash")
        }
        .adaptiveGlassButton(prominent: false)
      }
      Spacer()
      Button("取消") {
        editor.onCancel()
      }
      .adaptiveGlassButton(prominent: false)
      .keyboardShortcut(.cancelAction)

      Button("保存调整") {
        editor.commitSave(in: config, displayedScope: displayedScope)
      }
      .adaptiveGlassButton(prominent: true)
      .disabled(!canSave)
      .keyboardShortcut(.defaultAction)
    }
  }

  @ViewBuilder
  private func clockInput(_ field: EditorClockField, text: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(field.title).font(.callout)
      HStack(spacing: 4) {
        TextField("HH:mm", text: text)
          .textFieldStyle(.roundedBorder)
          .font(.system(.body, design: .monospaced))
          .accessibilityLabel(field.title)
        Button {
          editor.presentClock(field)
        } label: {
          Image(systemName: "clock")
        }
        .accessibilityLabel("选择\(field.title)")
        .popover(isPresented: Binding(
          get: { editor.clockField == field },
          set: { if !$0 && editor.clockField == field { editor.clockField = nil } }
        )) {
          VStack(alignment: .leading, spacing: 12) {
            DatePicker(field.title, selection: $editor.clockDraft, displayedComponents: .hourAndMinute)
              .datePickerStyle(.stepperField)
              .environment(\.locale, Locale(identifier: "en_GB"))
              .environment(\.timeZone, .gmt)
            HStack {
              Button("取消") { editor.clockField = nil }.keyboardShortcut(.cancelAction)
              Spacer()
              Button("使用时间") { editor.acceptClock(field) }.keyboardShortcut(.defaultAction)
            }
          }
          .frame(minWidth: 205)
          .padding(14)
        }
      }
    }
  }

  @ViewBuilder
  private func editorContextualPreview(evaluation: EditOutcome, base: [Segment]) -> some View {
    let scopeLabel = (editor.scope == .permanent) ? "常规模板" : "今天的计划"

    VStack(alignment: .leading, spacing: 8) {
      Text("课表预览")
        .font(.system(size: 15, weight: .semibold))
      Text("\(scopeLabel) · 尚未保存")
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)

      if let draft = editor.draftSegment {
        let previewSegments: [Segment] = {
          if !evaluation.segments.isEmpty {
            return sortedByStart(evaluation.segments)
          }
          var merged = base
          if let idx = merged.firstIndex(where: { $0.id == editor.segmentId }) {
            merged[idx] = draft
          } else {
            merged.append(draft)
          }
          return sortedByStart(merged)
        }()

        if let editedIdx = previewSegments.firstIndex(where: { $0.id == editor.segmentId }) {
          let firstIdx = max(0, editedIdx - 1)
          let lastIdx = min(previewSegments.count, editedIdx + 4)
          let window = Array(previewSegments[firstIdx..<lastIdx])
          let rangeStart = window.first?.start.totalMinutes ?? 0
          let rangeEnd = max(rangeStart + 1, window.map(\.end.totalMinutes).max() ?? (rangeStart + 1))

          ScrollView {
            VStack(alignment: .leading, spacing: 9) {
              ForEach(window) { seg in
                let original = base.first(where: { $0.id == seg.id })
                let changed = original.map { $0.start != seg.start || $0.end != seg.end } ?? false
                let overlap = (evaluation.status == .overlap) && previewSegments.contains { other in
                  seg.id != other.id && seg.start < other.end && other.start < seg.end
                }
                let conflict = overlap || evaluation.conflictIds.contains(seg.id)
                let isDraft = (seg.id == editor.segmentId)

                let caption: String = {
                  var s = isDraft ? "草稿 · \(seg.label)" : seg.label
                  if conflict {
                    s += " · 冲突"
                  } else if !isDraft && changed {
                    s += " · 已顺延"
                  }
                  return s
                }()

                let rangeLine: String = if let orig = original, changed {
                  "\(Formatters.range(orig))  →  \(Formatters.range(seg))"
                } else {
                  Formatters.range(seg)
                }

                VStack(alignment: .leading, spacing: 3) {
                  Text(caption)
                    .font(.system(size: 12.5, weight: isDraft ? .semibold : .medium))
                    .foregroundStyle(conflict ? Color.red : Color.primary)
                    .lineLimit(1)
                  Text(rangeLine)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(conflict ? Color.red : Color.secondary)

                  GeometryReader { geo in
                    let totalSpan = Double(max(1, rangeEnd - rangeStart))
                    let leftRatio = Double(seg.start.totalMinutes - rangeStart) / totalSpan
                    let widthRatio = Double(max(1, seg.durationMinutes)) / totalSpan
                    ZStack(alignment: .leading) {
                      Capsule().fill(Color.primary.opacity(0.12))
                      Capsule()
                        .fill(conflict ? Color.red : WidgetPalette.kindColor(seg.kind))
                        .frame(width: max(4, geo.size.width * CGFloat(widthRatio)))
                        .offset(x: geo.size.width * CGFloat(leftRatio))
                    }
                  }
                  .frame(height: 6)
                }
              }
            }
          }
          .frame(maxHeight: 280)
        }
      } else {
        Text("请输入有效的起止时间和整分钟时长。")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
      }
    }
  }
}

// MARK: - 2. 显示与位置页（顶部固定实时预览 + 下方独立滚动设置）

private struct DisplaySettingsPage: View {
  @ObservedObject var viewModel: SettingsViewModel
  @ObservedObject private var services = Services.shared
  @Namespace private var controlsTop
  let showAppearance: Bool

  var body: some View {
    let saved = services.config.presentation
    let preview = previewPresentation()
    let clearGlass = saved.glassStyle == .clear
    let now = viewModel.previewExample ? WidgetExample.now : viewModel.previewNow
    let segments = viewModel.previewExample ? WidgetExample.segments : services.plan(for: now).segments

    VStack(alignment: .leading, spacing: 12) {
      Picker("预览进度", selection: $viewModel.previewExample) {
        Text("实际进度").tag(false)
        Text("示例进度").tag(true)
      }
      .pickerStyle(.segmented)
      .frame(maxWidth: 250)
      DisplayLivePreviewCard(
        presentation: preview,
        segments: segments,
        now: now,
        hovered: viewModel.previewHovered,
        clearGlass: clearGlass,
        animatesHighlight: viewModel.isLivePreviewActive,
        onHoverChange: { viewModel.previewHovered = $0 }
      )
      if !services.settingsWriteError.isEmpty {
        Label(services.settingsWriteError, systemImage: "exclamationmark.triangle.fill")
          .font(.callout).foregroundStyle(.orange)
      }

      ScrollViewReader { proxy in
        VStack(alignment: .leading, spacing: 12) {
          if showAppearance {
            Picker("组件外观分组", selection: Binding(
              get: { viewModel.appearanceSection },
              set: { section in
                guard section != viewModel.appearanceSection else { return }
                viewModel.appearanceSection = section
                proxy.scrollTo(controlsTop, anchor: .top)
              }
            )) {
              ForEach(WidgetAppearanceSection.allCases, id: \.self) { section in
                Text(section.rawValue).tag(section)
              }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
          }

          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              if !showAppearance || viewModel.appearanceSection == .shape {
                SettingsCard {
                  ViewModeChoiceGrid(selected: saved.view, clearGlass: clearGlass,
                                     onSelect: viewModel.selectWidgetView)
                }
              }
              if showAppearance {
                WidgetAppearanceOptions(viewModel: viewModel)
              } else {
                displayOptions()
                positionOptions(saved)
              }
            }
            .padding(.vertical, 2)
            .id(controlsTop)
          }
          .scrollContentBackground(.hidden)
          .adaptiveScrollEdgeEffect(for: .top)
        }
      }
    }
    .onAppear { viewModel.refreshDisplays() }
  }

  private func previewPresentation() -> PresentationSettings {
    var presentation = viewModel.effectivePreviewPresentation
    if viewModel.previewExample {
      presentation.visible = true
      presentation.autoHideAtEdge = false
    }
    return presentation
  }

  private func presentationBinding<T>(_ key: WritableKeyPath<PresentationSettings, T>) -> Binding<T> {
    Binding(
      get: { services.config.presentation[keyPath: key] },
      set: { value in
        var presentation = services.config.presentation
        presentation[keyPath: key] = value
        services.updatePresentation(presentation)
      }
    )
  }

  private func displayOptions() -> some View {
    SettingsCard {
      VStack(alignment: .leading, spacing: 12) {
        Toggle("显示桌面组件", isOn: presentationBinding(\.visible))
        Picker("显示范围", selection: presentationBinding(\.scope)) {
          Text("全天").tag(PresentationSettings.ScopeMode.allDay)
          Text("当前时段").tag(PresentationSettings.ScopeMode.currentBlock)
        }
        Picker("顶部状态栏显示", selection: presentationBinding(\.menuBarDisplay)) {
          Text("仅图标").tag(PresentationSettings.MenuBarDisplayMode.iconOnly)
          Text("图标与剩余时间").tag(PresentationSettings.MenuBarDisplayMode.countdown)
          Text("图标、节次与剩余时间").tag(PresentationSettings.MenuBarDisplayMode.detailed)
        }
        if LiquidGlassCapabilities.isAvailable {
          Picker("液态玻璃通透度", selection: presentationBinding(\.glassStyle)) {
            Text("通透玻璃").tag(PresentationSettings.GlassStyle.clear)
            Text("标准玻璃").tag(PresentationSettings.GlassStyle.regular)
          }
        }
      }
    }
  }

  private func positionOptions(_ presentation: PresentationSettings) -> some View {
    let monitorID = presentation.monitorId
    let missingDisplayID = !monitorID.isEmpty && viewModel.displayChoice(for: monitorID) == nil ? monitorID : nil
    return SettingsCard {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          Text("组件所在显示器")
            .accessibilityHidden(true)
          Spacer(minLength: 12)
          DisplayMonitorPicker(
            displays: viewModel.displays, missingDisplayID: missingDisplayID,
            selection: Binding(
              get: {
                let savedID = services.config.presentation.monitorId
                return viewModel.displayChoice(for: savedID)?.id ?? savedID
              },
              set: viewModel.selectDisplay
            )
          )
          .fixedSize(horizontal: false, vertical: true)
        }
        Text(missingDisplayID == nil
             ? "此设置只调整组件所在位置。"
             : "该显示器不可用，组件暂时显示在系统主屏。")
          .font(.callout)
          .foregroundStyle(.secondary)
        Toggle("使用完整屏幕区域", isOn: Binding(
          get: { services.config.presentation.usesFullDisplay },
          set: { value in
            var next = services.config.presentation
            next.coverTaskbar = value
            services.updatePresentation(next)
          }
        ))
        Toggle("全屏应用时自动隐藏", isOn: presentationBinding(\.hideInFullscreen))
        if presentation.view != .screenEdge {
          Picker("贴边位置", selection: presentationBinding(\.edge)) {
            Text("顶部").tag(PresentationSettings.Edge.top)
            Text("底部").tag(PresentationSettings.Edge.bottom)
            Text("左侧").tag(PresentationSettings.Edge.left)
            Text("右侧").tag(PresentationSettings.Edge.right)
          }
          Button("恢复居中位置") {
            var next = services.config.presentation
            next.offsetX = 0
            next.offsetY = 0
            next.visible = true
            services.updatePresentation(next)
          }
          .help("也可连续三击桌面组件归中")
          Toggle("紧贴边缘", isOn: presentationBinding(\.flushWithEdge))
          Toggle("贴边自动隐藏", isOn: presentationBinding(\.autoHideAtEdge))
        }
      }
    }
  }
}

// MARK: - 3. 通知页

private struct NotificationsSettingsPage: View {
  @ObservedObject private var notifications = NotificationService.shared
  @ObservedObject var viewModel: SettingsViewModel
  @ObservedObject private var services = Services.shared

  var body: some View {
    let _ = services.uiRevision
    let notif = services.config.notifications
    let authorization = notifications.authorization
    let status = effectiveNotificationState(notif, authorization: authorization)

    VStack(alignment: .leading, spacing: 14) {
      Label(status.text, systemImage: notif.muted ? "bell.slash" : "bell")
        .font(.callout.weight(.medium))
        .foregroundStyle(status.color)
      if !services.settingsWriteError.isEmpty {
        Text(services.settingsWriteError).font(.callout).foregroundStyle(.orange)
      }

      // 总开关与暂停卡
      SettingsCard {
        VStack(alignment: .leading, spacing: 10) {
          AlignedToggleRow(
            title: "启用作息提醒",
            description: "根据作息计划在关键时间点即时发送 macOS 系统通知（不预排未来队列）。",
            systemImage: "bell.fill",
            isOn: notificationBinding(\.enabled)
          )
          Divider()
          AlignedToggleRow(
            title: "临时暂停提醒",
            description: "暂停期间不再发送通知，但作息进度会继续运行；恢复后不补发旧提醒。",
            systemImage: "bell.slash.fill",
            isOn: notificationBinding(\.muted)
          )
        }
      }

      Text("提醒时机")
        .font(.system(size: 15.5, weight: .semibold))
        .padding(.top, 2)

      SettingsCard {
        VStack(alignment: .leading, spacing: 8) {
          AlignedToggleRow(
            title: "上课开始与结束",
            systemImage: "book.fill",
            isOn: notificationBinding(\.focusBoundaries)
          )
          Divider()
          AlignedToggleRow(
            title: "课间开始与结束",
            systemImage: "cup.and.saucer.fill",
            isOn: notificationBinding(\.restBoundaries)
          )
          Divider()
          AlignedToggleRow(
            title: "午休开始与结束",
            systemImage: "moon.zzz.fill",
            isOn: notificationBinding(\.lunchBoundaries)
          )
        }
      }

      Text("系统通知")
        .font(.system(size: 15.5, weight: .semibold))
        .padding(.top, 2)

      SettingsCard {
        VStack(alignment: .leading, spacing: 10) {
          Text("macOS 通知权限")
            .font(.system(size: 15, weight: .semibold))
          Text(authorization.label)
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)

          Divider()

          AdaptiveGlassGroup(spacing: 8) {
            HStack(spacing: 10) {
              Button("发送测试通知", action: viewModel.sendTestNotification)
              .adaptiveGlassButton(prominent: true)
              .disabled(viewModel.testNotificationState == .sending)

              Button("打开系统通知设置") {
                NotificationService.shared.openSystemNotificationSettings()
              }
              .adaptiveGlassButton(prominent: false)
            }
          }

          Text(viewModel.testNotificationState.feedback)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
          Text("系统是否显示横幅取决于 macOS 的通知与专注模式设置；同一下课瞬间的“下课”和“课间开始”自动合并为一条。")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
      }
    }
    .onAppear {
      notifications.refreshAuthorizationStatus()
    }
  }

  private func notificationBinding(_ field: WritableKeyPath<NotificationSettings, Bool>) -> Binding<Bool> {
    Binding(
      get: { services.config.notifications[keyPath: field] },
      set: { value in services.updateNotifications { $0[keyPath: field] = value } }
    )
  }

  private func effectiveNotificationState(
    _ notif: NotificationSettings, authorization: NotificationService.Authorization
  ) -> (text: String, color: Color) {
    if !notif.enabled {
      return ("边界提醒已关闭", .secondary)
    }
    if notif.muted {
      return ("提醒已暂停——时间进度仍然继续，可随时恢复。", .orange)
    }
    switch authorization.permission {
    case .checking:
      return (authorization.label, .secondary)
    case .notDetermined:
      return ("尚未请求系统通知权限。发送测试通知时会请求授权。", .orange)
    case .denied:
      return ("系统通知未授权。请到系统设置允许 It's Class Time! 通知。", .red)
    case .unavailable:
      return (authorization.label, .red)
    case .provisional:
      return ("提醒运行中。系统会静默投递。", .green)
    case .authorized where !authorization.alertsEnabled:
      return ("提醒运行中。macOS 已关闭屏幕通知提示。", .green)
    case .authorized, .ephemeral:
      return ("提醒运行中。到边界时会主动请求系统通知。", .green)
    }
  }
}

// MARK: - 4. 常规页

private struct GeneralSettingsPage: View {
  @ObservedObject private var services = Services.shared
  let onQuit: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("常规")
          .font(.system(size: 26, weight: .semibold))
        Text("管理应用启动和本地数据。")
          .font(.system(size: 12.5))
          .foregroundStyle(.secondary)
      }

      ViewThatFits(in: .horizontal) {
        HStack(alignment: .top, spacing: 12) {
          leftColumn
          aboutCard
            .frame(width: 270)
        }
        VStack(alignment: .leading, spacing: 12) {
          leftColumn
          aboutCard
        }
      }

      HStack {
        Spacer()
        Button(role: .destructive, action: onQuit) {
          Text("退出应用")
        }
        .adaptiveGlassButton(prominent: false)
      }
    }
    .task {
      services.refreshLaunchAtLoginStatus()
    }
  }

  @ViewBuilder
  private var leftColumn: some View {
    let startup = services.launchAtLoginState

    VStack(alignment: .leading, spacing: 12) {
      SettingsCard {
        VStack(alignment: .leading, spacing: 10) {
          Text("启动与窗口")
            .font(.system(size: 15.5, weight: .semibold))

          AlignedToggleRow(
            title: "登录时自动启动",
            isOn: Binding(
              get: { services.launchAtLoginState.isRegistered },
              set: { val in
                services.setLaunchAtLogin(val)
              }
            )
          )

          if startup.requiresApproval {
            Text("登录项已登记，需要在 macOS 系统设置中批准后才能自动启动。")
              .font(.system(size: 12))
              .foregroundStyle(.orange)
            Button("打开登录项设置") {
              services.openSystemLoginItemsSettings()
            }
            .controlSize(.small)
          }

          if let error = startup.actionError {
            Text(error)
              .font(.system(size: 12))
              .foregroundStyle(.orange)
          }

          if !startup.configSaved {
            Text("无法保存登录启动状态，请检查配置文件夹的写入权限。")
              .font(.system(size: 12))
              .foregroundStyle(.orange)
          }

          Text("关闭设置窗口时应用继续后台运行，提醒照常；菜单栏图标可重新打开设置或退出程序。")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
      }

      SettingsCard {
        VStack(alignment: .leading, spacing: 10) {
          Text("本地数据")
            .font(.system(size: 15.5, weight: .semibold))

          Text("配置保存在此设备上，不需要登录账号。")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)

          Text("配置文件夹：\(services.dataDirectory.path)")
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)

          Button("打开配置文件夹") {
            NSWorkspace.shared.open(services.dataDirectory)
          }
          .adaptiveGlassButton(prominent: false)
        }
      }
    }
  }

  private var aboutCard: some View {
    SettingsCard {
      VStack(alignment: .leading, spacing: 10) {
        Text("关于“上课”时间到！")
          .font(.system(size: 15.5, weight: .semibold))
        Text("版本 \(appVersionString)")
          .font(.system(size: 13.5))
        Text("macOS · Swift + SwiftUI + AppKit")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
        Text(LiquidGlassCapabilities.capabilitySummary)
          .font(.system(size: 12))
          .foregroundStyle(Color.accentColor)
        Text("完全离线 · 无账号 · 无遥测")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
      }
    }
  }
}
