import AppKit
import SwiftUI

struct DisplayMonitorPicker: NSViewRepresentable {
  let displays: [DisplayChoice]
  let missingDisplayID: String?
  @Binding var selection: String

  private struct Entry: Equatable {
    let id: String
    let title: String
    var isEnabled = true
  }

  private var entries: [Entry] {
    var entries = [Entry(id: "", title: "跟随系统主显示器")]
    entries += displays.map { Entry(id: $0.id, title: $0.label) }
    if let missingDisplayID {
      entries.append(Entry(id: missingDisplayID, title: "上次选择的显示器不可用", isEnabled: false))
    }
    return entries
  }

  func makeNSView(context: Context) -> NSPopUpButton {
    let button = NSPopUpButton(frame: .zero, pullsDown: false)
    button.autoenablesItems = false
    button.cell?.lineBreakMode = .byTruncatingTail
    button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    button.setAccessibilityLabel("组件所在显示器")
    context.coordinator.attach(to: button)
    return button
  }

  func updateNSView(_ button: NSPopUpButton, context: Context) {
    button.isEnabled = context.environment.isEnabled
    context.coordinator.picker = self
    context.coordinator.refreshMenu()
  }

  func makeCoordinator() -> Coordinator { Coordinator(picker: self) }

  @MainActor
  final class Coordinator: NSObject {
    var picker: DisplayMonitorPicker
    private weak var button: NSPopUpButton?
    private var displayedEntries: [Entry] = []
    private var isTracking = false

    init(picker: DisplayMonitorPicker) {
      self.picker = picker
    }

    func attach(to button: NSPopUpButton) {
      self.button = button
      button.target = self
      button.action = #selector(selectionChanged(_:))
      guard let menu = button.menu else { return }
      NotificationCenter.default.addObserver(
        self, selector: #selector(didBeginTracking(_:)), name: NSMenu.didBeginTrackingNotification, object: menu
      )
      NotificationCenter.default.addObserver(
        self, selector: #selector(didEndTracking(_:)), name: NSMenu.didEndTrackingNotification, object: menu
      )
    }

    func refreshMenu() {
      guard !isTracking, let button, let menu = button.menu else { return }
      let entries = picker.entries
      if entries != displayedEntries {
        button.removeAllItems()
        for entry in entries {
          let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
          item.representedObject = entry.id
          item.isEnabled = entry.isEnabled
          menu.addItem(item)
        }
        displayedEntries = entries
      }
      selectSavedDisplay(in: button)
    }

    private func selectSavedDisplay(in button: NSPopUpButton) {
      let saved = picker.selection
      if (button.selectedItem?.representedObject as? String) != saved {
        button.select(button.itemArray.first { ($0.representedObject as? String) == saved })
      }
    }

    @objc private func selectionChanged(_ button: NSPopUpButton) {
      if let item = button.selectedItem, item.isEnabled, let id = item.representedObject as? String {
        picker.selection = id
      }
      selectSavedDisplay(in: button)
    }

    @objc private func didBeginTracking(_ notification: Notification) {
      isTracking = true
    }

    @objc private func didEndTracking(_ notification: Notification) {
      isTracking = false
      DispatchQueue.main.async { [weak self] in self?.refreshMenu() }
    }
  }
}
