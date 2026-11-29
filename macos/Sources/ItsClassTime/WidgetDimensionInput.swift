import AppKit
import SwiftUI

struct WidgetDimensionInput: NSViewRepresentable {
  @Environment(\.locale) private var locale
  let title: String
  @Binding var value: Int
  let limits: ClosedRange<Int>

  func makeCoordinator() -> Coordinator { Coordinator(input: self) }

  func makeNSView(context: Context) -> NSStackView {
    let field = NSTextField(string: "")
    field.isBezeled = true
    field.bezelStyle = .roundedBezel
    field.usesSingleLineMode = true
    field.alignment = .right
    field.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    field.setAccessibilityLabel("\(title)（点）")
    field.widthAnchor.constraint(equalToConstant: 62).isActive = true
    field.delegate = context.coordinator

    let stepper = NSStepper()
    stepper.controlSize = .small
    stepper.minValue = Double(limits.lowerBound)
    stepper.maxValue = Double(limits.upperBound)
    stepper.increment = 1
    stepper.valueWraps = false
    stepper.setAccessibilityLabel("调整\(title)")
    stepper.target = context.coordinator
    stepper.action = #selector(Coordinator.step(_:))
    context.coordinator.install(field: field, stepper: stepper)

    let row = WidgetDimensionRow(views: [field, stepper])
    row.coordinator = context.coordinator
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 4
    return row
  }

  func updateNSView(_ view: NSStackView, context: Context) {
    context.coordinator.update(input: self, isEnabled: context.environment.isEnabled)
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    private var input: WidgetDimensionInput
    private let formatter = NumberFormatter()
    private weak var field: NSTextField?
    private weak var stepper: NSStepper?
    private var displayedValue: Int
    private var scrollRemainder: CGFloat = 0

    init(input: WidgetDimensionInput) {
      self.input = input
      displayedValue = input.value
      super.init()
      formatter.locale = input.locale
      formatter.numberStyle = .decimal
    }

    func install(field: NSTextField, stepper: NSStepper) {
      self.field = field
      self.stepper = stepper
      show(input.value)
    }

    func update(input: WidgetDimensionInput, isEnabled: Bool) {
      self.input = input
      field?.isEnabled = isEnabled
      stepper?.isEnabled = isEnabled
      if formatter.locale != input.locale || displayedValue != input.value {
        formatter.locale = input.locale
        show(input.value)
      }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      scrollRemainder = 0
      guard let field else { return }
      commit(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      let increment: Int
      switch command {
      case #selector(NSResponder.insertNewline(_:)): increment = 0
      case #selector(NSResponder.moveUp(_:)): increment = 1
      case #selector(NSResponder.moveDown(_:)): increment = -1
      case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): increment = 10
      case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): increment = -10
      case #selector(NSResponder.cancelOperation(_:)):
        show(input.value)
        return true
      default: return false
      }
      commit(textView.string, increment: increment)
      return true
    }

    @objc func step(_ sender: NSStepper) {
      guard let field else { return }
      commit(field.currentEditor()?.string ?? field.stringValue, increment: sender.integerValue - displayedValue)
    }

    func scroll(_ event: NSEvent, in row: NSView) -> Bool {
      guard let field, field.isEnabled, let window = field.window, window.isKeyWindow,
            let editor = field.currentEditor() as? NSTextView,
            window.firstResponder === editor, !editor.hasMarkedText() else {
        scrollRemainder = 0
        return false
      }
      let location = event.window == nil
        ? window.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
      guard row.bounds.contains(row.convert(location, from: nil)) else {
        scrollRemainder = 0
        return false
      }

      let phase = event.phase
      if !phase.intersection([.mayBegin, .began]).isEmpty { scrollRemainder = 0 }
      defer {
        if !phase.intersection([.ended, .cancelled]).isEmpty { scrollRemainder = 0 }
      }
      let delta = event.scrollingDeltaY
      guard !phase.contains(.cancelled), delta.isFinite, abs(delta) > abs(event.scrollingDeltaX) else { return false }
      if !event.momentumPhase.isEmpty { return true }

      if event.hasPreciseScrollingDeltas {
        let line = max(1, row.enclosingScrollView?.verticalLineScroll ?? 10)
        scrollRemainder += delta
        let span = CGFloat(input.limits.upperBound - input.limits.lowerBound)
        let steps = Int(min(span, max(-span, scrollRemainder / line)))
        scrollRemainder.formTruncatingRemainder(dividingBy: line)
        if steps != 0 { commit(editor.string, increment: steps) }
      } else {
        scrollRemainder = 0
        commit(editor.string, increment: delta > 0 ? 1 : -1)
      }
      return true
    }

    private func commit(_ text: String, increment: Int = 0) {
      let current = input.value
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard displayedValue == current, !trimmed.isEmpty else {
        show(current)
        return
      }
      let number = parse(trimmed) ?? Double(current)
      let lower = Double(input.limits.lowerBound)
      let upper = Double(input.limits.upperBound)
      let bounded = min(upper, max(lower, number))
      let next = Int(min(upper, max(lower, bounded + Double(increment))).rounded())
      if next != current { input.value = next }
      show(input.value)
    }

    private func parse(_ text: String) -> Double? {
      var value: AnyObject?
      let length = text.utf16.count
      var range = NSRange(location: 0, length: length)
      guard (try? formatter.getObjectValue(&value, for: text, range: &range)) != nil,
            range.location == 0, range.length == length,
            let number = (value as? NSNumber)?.doubleValue, number.isFinite else { return nil }
      return number
    }

    private func show(_ value: Int) {
      displayedValue = value
      let text = formatter.string(from: NSNumber(value: value)) ?? String(value)
      field?.stringValue = text
      if let editor = field?.currentEditor(), editor.string != text {
        editor.string = text
        editor.selectedRange = NSRange(location: text.utf16.count, length: 0)
      }
      stepper?.integerValue = value
    }
  }
}

private final class WidgetDimensionRow: NSStackView {
  weak var coordinator: WidgetDimensionInput.Coordinator?

  override func scrollWheel(with event: NSEvent) {
    if coordinator?.scroll(event, in: self) == true { return }
    super.scrollWheel(with: event)
  }
}
