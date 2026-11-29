// 系统即时通知适配器：仅在边界到达时使用 UNUserNotificationCenter (trigger: nil) 立即投递。
// 绝不预排整天计划通知，绝不绘制伪系统通知窗口。
import AppKit
import ClassTimeEngine
import Foundation
import UserNotifications

struct BoundaryAlert: Equatable {
  let title: String
  let body: String
  let stageBadge: String
  let rangeText: String
  let clockTime: TimeOfDay
  let accentKind: SegmentKind
}

@MainActor
final class NotificationService: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
  static let shared = NotificationService()

  enum Permission: Equatable {
    case checking, notDetermined, denied, authorized, provisional, ephemeral, unavailable

    init(_ status: UNAuthorizationStatus) {
      switch status {
      case .notDetermined: self = .notDetermined
      case .denied: self = .denied
      case .authorized: self = .authorized
      case .provisional: self = .provisional
      case .ephemeral: self = .ephemeral
      @unknown default: self = .unavailable
      }
    }

    var allowsDelivery: Bool {
      self == .authorized || self == .provisional || self == .ephemeral
    }

    var label: String {
      switch self {
      case .checking: return "正在检查权限…"
      case .notDetermined: return "尚未请求系统通知权限"
      case .denied: return "系统已关闭本应用的通知（可在系统设置中开启）"
      case .authorized: return "系统通知已允许"
      case .provisional: return "系统通知已允许（静默投递）"
      case .ephemeral: return "系统通知临时允许"
      case .unavailable: return "当前无法使用 macOS 系统通知"
      }
    }
  }

  struct Authorization: Equatable {
    let permission: Permission
    let alertsEnabled: Bool

    var allowsVisualAlert: Bool { permission == .authorized && alertsEnabled }

    var label: String {
      if permission == .authorized && !alertsEnabled {
        return "系统通知已允许（屏幕提示已关闭）"
      }
      return permission.label
    }
  }

  @Published private(set) var authorization = Authorization(permission: .checking, alertsEnabled: false)
  var permission: Permission { authorization.permission }
  private var onActivate: (() -> Void)?
  private var authorizationRequest: Task<Void, Error>?
  private var settingsReadID: UInt64 = 0
  private var appliedSettingsReadID: UInt64 = 0

  private var center: UNUserNotificationCenter? {
    guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else {
      return nil
    }
    return .current()
  }

  func register(onActivate: @escaping () -> Void) {
    self.onActivate = onActivate
    center?.delegate = self
    refreshAuthorizationStatus(requestIfNeeded: true)
  }

  func refreshAuthorizationStatus(requestIfNeeded: Bool = false) {
    Task {
      guard let center else {
        authorization = Authorization(permission: .unavailable, alertsEnabled: false)
        return
      }
      if requestIfNeeded {
        try? await requestAuthorizationIfNeeded(using: center)
      } else {
        await readSettings(using: center)
      }
    }
  }

  func showBoundary(
    events: [BoundaryEvent],
    isCurrent: @escaping @MainActor () -> Bool,
    onDelivered: @escaping @MainActor (BoundaryAlert) -> Void
  ) {
    guard let center else { return }
    Task {
      await readSettings(using: center)
      guard permission.allowsDelivery, isCurrent(),
            let message = Self.compose(events: events, settings: Services.shared.config.notifications)
      else { return }
      let shouldShowVisualAlert = authorization.allowsVisualAlert
      do {
        try await deliver(title: message.title, body: message.body, using: center)
        if shouldShowVisualAlert, authorization.allowsVisualAlert, isCurrent() {
          onDelivered(message)
        }
      } catch {
        NSLog("ClassTime notification delivery failed: %@", error.localizedDescription)
      }
    }
  }

  func sendTestNotification() async -> String {
    guard let center else {
      return "发送失败：请运行打包后的 ItsClassTime.app。"
    }
    do {
      try await requestAuthorizationIfNeeded(using: center)
    } catch {
      return "无法请求通知权限：\(error.localizedDescription)"
    }
    guard permission.allowsDelivery else {
      return "未获得系统通知权限，请在「系统设置 → 通知」中允许 It's Class Time!。"
    }
    do {
      try await deliver(title: "通知正常", body: "到边界时，会像这样提醒你", using: center)
      return "已请求 macOS 投递测试通知。"
    } catch {
      return "投递失败：\(error.localizedDescription)"
    }
  }

  func openSystemNotificationSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
      NSWorkspace.shared.open(url)
    }
  }

  private func readSettings(using center: UNUserNotificationCenter) async {
    settingsReadID += 1
    let readID = settingsReadID
    let settings = await center.notificationSettings()
    guard readID > appliedSettingsReadID else { return }
    appliedSettingsReadID = readID
    authorization = Authorization(
      permission: Permission(settings.authorizationStatus),
      alertsEnabled: settings.alertSetting == .enabled && settings.alertStyle != .none
    )
  }

  private func requestAuthorizationIfNeeded(using center: UNUserNotificationCenter) async throws {
    await readSettings(using: center)
    guard permission == .notDetermined else { return }
    if let authorizationRequest {
      try await authorizationRequest.value
      return
    }
    let request = Task {
      _ = try await center.requestAuthorization(options: [.alert, .sound])
      await readSettings(using: center)
    }
    authorizationRequest = request
    defer { authorizationRequest = nil }
    try await request.value
  }

  private func deliver(title: String, body: String, using center: UNUserNotificationCenter) async throws {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    try await center.add(UNNotificationRequest(
      identifier: "classtime.\(UUID().uuidString)", content: content, trigger: nil
    ))
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list, .sound])
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    Task { @MainActor in self.onActivate?() }
    completionHandler()
  }

  // MARK: - 事件文案与相邻边界合并（与 Windows NotificationService 对等）

  static func compose(
    events rawEvents: [BoundaryEvent],
    settings: NotificationSettings
  ) -> BoundaryAlert? {
    guard settings.enabled && !settings.muted else { return nil }

    func isAllowed(_ kind: BoundaryKind) -> Bool {
      switch kind {
      case .focusStart, .focusEnd:
        return settings.focusBoundaries
      case .lunchStart, .lunchEnd:
        return settings.lunchBoundaries
      case .breakStart, .breakEnd, .longBreakStart, .longBreakEnd:
        return settings.restBoundaries
      }
    }

    let events = rawEvents.filter { isAllowed($0.kind) }
    guard !events.isEmpty else { return nil }

    func priority(_ kind: BoundaryKind) -> Int {
      switch kind {
      case .focusStart, .focusEnd: return 5
      case .lunchStart, .lunchEnd: return 4
      case .longBreakStart, .longBreakEnd: return 3
      case .breakStart, .breakEnd: return 2
      }
    }

    func isStart(_ kind: BoundaryKind) -> Bool {
      switch kind {
      case .focusStart, .breakStart, .longBreakStart, .lunchStart: return true
      default: return false
      }
    }

    func ordinalText(_ seg: SegmentRef) -> String {
      "第 \(seg.focusOrdinal) 节"
    }

    func alert(_ event: BoundaryEvent, title: String, body: String, stage: String) -> BoundaryAlert {
      let segment = event.segment
      return BoundaryAlert(
        title: title, body: body, stageBadge: stage, rangeText: Formatters.range(segment),
        clockTime: isStart(event.kind) ? segment.start : segment.end, accentKind: segment.kind
      )
    }

    func restText(_ seg: SegmentRef) -> String {
      switch seg.kind {
      case .lunch: return "午休时间，按今天的安排稍作休息"
      case .longBreak: return "长休息 \(Formatters.minutes(seg.durationMinutes))"
      case .shortBreak: return "课间休息 \(Formatters.minutes(seg.durationMinutes))"
      case .focus: return ""
      }
    }

    var focusEnd: BoundaryEvent?
    var bestStart: BoundaryEvent?
    var bestEnd: BoundaryEvent?

    for ev in events {
      if ev.kind == .focusEnd { focusEnd = ev }
      if isStart(ev.kind) {
        if bestStart == nil || priority(ev.kind) > priority(bestStart!.kind) {
          bestStart = ev
        }
      } else {
        if bestEnd == nil || priority(ev.kind) > priority(bestEnd!.kind) {
          bestEnd = ev
        }
      }
    }

    if let start = bestStart {
      let seg = start.segment
      switch start.kind {
      case .focusStart:
        return alert(
          start, title: "开始啦",
          body: "\(ordinalText(seg))开始了（\(Formatters.range(seg))）",
          stage: ordinalText(seg)
        )
      case .lunchStart:
        let title = (focusEnd != nil) ? "下课了" : "午休时间"
        let body = if let fe = focusEnd {
          "\(ordinalText(fe.segment))结束，\(restText(seg))"
        } else {
          restText(seg)
        }
        return alert(start, title: title, body: body, stage: "午休时间")
      case .breakStart, .longBreakStart:
        let title = (focusEnd != nil) ? "下课了" : "休息一下"
        let body = if let fe = focusEnd {
          "\(ordinalText(fe.segment))结束，\(restText(seg))"
        } else {
          restText(seg)
        }
        let stage = seg.kind == .longBreak ? "长休息" : "课间休息"
        return alert(start, title: title, body: body, stage: stage)
      default:
        break
      }
    }

    if let fe = focusEnd {
      return alert(
        fe, title: "下课了",
        body: "\(ordinalText(fe.segment))结束，记得活动一下",
        stage: "\(ordinalText(fe.segment))结束"
      )
    }

    if let end = bestEnd {
      switch end.kind {
      case .lunchEnd:
        return alert(end, title: "午休结束", body: "接下来准备进入下午的安排", stage: "午休结束")
      case .longBreakEnd:
        return alert(end, title: "休息结束", body: "准备好下一段安排", stage: "休息结束")
      case .breakEnd:
        return alert(end, title: "继续加油", body: "课间结束，准备好下一节", stage: "课间结束")
      default:
        return nil
      }
    }
    return nil
  }
}
