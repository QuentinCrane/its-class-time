// macOS 应用入口与常驻生命周期：
// 单实例互斥与唤醒、NSStatusItem 菜单栏常驻、NSPanel 悬浮窗、SwiftUI 设置窗、系统唤醒/时钟核查与即时通知。
import AppKit
import ClassTimeEngine
import Darwin
import Foundation

private let activateExistingNotificationName = Notification.Name("com.classtime.ItsClassTime.activate")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private var overlay: OverlayController?
  private var settingsWindow: SettingsWindowController?
  private var menuBar: MenuBarController?
  private var monitor: BoundaryMonitor?
  private let visualAlerts = VisualAlertController()
  private var observerToken: UUID?
  private var systemObservers: [(NotificationCenter, NSObjectProtocol)] = []
  private var lockFileDescriptor: Int32 = -1
  private var isExiting = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    let services = Services.shared
    let dataDir = Services.resolveDataDirectory()
    let isFirstLaunch = !FileManager.default.fileExists(
      atPath: dataDir.appendingPathComponent("config.json").path
    )

    let instance = acquireSingleInstanceLock(dataDirectory: dataDir)
    if instance == .alreadyRunning {
      DistributedNotificationCenter.default().postNotificationName(
        activateExistingNotificationName,
        object: dataDir.path,
        userInfo: nil,
        deliverImmediately: true
      )
      NSApp.terminate(nil)
      return
    }

    guard instance == .acquired, services.initialize() else {
      let message =
        "无法安全读取、备份或写入配置，应用已停止启动。\n"
        + "原有配置或已创建的备份已保留。\n"
        + "请检查该文件及其文件夹的访问权限，然后重试。\n\n"
        + dataDir.appendingPathComponent("config.json").path
      if ProcessInfo.processInfo.environment["CLASSTIME_HEADLESS_SMOKE"] == nil {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "“上课”时间到！"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
      } else {
        fputs("\(message)\n", stderr)
      }
      releaseSingleInstanceLock()
      NSApp.terminate(nil)
      return
    }

    // 默认以菜单栏常驻模式启动，不抢占前台应用焦点；打开设置时再切换为标准窗口模式。
    NSApp.setActivationPolicy(.accessory)

    MainMenuBuilder.install(
      onOpenSettings: { [weak self] in self?.showSettings() },
      onQuit: { [weak self] in self?.exitApplication() }
    )

    NotificationService.shared.register { [weak self] in
      Task { @MainActor in
        self?.showSettings()
      }
    }

    let overlayController = OverlayController()
    let menuBarController = MenuBarController { [weak self] cmd in
      self?.handleMenuCommand(cmd)
    }
    overlayController.onDisplayTick = { [weak menuBarController] in
      menuBarController?.refresh()
    }
    overlay = overlayController
    menuBar = menuBarController

    observerToken = services.addObserver { [weak self] change in
      guard let self, !self.isExiting else { return }
      if change == .all {
        self.monitor?.requestRefresh()
        let notifications = Services.shared.config.notifications
        if !notifications.enabled || notifications.muted || !notifications.visuals.hasEnabledEffect {
          self.visualAlerts.stop()
        }
      }
      self.applyState(presentationOnly: change == .presentation)
    }

    let boundaryMonitor = BoundaryMonitor()
    boundaryMonitor.start { [weak self] batch in
      Task { @MainActor in
        guard let self, self.monitor?.isCurrent(batch) == true else { return }
        let events = Services.shared.takeFreshEvents(batch)
        if !events.isEmpty {
          NotificationService.shared.showBoundary(events: events, isCurrent: { [weak self] in
            self?.monitor?.isCurrent(batch) == true
              && Services.shared.config.revision == batch.revision
              && (0..<Double(BoundaryWait.lateTolerance + 1)).contains(Date().timeIntervalSince(batch.date))
          }, onDelivered: { [weak self] alert in
            self?.visualAlerts.showBoundary(alert)
          })
        }
        Services.shared.refresh()
      }
    }
    monitor = boundaryMonitor

    registerSystemObservers()
    applyState(presentationOnly: false)

    let env = ProcessInfo.processInfo.environment
    if env["CLASSTIME_SHOW_SETTINGS"] != nil || isFirstLaunch {
      if env["CLASSTIME_HEADLESS_SMOKE"] == nil {
        showSettings()
      }
    }

    // 可选自动化冒烟检查：验证单进程启动、状态加载与悬浮窗装配后安全退出
    if let smokeSecStr = env["CLASSTIME_SMOKE_EXIT_AFTER_MS"],
       let ms = Double(smokeSecStr), ms > 0 {
      DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000.0) { [weak self] in
        self?.exitApplication()
      }
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // 关闭设置窗口 != 退出应用
    false
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    guard monitor != nil else { return }
    NotificationService.shared.refreshAuthorizationStatus()
    Services.shared.refreshLaunchAtLoginStatus()
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    showSettings()
    return true
  }

  func applicationWillTerminate(_ notification: Notification) {
    cleanupBeforeExit()
  }

  // MARK: - 单实例锁与二次打开激活

  private func releaseSingleInstanceLock() {
    if lockFileDescriptor >= 0 {
      _ = lockf(lockFileDescriptor, F_ULOCK, 0)
      Darwin.close(lockFileDescriptor)
      lockFileDescriptor = -1
    }
  }

  private enum InstanceLock {
    case acquired, alreadyRunning, unavailable
  }

  private func acquireSingleInstanceLock(dataDirectory: URL) -> InstanceLock {
    do {
      try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
    } catch {
      return .unavailable
    }
    let lockPath = dataDirectory.appendingPathComponent("instance.lock").path
    let fd = Darwin.open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { return .unavailable }
    if lockf(fd, F_TLOCK, 0) != 0 {
      let failure = errno
      Darwin.close(fd)
      return failure == EAGAIN || failure == EACCES ? .alreadyRunning : .unavailable
    }
    lockFileDescriptor = fd

    let targetPath = dataDirectory.path
    let center = DistributedNotificationCenter.default()
    let token = center.addObserver(
      forName: activateExistingNotificationName,
      object: targetPath,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        self?.showSettings()
      }
    }
    systemObservers.append((center, token))
    return .acquired
  }

  // MARK: - 睡眠唤醒、系统时钟与时区变化监听（重锚当下，不补发旧事件）

  private func registerSystemObservers() {
    guard let monitor else { return }
    let wsCenter = NSWorkspace.shared.notificationCenter
    let sleepObserver = wsCenter.addObserver(
      forName: NSWorkspace.willSleepNotification, object: nil, queue: nil
    ) { [weak monitor] _ in
      monitor?.setSleeping(true)
    }
    systemObservers.append((wsCenter, sleepObserver))
    let wakeObserver = wsCenter.addObserver(
      forName: NSWorkspace.didWakeNotification,
      object: nil,
      queue: nil
    ) { [weak monitor] _ in
      monitor?.setSleeping(false)
      Services.shared.refresh()
    }
    systemObservers.append((wsCenter, wakeObserver))

    let nc = NotificationCenter.default
    for name in [
      Notification.Name.NSSystemClockDidChange,
      Notification.Name.NSSystemTimeZoneDidChange,
    ] {
      let observer = nc.addObserver(forName: name, object: nil, queue: nil) { [weak monitor] _ in
        monitor?.requestRefresh()
        Services.shared.refresh()
      }
      systemObservers.append((nc, observer))
    }
  }

  // MARK: - 界面同步与菜单命令

  private func applyState(presentationOnly: Bool) {
    guard !isExiting else { return }
    let cfg = Services.shared.config

    if let overlay {
      if cfg.presentation.visible {
        if !overlay.isVisible {
          overlay.showOverlay()
        } else if presentationOnly {
          overlay.applyPresentation()
        } else {
          overlay.applyState()
        }
      } else if overlay.isVisible {
        overlay.hideOverlay()
      }
      menuBar?.setOverlayTicking(overlay.isVisible && cfg.presentation.visible)
    }
    menuBar?.refresh()
  }

  private func showSettings() {
    guard !isExiting, lockFileDescriptor >= 0 else { return }
    if settingsWindow == nil {
      settingsWindow = SettingsWindowController(
        onRequestQuit: { [weak self] in self?.exitApplication() },
        onTestVisual: { [weak self] in self?.visualAlerts.showPreview() ?? "" }
      )
    }
    settingsWindow?.show()
  }

  private func handleMenuCommand(_ command: MenuBarController.Command) {
    let services = Services.shared
    var pres = services.config.presentation

    switch command {
    case .openSettings:
      showSettings()
    case .toggleOverlay:
      pres.visible.toggle()
      services.updatePresentation(pres)
    case .viewBar:
      pres.view = .bar
      services.updatePresentation(pres)
    case .viewRing:
      pres.view = .ring
      services.updatePresentation(pres)
    case .viewScreenEdge:
      pres.view = .screenEdge
      services.updatePresentation(pres)
    case .scopeCurrentBlock:
      pres.scope = .currentBlock
      services.updatePresentation(pres)
    case .scopeAllDay:
      pres.scope = .allDay
      services.updatePresentation(pres)
    case .menuBarDisplay(let mode):
      pres.menuBarDisplay = mode
      services.updatePresentation(pres)
    case .glassStyle(let style):
      pres.glassStyle = style
      services.updatePresentation(pres)
    case .toggleMute:
      services.setMuted(!services.config.notifications.muted)
    case .quit:
      exitApplication()
    }
  }

  func exitApplication() {
    guard !isExiting else { return }
    cleanupBeforeExit()
    NSApp.terminate(nil)
  }

  private func cleanupBeforeExit() {
    guard !isExiting else { return }
    isExiting = true
    if let token = observerToken {
      Services.shared.removeObserver(token)
      observerToken = nil
    }
    for (center, token) in systemObservers { center.removeObserver(token) }
    systemObservers.removeAll()
    monitor?.stop()
    monitor = nil
    visualAlerts.stop()
    menuBar?.destroy()
    menuBar = nil
    overlay?.close()
    overlay = nil
    settingsWindow?.forceCloseForExit()
    settingsWindow = nil
    Services.shared.save()
    releaseSingleInstanceLock()
  }
}

@main
struct ItsClassTimeMain {
  static func main() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
  }
}
