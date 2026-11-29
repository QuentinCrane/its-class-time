import AppKit
import SwiftUI

struct TemplateNameField: NSViewRepresentable {
  @Binding var text: String
  let onSubmit: () -> Void

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField()
    field.cell = TemplateNameCell(textCell: text)
    field.isBezeled = true
    field.bezelStyle = .roundedBezel
    field.isEditable = true
    field.isSelectable = true
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.placeholderString = "新模板"
    field.setAccessibilityLabel("新模板名称")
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
    var field: TemplateNameField

    init(field: TemplateNameField) { self.field = field }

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

private final class TemplateNameCell: NSTextFieldCell {
  private lazy var editor: NSTextView = {
    let editor = TemplateNameEditor(frame: .zero)
    editor.isFieldEditor = true
    return editor
  }()

  override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
}

private final class TemplateNameEditor: NSTextView {
  private static let maximumTypedLength = 80
  private var textReplacedByComposition = ""
  private var isReadingSelection = false

  override func insertText(_ input: Any, replacementRange: NSRange) {
    let range = resolvedRange(replacementRange)
    let insertion = (input as? NSAttributedString)?.string ?? (input as? String) ?? ""
    let length = string.utf16.count - range.length + insertion.utf16.count
    if !isReadingSelection, !insertion.isEmpty, length > Self.maximumTypedLength {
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
    if !isReadingSelection, hasMarkedText(), string.utf16.count > Self.maximumTypedLength {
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
