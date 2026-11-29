import AppKit
import ClassTimeEngine
import SwiftUI

struct WidgetHexColorInput: NSViewRepresentable {
  let title: String
  @Binding var value: String

  func makeCoordinator() -> Coordinator { Coordinator(input: self) }

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField(string: "")
    field.isBezeled = true
    field.bezelStyle = .roundedBezel
    field.usesSingleLineMode = true
    field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    field.placeholderString = "系统"
    field.toolTip = "输入六位 RGB 色值，例如 #3366CC。"
    field.setAccessibilityLabel("\(title)十六进制色值")
    field.setAccessibilityHelp(field.toolTip)
    field.delegate = context.coordinator
    context.coordinator.install(field)
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    field.isEnabled = context.environment.isEnabled
    context.coordinator.update(input: self)
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    private var input: WidgetHexColorInput
    private weak var field: NSTextField?
    private var displayedValue: String

    init(input: WidgetHexColorInput) {
      self.input = input
      displayedValue = input.value
    }

    func install(_ field: NSTextField) {
      self.field = field
      showCurrentValue()
    }

    func update(input: WidgetHexColorInput) {
      self.input = input
      if displayedValue != input.value { showCurrentValue() }
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let editor = field?.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
      guard displayedValue == input.value else {
        showCurrentValue()
        return
      }
      let trimmed = editor.string.trimmingCharacters(in: .whitespacesAndNewlines)
      let hex = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
      guard isValidHexColor(hex) else { return }
      let normalized = hex.uppercased()
      guard normalized != input.value else { return }
      input.value = normalized
      displayedValue = input.value
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      showCurrentValue()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard !textView.hasMarkedText(),
            command == #selector(NSResponder.insertNewline(_:))
              || command == #selector(NSResponder.cancelOperation(_:)) else { return false }
      showCurrentValue()
      return true
    }

    private func showCurrentValue() {
      displayedValue = input.value
      let text = displayedValue.isEmpty ? "" : "#\(displayedValue)"
      field?.stringValue = text
      if let editor = field?.currentEditor(), editor.string != text {
        editor.string = text
        editor.selectedRange = NSRange(location: text.utf16.count, length: 0)
      }
    }
  }
}
