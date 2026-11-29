import AppKit
import SwiftUI

struct NameTextField: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let accessibilityLabel: String
  let maximumTypedLength: Int
  let onSubmit: () -> Void

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField()
    let cell = NameTextFieldCell(textCell: text)
    cell.editor.maximumTypedLength = maximumTypedLength
    field.cell = cell
    field.isBezeled = true
    field.bezelStyle = .roundedBezel
    field.isEditable = true
    field.isSelectable = true
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.placeholderString = placeholder
    field.setAccessibilityLabel(accessibilityLabel)
    field.delegate = context.coordinator
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.field = self
    field.isEnabled = context.environment.isEnabled
    if field.currentEditor() == nil && field.stringValue != text {
      field.stringValue = text
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(field: self) }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var field: NameTextField

    init(field: NameTextField) { self.field = field }

    func controlTextDidChange(_ notification: Notification) {
      guard let input = notification.object as? NSTextField else { return }
      field.text = input.stringValue
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard command == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
      field.text = textView.string
      field.onSubmit()
      return true
    }
  }
}

private final class NameTextFieldCell: NSTextFieldCell {
  let editor: NameTextFieldEditor = {
    let editor = NameTextFieldEditor(frame: .zero)
    editor.isFieldEditor = true
    return editor
  }()

  override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
}

private final class NameTextFieldEditor: NSTextView {
  var maximumTypedLength = Int.max
  private var textReplacedByComposition = ""
  private var isReadingSelection = false

  override func insertText(_ input: Any, replacementRange: NSRange) {
    let range = resolvedRange(replacementRange)
    let insertion = (input as? NSAttributedString)?.string ?? (input as? String) ?? ""
    let length = string.utf16.count - range.length + insertion.utf16.count
    if !isReadingSelection, !insertion.isEmpty, length > maximumTypedLength {
      if hasMarkedText(), range == markedRange() {
        super.insertText(textReplacedByComposition, replacementRange: range)
      }
      return
    }
    super.insertText(input, replacementRange: replacementRange)
  }

  override func setMarkedText(_ input: Any, selectedRange: NSRange, replacementRange: NSRange) {
    if !hasMarkedText() {
      textReplacedByComposition = (string as NSString).substring(with: resolvedRange(replacementRange))
    }
    super.setMarkedText(input, selectedRange: selectedRange, replacementRange: replacementRange)
  }

  override func unmarkText() {
    if !isReadingSelection, hasMarkedText(), string.utf16.count > maximumTypedLength {
      super.insertText(textReplacedByComposition, replacementRange: markedRange())
    } else {
      super.unmarkText()
    }
  }

  // WinUI TextBox.MaxLength limits typing. AppKit still handles pasted selections.
  override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
    isReadingSelection = true
    defer { isReadingSelection = false }
    return super.readSelection(from: pasteboard, type: type)
  }

  private func resolvedRange(_ range: NSRange) -> NSRange {
    if range.location != NSNotFound { return range }
    return hasMarkedText() ? markedRange() : selectedRange()
  }
}
