// 应用级状态中心：配置、今日覆盖、当前快照与持久化。
// UI 与后台边界线程共享同一份有效作息数据，通过锁保证跨线程一致性。
import AppKit
import ClassTimeEngine
import Combine
import Foundation
import ServiceManagement

enum SaveScope: Int, CaseIterable {
  case todayOnly = 0
  case permanent = 1

  func segments(in config: AppConfig, at clock: WallClock) -> [Segment] {
    switch self {
    case .todayOnly:
      return effectiveSegments(config, now: clock).segments
    case .permanent:
      return selectedTemplate(config)?.segments ?? []
    }
  }
}

struct SchedulePlanTarget: Hashable {
  let scope: SaveScope
  private let dateKey: String?
  private let templateId: String?

  init(config: AppConfig, scope: SaveScope, dateKey: String) {
    self.scope = scope
    self.dateKey = scope == .todayOnly ? dateKey : nil
    let usesOverride = scope == .todayOnly && hasOverride(config, dateKey: dateKey)
    templateId = usesOverride ? nil : config.selectedTemplateId
  }
}

struct PlanSnapshot: Sendable {
  var segments: [Segment]
  var revision: Int
}

func nowClock(at date: Date = .now, in timeZone: TimeZone = .current) -> WallClock {
  let calendar = Calendar(identifier: .gregorian)
  let comps = calendar.dateComponents(in: timeZone, from: date)
  return WallClock(
    year: comps.year ?? 1970,
    month: comps.month ?? 1,
    day: comps.day ?? 1,
    hour: comps.hour ?? 0,
    minute: comps.minute ?? 0,
    second: comps.second ?? 0
  )
}

struct MenuBarDisplayState {
  let config: AppConfig
  let clock: WallClock
  let snapshot: Snapshot
  let segments: [Segment]
  let usingOverride: Bool
}

final class Services: ObservableObject, @unchecked Sendable {
  static let shared = Services()
  static let staleTodayPlanMessage = "日期已变化，请重新打开今天的计划后再试。"
  static let staleTimelinePlanMessage = "时间轴显示的计划已变更，请重新拖动。"
  static let staleDeleteTargetMessage = "删除目标已变更，请重新确认。"
  static let staleEditorTargetMessage = "编辑目标已变更，请重新打开时段编辑器。"
  static let staleEditorPreviewMessage = "作息计划已变更，请核对预览后重新保存。"
  static let stalePresetRestoreMessage = "恢复默认的模板已变更，请重新确认。"

  enum ChangeKind {
    case all
    case presentation
    case snapshot
  }

  struct LaunchAtLoginState: Equatable {
    var isRegistered = false
    var requiresApproval = false
    var actionError: String?
    var configSaved = true
  }

  private let lock = NSLock()
  private var configStorage = AppConfig()
  private var runtimeStorage = RuntimeState()
  private var effectiveSegmentsStorage: [Segment] = []
  private var snapshotStorage = Snapshot()
  private var snapshotClockStorage = nowClock()
  private var usingOverrideStorage = false
  private var isInitialized = false
  private var dataDirURL: URL = FileManager.default.temporaryDirectory
  private var changeListeners: [UUID: (ChangeKind) -> Void] = [:]
  @MainActor private var launchAtLoginFailure: (requested: Bool, message: String)?

  @Published private(set) var uiRevision: Int = 0
  @MainActor @Published private(set) var launchAtLoginState = LaunchAtLoginState()
  @Published private(set) var settingsWriteError = ""

  private init() {}

  static func resolveDataDirectory() -> URL {
    let env = ProcessInfo.processInfo.environment
    if let custom = env["CLASSTIME_DATA_DIR"], !custom.isEmpty {
      return URL(fileURLWithPath: custom, isDirectory: true).resolvingSymlinksInPath()
    } else if let appSupport = FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask
    ).first {
      return appSupport.appendingPathComponent("ClassTime", isDirectory: true)
    } else {
      return FileManager.default.temporaryDirectory.appendingPathComponent(
        "ClassTime",
        isDirectory: true
      )
    }
  }

  /// 无法安全读取、备份或写入配置时返回 false，绝不覆写原文件或已有备份。
  @discardableResult
  @MainActor
  func initialize() -> Bool {
    lock.lock()
    if isInitialized {
      lock.unlock()
      return true
    }

    dataDirURL = Self.resolveDataDirectory()
    do {
      try FileManager.default.createDirectory(at: dataDirURL, withIntermediateDirectories: true)
    } catch {
      lock.unlock()
      return false
    }

    let rtURL = dataDirURL.appendingPathComponent("runtime-state.json")
    if let rtText = try? String(contentsOf: rtURL, encoding: .utf8) {
      runtimeStorage = parseRuntimeState(rtText)
    }

    let cfgURL = dataDirURL.appendingPathComponent("config.json")
    var loaded = false
    if FileManager.default.fileExists(atPath: cfgURL.path) {
      if let text = try? String(contentsOf: cfgURL, encoding: .utf8),
         let parsed = parseConfig(text) {
        configStorage = parsed
        loaded = true
      } else if !backupCorruptFile(cfgURL) {
        // 在原文件得到可靠备份之前，绝不能写入默认配置。
        lock.unlock()
        return false
      }
    }

    if !loaded {
      let presets = loadBundledPresets()
      var fresh = AppConfig()
      fresh.templates = presets
      fresh.selectedTemplateId = presets.first?.id ?? "custom"
      fresh.revision = 1
      configStorage = fresh
    }

    let today = nowClock().dateKey
    let previousOverrideCount = configStorage.dailyOverrides.count
    pruneOverrides(&configStorage, keepFromDate: today)
    if !loaded || previousOverrideCount != configStorage.dailyOverrides.count {
      bumpRevision(&configStorage)
    }
    recomputeLocked()
    guard persistConfigLocked() else {
      lock.unlock()
      return false
    }
    isInitialized = true
    lock.unlock()

    refreshLaunchAtLoginStatus()
    notifyChanged(.all)
    return true
  }

  // —— 只读快照 ——

  var config: AppConfig {
    lock.lock()
    defer { lock.unlock() }
    return configStorage
  }

  var snapshot: Snapshot {
    lock.lock()
    defer { lock.unlock() }
    return snapshotStorage
  }

  var menuBarDisplayState: MenuBarDisplayState {
    lock.lock()
    defer { lock.unlock() }
    return MenuBarDisplayState(config: configStorage, clock: snapshotClockStorage, snapshot: snapshotStorage,
                               segments: effectiveSegmentsStorage, usingOverride: usingOverrideStorage)
  }

  var currentEffectiveSegments: [Segment] {
    lock.lock()
    defer { lock.unlock() }
    return effectiveSegmentsStorage
  }

  var usingTodayOverride: Bool {
    lock.lock()
    defer { lock.unlock() }
    return usingOverrideStorage
  }

  var todayKey: String {
    nowClock().dateKey
  }

  var dataDirectory: URL {
    lock.lock()
    defer { lock.unlock() }
    return dataDirURL
  }

  var configPath: URL {
    dataDirectory.appendingPathComponent("config.json")
  }

  var runtimePath: URL {
    dataDirectory.appendingPathComponent("runtime-state.json")
  }

  func visibleSegments(at clock: WallClock = nowClock()) -> [Segment] {
    lock.lock()
    let segments = effectiveSegmentsStorage
    let scope: Scope = (configStorage.presentation.scope == .allDay) ? .allDay : .currentBlock
    lock.unlock()

    let indices = visibleSegmentIndices(segments, now: clock, scope: scope)
    return indices.compactMap { $0 < segments.count ? segments[$0] : nil }
  }

  func plan(for now: WallClock) -> PlanSnapshot {
    lock.lock()
    defer { lock.unlock() }
    let eff = effectiveSegments(configStorage, now: now)
    return PlanSnapshot(
      segments: eff.segments,
      revision: configStorage.revision
    )
  }

  // —— 订阅 ——

  @discardableResult
  func addObserver(_ handler: @escaping (ChangeKind) -> Void) -> UUID {
    lock.lock()
    defer { lock.unlock() }
    let token = UUID()
    changeListeners[token] = handler
    return token
  }

  func removeObserver(_ token: UUID) {
    lock.lock()
    defer { lock.unlock() }
    changeListeners.removeValue(forKey: token)
  }

  // —— 变更操作 ——

  @discardableResult
  func applyScheduleEdit(
    _ segments: [Segment], scope: SaveScope, dateKey: String,
    timelineTarget: SchedulePlanTarget? = nil, error: inout String
  ) -> Bool {
    guard validateSegments(segments) else {
      error = "时段存在重叠或时间不合法"
      return false
    }
    return commitScheduleEdit(scope: scope, dateKey: dateKey, error: &error) { config, error in
      if let timelineTarget,
         timelineTarget != SchedulePlanTarget(config: config, scope: scope, dateKey: dateKey) {
        error = Self.staleTimelinePlanMessage
        return nil
      }
      return segments
    }
  }

  func saveEditorSegments(
    _ segments: [Segment], replacing base: [Segment],
    target: SchedulePlanTarget, at clock: WallClock, error: inout String
  ) -> Bool {
    guard validateSegments(segments) else {
      error = "时段存在重叠或时间不合法"
      return false
    }
    let scope = target.scope
    return commitScheduleEdit(scope: scope, dateKey: clock.dateKey, error: &error) { config, error in
      guard target == SchedulePlanTarget(config: config, scope: scope, dateKey: clock.dateKey) else {
        error = Self.staleEditorTargetMessage
        return nil
      }
      guard sortedByStart(scope.segments(in: config, at: clock)) == base else {
        error = Self.staleEditorPreviewMessage
        return nil
      }
      return segments
    }
  }

  func deleteScheduleSegment(
    _ segment: Segment, target: SchedulePlanTarget, at clock: WallClock, error: inout String
  ) -> Bool {
    let scope = target.scope
    return commitScheduleEdit(scope: scope, dateKey: clock.dateKey, error: &error) { config, error in
      let base = scope.segments(in: config, at: clock)
      guard target == SchedulePlanTarget(config: config, scope: scope, dateKey: clock.dateKey),
            base.first(where: { $0.id == segment.id }) == segment else {
        error = Self.staleDeleteTargetMessage
        return nil
      }
      let outcome = removeSegment(base, id: segment.id)
      guard outcome.ok else {
        error = outcome.message
        return nil
      }
      return outcome.segments
    }
  }

  private func commitScheduleEdit(
    scope: SaveScope, dateKey: String, error: inout String,
    makeSegments: (AppConfig, inout String) -> [Segment]?
  ) -> Bool {
    error = ""
    lock.lock()
    guard scope == .permanent || dateKey == nowClock().dateKey else {
      lock.unlock()
      error = Self.staleTodayPlanMessage
      return false
    }
    guard let segments = makeSegments(configStorage, &error) else {
      lock.unlock()
      return false
    }
    var next = configStorage
    switch scope {
    case .todayOnly:
      setOverride(&next, dateKey: dateKey, segments: segments)
    case .permanent:
      guard let idx = next.templates.firstIndex(where: { $0.id == next.selectedTemplateId }) else {
        lock.unlock()
        error = "找不到当前模板"
        return false
      }
      // 只改常规模板；今日覆盖不会在这里被悄悄改写。
      next.templates[idx].segments = segments
    }
    bumpRevision(&next)
    guard commitConfigLocked(next) else {
      lock.unlock()
      error = "无法保存时段，请检查配置文件夹的写入权限"
      return false
    }
    lock.unlock()

    notifyChanged(.all)
    return true
  }

  @discardableResult
  func updatePresentation(_ presentation: PresentationSettings) -> Bool {
    lock.lock()
    var next = configStorage
    next.presentation = presentation
    let saved = commitConfigLocked(next)
    lock.unlock()
    reportSettingsWrite(saved, kind: .presentation)
    return saved
  }

  func updateWidgetOutfits(_ outfits: [WidgetOutfit]) -> Bool {
    lock.lock()
    var next = configStorage
    next.widgetOutfits = outfits
    let saved = commitConfigLocked(next)
    lock.unlock()
    reportSettingsWrite(saved, kind: .snapshot)
    return saved
  }

  func removeWidgetOutfit(matching outfit: WidgetOutfit, error: inout String) -> Bool {
    error = ""
    lock.lock()
    guard let index = configStorage.widgetOutfits.firstIndex(of: outfit) else {
      lock.unlock()
      error = Self.staleDeleteTargetMessage
      return false
    }
    var next = configStorage
    next.widgetOutfits.remove(at: index)
    let saved = commitConfigLocked(next)
    lock.unlock()
    guard saved else {
      error = "删除失败。请检查配置文件夹后重试。"
      return false
    }
    reportSettingsWrite(true, kind: .snapshot)
    return true
  }

  private func reportSettingsWrite(_ saved: Bool, kind: ChangeKind) {
    DispatchQueue.main.async {
      self.settingsWriteError = saved ? "" : "无法保存设置，请检查配置文件夹的写入权限。"
    }
    if saved { notifyChanged(kind) }
  }

  @discardableResult
  func updateNotifications(_ change: (inout NotificationSettings) -> Void) -> Bool {
    lock.lock()
    var next = configStorage
    change(&next.notifications)
    guard next.notifications != configStorage.notifications else {
      lock.unlock()
      return true
    }
    let saved = commitConfigLocked(next)
    lock.unlock()
    reportSettingsWrite(saved, kind: .all)
    return saved
  }

  func setMuted(_ muted: Bool) {
    updateNotifications { $0.muted = muted }
  }

  @MainActor
  func refreshLaunchAtLoginStatus() {
    guard Bundle.main.bundleURL.pathExtension == "app" else { return }
    synchronizeLaunchAtLogin(SMAppService.mainApp.status)
  }

  func openSystemLoginItemsSettings() {
    SMAppService.openSystemSettingsLoginItems()
  }

  @MainActor
  func setLaunchAtLogin(_ enabled: Bool) {
    guard Bundle.main.bundleURL.pathExtension == "app" else {
      launchAtLoginFailure = enabled
        ? (true, "当前以命令行模式运行，请安装 .app 后使用登录启动。")
        : nil
      synchronizeLaunchAtLogin(.notRegistered, userRequested: true)
      return
    }

    let service = SMAppService.mainApp
    var status = service.status
    var errorDetail: String?
    if status.hasLoginRegistration != enabled {
      do {
        if enabled {
          try service.register()
        } else {
          try service.unregister()
        }
      } catch {
        errorDetail = error.localizedDescription
      }
      status = service.status
    }

    if status.hasLoginRegistration == enabled {
      launchAtLoginFailure = nil
    } else {
      let message = errorDetail.map { "无法更改登录启动项：\($0)" }
        ?? "无法更改登录启动项，请检查 macOS 的登录项设置。"
      launchAtLoginFailure = (enabled, message)
    }
    synchronizeLaunchAtLogin(status, userRequested: true)
  }

  @MainActor
  private func synchronizeLaunchAtLogin(_ status: SMAppService.Status, userRequested: Bool = false) {
    let registered = status.hasLoginRegistration
    if launchAtLoginFailure?.requested == registered {
      launchAtLoginFailure = nil
    }

    lock.lock()
    var next = configStorage
    next.launchAtLogin = registered
    let saved = commitConfigLocked(next)
    lock.unlock()

    let state = LaunchAtLoginState(
      isRegistered: registered,
      requiresApproval: status == .requiresApproval,
      actionError: launchAtLoginFailure?.message,
      configSaved: saved
    )
    // Reapply the native switch's value even when a repeated action fails the same way.
    if userRequested || launchAtLoginState != state {
      launchAtLoginState = state
    }
  }

  @discardableResult
  func addTemplate(name: String, copyCurrent: Bool, matching source: Schedule?, error: inout String) -> Bool {
    error = ""
    lock.lock()
    if copyCurrent, selectedTemplate(configStorage) != source {
      lock.unlock()
      error = "复制来源已变更，请重新打开新增模板。"
      return false
    }
    var next = configStorage
    guard createTemplate(&next, name: name, copyCurrent: copyCurrent, error: &error) else {
      lock.unlock()
      return false
    }
    guard commitConfigLocked(next) else {
      lock.unlock()
      error = "无法保存配置，请检查配置文件夹的写入权限"
      return false
    }
    lock.unlock()

    notifyChanged(.all)
    return true
  }

  func renameTemplate(id: String, name: String) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    lock.lock()
    guard let idx = configStorage.templates.firstIndex(where: { $0.id == id }) else {
      lock.unlock()
      return false
    }
    if configStorage.templates[idx].name == trimmed {
      lock.unlock()
      return true
    }
    var next = configStorage
    next.templates[idx].name = trimmed
    let saved = commitConfigLocked(next)
    lock.unlock()

    if saved { notifyChanged(.snapshot) }
    return saved
  }

  @discardableResult
  func selectTemplate(_ templateId: String, error: inout String) -> Bool {
    error = ""
    lock.lock()
    guard findTemplate(configStorage, id: templateId) != nil else {
      lock.unlock()
      error = "模板不存在"
      return false
    }
    if configStorage.selectedTemplateId == templateId {
      lock.unlock()
      return true
    }
    var next = configStorage
    next.selectedTemplateId = templateId
    bumpRevision(&next)
    guard commitConfigLocked(next) else {
      lock.unlock()
      error = "无法切换模板，请检查配置文件夹的写入权限"
      return false
    }
    lock.unlock()

    notifyChanged(.all)
    return true
  }

  func updateActiveWeekdays(
    for templateId: String, error: inout String, _ update: (inout [Int]) -> Void
  ) -> Bool {
    error = ""
    lock.lock()
    guard configStorage.selectedTemplateId == templateId else {
      lock.unlock()
      error = "所选模板已变更，请重新选择重复星期。"
      return false
    }
    guard let idx = configStorage.templates.firstIndex(where: { $0.id == templateId }) else {
      lock.unlock()
      error = "找不到当前模板"
      return false
    }
    var weekdays = configStorage.templates[idx].activeWeekdays
    update(&weekdays)
    let uniqueSorted = Array(Set(weekdays.filter { (1...7).contains($0) })).sorted()
    guard configStorage.templates[idx].activeWeekdays != uniqueSorted else {
      lock.unlock()
      return true
    }
    var next = configStorage
    next.templates[idx].activeWeekdays = uniqueSorted
    bumpRevision(&next)
    guard commitConfigLocked(next) else {
      lock.unlock()
      error = "无法保存重复星期，请检查配置文件夹的写入权限"
      return false
    }
    lock.unlock()

    notifyChanged(.all)
    return true
  }

  @discardableResult
  func restorePreset(matching template: Schedule, error: inout String) -> Bool {
    error = ""
    let presets = loadBundledPresets()
    lock.lock()
    guard configStorage.selectedTemplateId == template.id,
          let idx = configStorage.templates.firstIndex(where: { $0.id == template.id }),
          configStorage.templates[idx] == template else {
      lock.unlock()
      error = Self.stalePresetRestoreMessage
      return false
    }
    guard let match = presets.first(where: { $0.id == template.id }) else {
      lock.unlock()
      error = "这是自定义模板，没有可恢复的随包预设"
      return false
    }
    var next = configStorage
    next.templates[idx] = match
    bumpRevision(&next)
    guard commitConfigLocked(next) else {
      lock.unlock()
      error = "无法恢复默认作息，请检查配置文件夹的写入权限"
      return false
    }
    lock.unlock()

    notifyChanged(.all)
    return true
  }

  func clearTodayOverride(dateKey: String, matching displayed: DailyOverride, error: inout String) -> Bool {
    error = ""
    lock.lock()
    guard dateKey == nowClock().dateKey else {
      lock.unlock()
      error = Self.staleTodayPlanMessage
      return false
    }
    guard configStorage.dailyOverrides[dateKey] == displayed else {
      lock.unlock()
      error = "今日计划已变更，请核对后再撤销。"
      return false
    }
    var next = configStorage
    removeOverride(&next, dateKey: dateKey)
    bumpRevision(&next)
    let saved = commitConfigLocked(next)
    lock.unlock()

    if saved {
      notifyChanged(.all)
    } else {
      error = "无法撤销今日调整，请检查配置文件夹的写入权限。"
    }
    return saved
  }

  func refresh() {
    lock.lock()
    pruneOverrides(&configStorage, keepFromDate: nowClock().dateKey)
    recomputeLocked()
    lock.unlock()

    notifyChanged(.snapshot)
  }

  func tickSnapshotOnly() {
    lock.lock()
    recomputeLocked()
    lock.unlock()
    DispatchQueue.main.async {
      self.uiRevision &+= 1
    }
  }

  func save() {
    lock.lock()
    defer { lock.unlock() }
    guard isInitialized else { return }
    persistConfigLocked()
    persistRuntimeLocked()
  }

  // —— 通知去重 ——

  func takeFreshEvents(_ batch: FiredBatch) -> [BoundaryEvent] {
    lock.lock()
    defer { lock.unlock() }
    let date = Date()
    let age = date.timeIntervalSince(batch.date)
    let dateKey = nowClock(at: date).dateKey
    guard batch.revision == configStorage.revision,
          age >= 0, age < Double(BoundaryWait.lateTolerance + 1),
          batch.events.first?.at.dateKey == dateKey else { return [] }
    let fresh = batch.events.filter { event in
      let key = eventKey(dateKey: dateKey, segmentId: event.segment.id, kind: event.kind,
                         planRevision: batch.revision)
      guard !hasFired(runtimeStorage, key: key) else { return false }
      markFired(&runtimeStorage, key: key)
      return true
    }
    if !fresh.isEmpty { persistRuntimeLocked() }
    return fresh
  }

  func advanceNotificationDate(_ dateKey: String) {
    lock.lock()
    defer { lock.unlock() }
    guard runtimeStorage.lastActiveDate != dateKey else { return }
    // Keep a bounded history across a date change so a clock or time zone reversal
    // cannot make a previously delivered boundary new again.
    runtimeStorage.lastActiveDate = dateKey
    persistRuntimeLocked()
  }

  // —— 内部辅助 ——

  private func commitConfigLocked(_ next: AppConfig) -> Bool {
    guard next != configStorage else { return true }
    let url = dataDirURL.appendingPathComponent("config.json")
    guard writeAtomic(url: url, content: serializeConfig(next)) else { return false }
    configStorage = next
    recomputeLocked()
    return true
  }

  private func recomputeLocked() {
    let now = nowClock()
    let eff = effectiveSegments(configStorage, now: now)
    snapshotClockStorage = now
    effectiveSegmentsStorage = eff.segments
    usingOverrideStorage = eff.fromOverride
    snapshotStorage = evaluate(eff.segments, now: now)
  }

  @discardableResult
  private func persistConfigLocked() -> Bool {
    let url = dataDirURL.appendingPathComponent("config.json")
    return writeAtomic(url: url, content: serializeConfig(configStorage))
  }

  @discardableResult
  private func persistRuntimeLocked() -> Bool {
    let url = dataDirURL.appendingPathComponent("runtime-state.json")
    return writeAtomic(url: url, content: serializeRuntimeState(runtimeStorage))
  }

  @discardableResult
  private func writeAtomic(url: URL, content: String) -> Bool {
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      guard let data = content.data(using: .utf8) else { return false }
      if (try? Data(contentsOf: url)) == data { return true }
      try data.write(to: url, options: [.atomic])
      return true
    } catch {
      return false
    }
  }

  private func backupCorruptFile(_ url: URL) -> Bool {
    let c = nowClock()
    let suffix = String(
      format: ".corrupt-%04d%02d%02d-%02d%02d%02d",
      c.year, c.month, c.day, c.hour, c.minute, c.second
    )
    // 同一秒内多次恢复时，绝不覆盖之前保留下来的备份。
    for attempt in 0..<1000 {
      let extra = attempt == 0 ? "" : "-\(attempt)"
      let backupURL = URL(fileURLWithPath: url.path + suffix + extra)
      if FileManager.default.fileExists(atPath: backupURL.path) {
        continue
      }
      do {
        try FileManager.default.copyItem(at: url, to: backupURL)
        return true
      } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileWriteFileExistsError {
        continue
      } catch {
        return false
      }
    }
    return false
  }

  private func loadBundledPresets() -> [Schedule] {
    var candidateDirs: [URL] = []
    if let resURL = Bundle.main.resourceURL {
      candidateDirs.append(resURL.appendingPathComponent("presets", isDirectory: true))
    }
    let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    candidateDirs.append(execDir.appendingPathComponent("presets", isDirectory: true))
    // 兼容开发态直接 swift run
    var probe = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    for _ in 0..<4 {
      candidateDirs.append(probe.appendingPathComponent("shared/presets", isDirectory: true))
      probe.deleteLastPathComponent()
    }

    var out: [Schedule] = []
    for dir in candidateDirs {
      var found: [Schedule] = []
      for name in ["high-school.json", "university.json"] {
        let file = dir.appendingPathComponent(name)
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let parsed = parsePreset(text) else { continue }
        found.append(parsed)
      }
      if !found.isEmpty {
        out = found
        break
      }
    }

    if out.isEmpty {
      out.append(
        Schedule(
          schemaVersion: 1,
          id: "custom",
          name: "空白模板",
          activeWeekdays: [1, 2, 3, 4, 5],
          segments: []
        )
      )
    }
    return out
  }

  private func notifyChanged(_ kind: ChangeKind) {
    lock.lock()
    let listeners = Array(changeListeners.values)
    lock.unlock()

    DispatchQueue.main.async {
      self.uiRevision &+= 1
      for listener in listeners {
        listener(kind)
      }
    }
  }
}

private extension SMAppService.Status {
  var hasLoginRegistration: Bool { self == .enabled || self == .requiresApproval }
}

// —— 中文界面格式化工具 ——

enum Formatters {
  static func dayStateLabel(_ state: DayState) -> String {
    switch state {
    case .idle: return "空闲"
    case .focus: return "上课中"
    case .shortBreak: return "课间"
    case .longBreak: return "长休息"
    case .lunch: return "午休"
    }
  }

  static func segmentKindLabel(_ kind: SegmentKind) -> String {
    switch kind {
    case .focus: return "上课"
    case .shortBreak: return "课间"
    case .longBreak: return "长休息"
    case .lunch: return "午休"
    }
  }

  static func clock(_ time: TimeOfDay) -> String {
    time.descriptionText
  }

  static func range(_ segment: Segment) -> String {
    "\(segment.start.descriptionText)–\(segment.end.descriptionText)"
  }

  static func range(_ segment: SegmentRef) -> String {
    "\(segment.start.descriptionText)–\(segment.end.descriptionText)"
  }

  static func minutes(_ m: Int) -> String {
    "\(m) 分钟"
  }

  static func percent(_ progress: Double) -> String {
    "\(Int((progress * 100.0).rounded()))%"
  }

  static func elapsed(_ seconds: Int) -> String {
    let clamped = max(0, seconds)
    return String(format: "%02d:%02d", clamped / 60, clamped % 60)
  }

  static func remainingClock(_ seconds: Int) -> String {
    let clamped = max(0, seconds)
    if clamped < 3600 {
      return elapsed(clamped)
    }
    return "\(clamped / 3600):\(elapsed(clamped % 3600))"
  }

  static func weekdayLabel(_ isoWeekday: Int) -> String {
    switch isoWeekday {
    case 1: return "周一"
    case 2: return "周二"
    case 3: return "周三"
    case 4: return "周四"
    case 5: return "周五"
    case 6: return "周六"
    case 7: return "周日"
    default: return "周\(isoWeekday)"
    }
  }

  static func notificationStatus(_ notifications: NotificationSettings) -> String? {
    if !notifications.enabled {
      return "提醒已关闭"
    }
    return notifications.muted ? "提醒已暂停" : nil
  }

  static func menuBarTitle(mode: PresentationSettings.MenuBarDisplayMode, snapshot: Snapshot, now: WallClock) -> String {
    guard mode != .iconOnly else { return "" }

    if let current = snapshot.current {
      let remaining = (current.end.totalMinutes - now.minutesSinceMidnight) * 60 - now.second
      let time = remainingClock(remaining)
      let prefix: String = switch current.kind {
      case .focus: mode == .detailed ? "第\(current.focusOrdinal)节" : ""
      case .shortBreak: "课间"
      case .longBreak: mode == .detailed ? "长休" : "休息"
      case .lunch: "午休"
      }
      return prefix.isEmpty ? time : "\(prefix) \(time)"
    }
    if let next = snapshot.next {
      let time = clock(next.start)
      return mode == .detailed ? "下段 \(time)" : time
    }
    if snapshot.hasSchedule {
      return mode == .detailed ? "今日已结束" : "已结束"
    }
    return mode == .detailed ? "无安排" : ""
  }

  static func statusSummary(snapshot: Snapshot, notifications: NotificationSettings) -> String {
    var parts: [String] = ["“上课”时间到！"]
    if let current = snapshot.current {
      if current.kind == .focus {
        parts.append("第 \(current.focusOrdinal) 节 \(percent(snapshot.progress))")
      } else {
        parts.append(segmentKindLabel(current.kind))
      }
    } else if let next = snapshot.next {
      parts.append("下一节 \(clock(next.start))")
    } else if snapshot.hasSchedule {
      parts.append("今日已结束")
    } else {
      parts.append("今天没有安排")
    }
    if let status = notificationStatus(notifications) {
      parts.append(status)
    }
    return parts.joined(separator: " · ")
  }
}
