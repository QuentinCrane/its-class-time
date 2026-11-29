// 作息时间轴交互编辑器与周/日课表预览网格：
// - 时间轴支持 40–200 pt/h 缩放、1/5/15 分钟拖动步进（仅对拖动量吸附，保留原分钟精度）、
//   整体拖动/左右调整边界、实时重叠红框预警、松手冲突自动回弹、双击时段编辑与双击空白新增。
// - 课表预览支持常规模板 7 天周视图与今日单日视图，点击任意块直接打开编辑器。
import AppKit
import ClassTimeEngine
import SwiftUI

@MainActor
final class TimelineEditorViewModel: ObservableObject {
  @Published var pxPerHour: Double = 90.0
  var horizontalOffset: CGFloat?

  func rangeAfterDragging(
    _ original: TimelineRange, mode: TimelineDragMode, deltaX: CGFloat, stepMinutes: Int
  ) -> TimelineRange {
    let deltaMinutes = Int((Double(deltaX) * 60.0 / max(20.0, pxPerHour)).rounded())
    return draggedTimelineRange(
      original: original,
      mode: mode,
      deltaMinutes: deltaMinutes,
      stepMinutes: stepMinutes
    )
  }
}

private struct TimelineScrollPosition: NSViewRepresentable {
  let model: TimelineEditorViewModel
  let initialOffset: CGFloat

  func makeNSView(context: Context) -> Anchor { Anchor() }

  func updateNSView(_ anchor: Anchor, context: Context) {
    anchor.configure(model: model, initialOffset: initialOffset)
  }

  static func dismantleNSView(_ anchor: Anchor, coordinator: Void) {
    anchor.detach()
  }

  final class Anchor: NSView {
    private weak var model: TimelineEditorViewModel?
    private weak var observedClip: NSClipView?
    private var initialOffset: CGFloat = 0
    private var needsRestore = true
    private var restoreScheduled = false

    func configure(model: TimelineEditorViewModel, initialOffset: CGFloat) {
      if self.model !== model { detach() }
      self.model = model
      self.initialOffset = initialOffset
      restoreAfterLayout()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil {
        stopObserving()
      } else {
        restoreAfterLayout()
      }
    }

    override func layout() {
      super.layout()
      restoreAfterLayout()
    }

    func detach() {
      stopObserving()
      model = nil
    }

    private func restoreAfterLayout() {
      guard needsRestore, !restoreScheduled, window != nil, model != nil else { return }
      restoreScheduled = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.restoreScheduled = false
        self.restorePosition()
      }
    }

    private func restorePosition() {
      guard let model, window != nil, let scroll = enclosingScrollView, scroll.hasHorizontalScroller,
            let document = scroll.documentView else { return }
      observe(scroll.contentView)
      let visible = scroll.documentVisibleRect
      guard visible.width > 0, document.bounds.width > 0 else { return }
      let maximum = max(0, document.bounds.width - visible.width)
      // 首次进入时，如果全天已可见，等缩放或窗口变窄后再定位。
      guard maximum > 0 || model.horizontalOffset != nil else { return }
      needsRestore = false
      let offset = min(maximum, max(0, model.horizontalOffset ?? initialOffset))
      document.scroll(NSPoint(x: document.bounds.minX + offset, y: visible.minY))
      recordPosition(in: scroll, document: document)
    }

    private func observe(_ clip: NSClipView) {
      guard observedClip !== clip else { return }
      stopObserving()
      observedClip = clip
      clip.postsBoundsChangedNotifications = true
      clip.postsFrameChangedNotifications = true
      for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
        NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: name, object: clip)
      }
    }

    private func stopObserving() {
      needsRestore = true
      guard let observedClip else { return }
      NotificationCenter.default.removeObserver(self, name: nil, object: observedClip)
      self.observedClip = nil
    }

    @objc private func clipChanged(_ notification: Notification) {
      if needsRestore {
        restoreAfterLayout()
        return
      }
      guard window != nil, let scroll = enclosingScrollView, scroll.contentView === observedClip,
            let document = scroll.documentView else { return }
      recordPosition(in: scroll, document: document)
    }

    private func recordPosition(in scroll: NSScrollView, document: NSView) {
      let visible = scroll.documentVisibleRect
      guard visible.width > 0, document.bounds.width > 0 else { return }
      let maximum = max(0, document.bounds.width - visible.width)
      model?.horizontalOffset = min(maximum, max(0, visible.minX - document.bounds.minX))
    }
  }
}

private struct TimelineDragPreview {
  let planTarget: SchedulePlanTarget
  let segmentId: String
  let range: TimelineRange
}

struct InteractiveTimelineView: View {
  @ObservedObject var model: TimelineEditorViewModel
  @GestureState private var dragPreview: TimelineDragPreview? = nil
  let segments: [Segment]
  let planTarget: SchedulePlanTarget
  let viewingTodayPlan: Bool
  let snapMinutes: Int
  let onChangeSnap: (Int) -> Void
  let onCommitDrag: (String, Int, Int) -> Void
  let onEditSegment: (Segment) -> Void
  let onCreateAtMinute: (Int) -> Void
  let onNoticeError: (String) -> Void

  private let canvasHeight: CGFloat = 104
  private let headerHeight: CGFloat = 28

  private func xForMinute(_ minute: Int) -> CGFloat {
    CGFloat(Double(minute) * model.pxPerHour / 60.0)
  }

  private func minuteForX(_ x: CGFloat) -> Int {
    Int((Double(x) * 60.0 / max(20.0, model.pxPerHour)).rounded())
  }

  private func blockWidth(for range: TimelineRange, startingAt startX: CGFloat, segmentId: String) -> CGFloat {
    let durationWidth = xForMinute(range.end) - startX
    guard durationWidth < 4 else { return durationWidth }
    // 只有后方留有空隙时，才把短时段补到 4 pt。
    let followingMinute = segments.first {
      $0.id != segmentId && $0.start.totalMinutes >= range.end
    }?.start.totalMinutes ?? 24 * 60
    let availableWidth = xForMinute(followingMinute) - startX
    return min(4, availableWidth)
  }

  private func isOverlapping(dragId: String, start: Int, end: Int) -> Bool {
    segments.contains { other in
      other.id != dragId && start < other.end.totalMinutes && other.start.totalMinutes < end
    }
  }

  var body: some View {
    let pxPerHour = max(40.0, model.pxPerHour)
    let totalWidth = CGFloat(24.0 * pxPerHour)
    let labelStepHours = pxPerHour >= 55.0 ? 1 : 2
    let now = nowClock()
    let nowMinute = now.minutesSinceMidnight
    let activePreview = currentDragPreview

    VStack(alignment: .leading, spacing: 10) {
      Text("拖动时段或两端调整时间；双击时段编辑，双击空白处新增。")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)

      HStack(spacing: 16) {
        HStack(spacing: 8) {
          Text("缩放")
            .font(.system(size: 13))
          Slider(value: $model.pxPerHour, in: 40...200, step: 10)
            .frame(width: 150)
            .accessibilityLabel("时间轴缩放")
        }

        HStack(spacing: 8) {
          Text("拖动步进")
            .font(.system(size: 13))
          Picker(
            "拖动步进",
            selection: Binding(
              get: { snapMinutes },
              set: { onChangeSnap($0) }
            )
          ) {
            Text("1 分钟").tag(1)
            Text("5 分钟").tag(5)
            Text("15 分钟").tag(15)
          }
          .labelsHidden()
          .frame(width: 96)
          .accessibilityLabel("时间轴拖动步进")
        }
        Spacer()
      }

      ScrollView(.horizontal, showsIndicators: true) {
        ZStack(alignment: .topLeading) {
          // 空白背景命中区：双击空白处新增时段
          Color.clear
            .frame(width: totalWidth, height: canvasHeight)
            .contentShape(Rectangle())
            .gesture(
              SpatialTapGesture(count: 2).onEnded { value in
                guard currentDragPreview == nil else { return }
                let rawMin = minuteForX(value.location.x)
                let snapped = max(0, snapToTimelineStep(rawMin, step: snapMinutes))
                if snapped >= 1439 {
                  onNoticeError("所选时间太晚，请选择 23:58 或更早的时间新增时段。")
                  return
                }
                onCreateAtMinute(snapped)
              }
            )

          // 刻度线与整点标签
          Canvas { ctx, size in
            let stroke = Color.primary.opacity(0.14)
            for hour in 0...24 {
              let x = CGFloat(Double(hour) * pxPerHour)
              let tickHeight: CGFloat = (hour % labelStepHours == 0) ? 10 : 5
              ctx.fill(
                Path(CGRect(x: x - 0.5, y: headerHeight - tickHeight, width: 1, height: tickHeight)),
                with: .color(stroke)
              )
            }
            ctx.fill(
              Path(CGRect(x: 0, y: headerHeight, width: size.width, height: 1)),
              with: .color(stroke)
            )
            if nowMinute >= 0 && nowMinute < 24 * 60 {
              let nx = xForMinute(nowMinute)
              ctx.fill(
                Path(CGRect(x: nx - 1, y: headerHeight, width: 2, height: size.height - headerHeight)),
                with: .color(Color.accentColor.opacity(0.55))
              )
            }
          }
          .frame(width: totalWidth, height: canvasHeight)
          .allowsHitTesting(false)

          ForEach(0..<24, id: \.self) { hour in
            if hour % labelStepHours == 0 {
              Text(String(format: "%02d:00", hour))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .offset(x: CGFloat(Double(hour) * pxPerHour) + 4, y: 2)
                .allowsHitTesting(false)
            }
          }

          // 时段块
          ForEach(segments) { segment in
            let original = TimelineRange(start: segment.start.totalMinutes, end: segment.end.totalMinutes)
            let preview = activePreview?.segmentId == segment.id ? activePreview?.range : nil
            let displayed = preview ?? original
            let startX = xForMinute(displayed.start)
            let width = blockWidth(for: displayed, startingAt: startX, segmentId: segment.id)
            let overlap = preview != nil
              && isOverlapping(dragId: segment.id, start: displayed.start, end: displayed.end)

            TimelineSegmentBlockView(
              segment: segment,
              planTarget: planTarget,
              displayStart: displayed.start,
              displayEnd: displayed.end,
              width: width,
              isOverlap: overlap,
              dragPreview: $dragPreview,
              rangeAfterDrag: { mode, deltaX in
                model.rangeAfterDragging(original, mode: mode, deltaX: deltaX, stepMinutes: snapMinutes)
              },
              onDragEnd: { range in
                if range != original {
                  onCommitDrag(segment.id, range.start, range.end)
                }
              },
              onDoubleClick: {
                onEditSegment(segment)
              }
            )
            .offset(x: startX, y: headerHeight + 6)
            .zIndex(preview == nil ? 1 : 10)
          }
          .id(planTarget)
        }
        .frame(width: totalWidth, height: canvasHeight, alignment: .topLeading)
        .coordinateSpace(name: "timelineCanvas")
        .background(alignment: .topLeading) {
          TimelineScrollPosition(
            model: model,
            initialOffset: xForMinute((segments.first?.start.totalMinutes ?? 0) - 60)
          )
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
      }
      .frame(height: canvasHeight + 12)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(Color.primary.opacity(0.03))
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .stroke(Color.primary.opacity(0.10), lineWidth: 1)
          )
      )
      .accessibilityLabel("作息时间轴")

      Text(timelineStatusLine())
        .font(.system(size: 12))
        .foregroundStyle(isCurrentlyOverlapping ? Color.red : Color.secondary)
    }
  }

  private var currentDragPreview: TimelineDragPreview? {
    dragPreview?.planTarget == planTarget ? dragPreview : nil
  }

  private var isCurrentlyOverlapping: Bool {
    guard let dragPreview = currentDragPreview else { return false }
    return isOverlapping(dragId: dragPreview.segmentId, start: dragPreview.range.start, end: dragPreview.range.end)
  }

  private func timelineStatusLine() -> String {
    if let dragPreview = currentDragPreview,
       let startTod = TimeOfDay.fromTotalMinutes(dragPreview.range.start),
       let endTod = TimeOfDay.fromTotalMinutes(dragPreview.range.end) {
      let rangeText = "\(startTod.descriptionText)–\(endTod.descriptionText)"
      if isCurrentlyOverlapping {
        return "⚠ 与其他时段重叠，松手将恢复原时间。\(rangeText)"
      }
      return "正在调整（步进 \(snapMinutes) 分钟）：\(rangeText)"
    }
    if segments.isEmpty {
      return "暂无时段：双击时间轴空白处，在对应时刻新增。"
    }
    return viewingTodayPlan
      ? "显示今天的计划；拖动调整只影响今天。"
      : "显示常规模板时段；拖动调整会保存到模板。"
  }
}

private struct TimelineSegmentBlockView: View {
  let segment: Segment
  let planTarget: SchedulePlanTarget
  let displayStart: Int
  let displayEnd: Int
  let width: CGFloat
  let isOverlap: Bool
  let dragPreview: GestureState<TimelineDragPreview?>
  let rangeAfterDrag: (TimelineDragMode, CGFloat) -> TimelineRange
  let onDragEnd: (TimelineRange) -> Void
  let onDoubleClick: () -> Void

  var body: some View {
    let kindColor = WidgetPalette.kindColor(segment.kind)
    let borderColor = isOverlap ? Color.red : kindColor
    let gripWidth = min(12, width / 3)
    let rangeText: String = {
      let s = TimeOfDay.fromTotalMinutes(displayStart)?.descriptionText ?? segment.start.descriptionText
      let e = TimeOfDay.fromTotalMinutes(displayEnd)?.descriptionText ?? segment.end.descriptionText
      return "\(s)–\(e)"
    }()

    HStack(spacing: 0) {
      // 左侧调整把手
      gripBar(color: borderColor)
        .frame(width: gripWidth, height: 54)
        .contentShape(Rectangle())
        .highPriorityGesture(dragGesture(.resizeStart, minimumDistance: 2))

      // 中间内容与整体移动区
      ZStack(alignment: .leading) {
        Color.clear
        if width >= 44 {
          VStack(alignment: .leading, spacing: 2) {
            Text(segment.label)
              .font(.system(size: 11.5, weight: .semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)
            Text(rangeText)
              .font(.system(size: 10.5))
              .monospacedDigit()
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .padding(.horizontal, 2)
        }
      }
      .frame(width: width - 2 * gripWidth, height: 54)
      .contentShape(Rectangle())
      .gesture(dragGesture(.move, minimumDistance: 3))

      // 右侧调整把手
      gripBar(color: borderColor)
        .frame(width: gripWidth, height: 54)
        .contentShape(Rectangle())
        .highPriorityGesture(dragGesture(.resizeEnd, minimumDistance: 2))
    }
    .frame(width: width, height: 54)
    .background(
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .fill(kindColor.opacity(0.22))
        .overlay(
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(borderColor, lineWidth: min(width / 2, isOverlap ? 1.8 : 1.1))
        )
    )
    .contentShape(Rectangle())
    .simultaneousGesture(TapGesture(count: 2).onEnded { onDoubleClick() })
    .help("\(segment.label)  \(rangeText)")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("时间轴时段 \(segment.label) \(rangeText)")
    .accessibilityHint("拖动移动时段，双击打开编辑")
    .accessibilityAction(named: Text("编辑时段"), onDoubleClick)
  }

  @ViewBuilder
  private func gripBar(color: Color) -> some View {
    if width >= 28 {
      RoundedRectangle(cornerRadius: 2, style: .continuous)
        .fill(color.opacity(0.68))
        .frame(width: 3.5, height: 22)
    } else {
      Color.clear
    }
  }

  private func dragGesture(_ mode: TimelineDragMode, minimumDistance: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: minimumDistance, coordinateSpace: .named("timelineCanvas"))
      .updating(dragPreview) { value, preview, _ in
        let range = rangeAfterDrag(mode, value.translation.width)
        preview = TimelineDragPreview(planTarget: planTarget, segmentId: segment.id, range: range)
      }
      .onEnded { value in
        onDragEnd(rangeAfterDrag(mode, value.translation.width))
      }
  }
}

// MARK: - 周/日课表网格预览

struct WeeklyTimetableGridView: View {
  let segments: [Segment]
  let schedule: Schedule?
  let permanent: Bool
  let todayDateKey: String
  let onEditSegment: (Segment) -> Void

  private let headerHeight: CGFloat = 30
  private let hourHeight: CGFloat = 53
  private let timeColumnWidth: CGFloat = 52

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("选择课表中的时段以打开编辑器。")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
      if let first = segments.first {
        let firstHour = first.start.hour
        let endMinutes = segments.map(\.end.totalMinutes).max() ?? first.end.totalMinutes
        let hours = firstHour..<max(firstHour + 1, (endMinutes + 59) / 60)
        let bodyHeight = CGFloat(hours.count) * hourHeight
        let days = permanent ? 7 : 1
        let minimumWidth: CGFloat = permanent ? 556 : 260

        GeometryReader { viewport in
          let gridWidth = max(minimumWidth, viewport.size.width)
          let dayWidth = (gridWidth - timeColumnWidth) / CGFloat(days)
          ScrollView([.horizontal, .vertical], showsIndicators: true) {
            timetableColumns(hours: hours, bodyHeight: bodyHeight, days: days, dayWidth: dayWidth)
          }
          .accessibilityLabel("课表预览")
        }
        .frame(height: min(430, headerHeight + bodyHeight))
      } else {
        Text(permanent ? "模板还没有安排时段。" : "今天没有安排的时段。")
          .font(.system(size: 12.5))
          .foregroundStyle(.secondary)
          .padding(.vertical, 8)
      }
    }
  }

  private func timetableColumns(
    hours: Range<Int>, bodyHeight: CGFloat, days: Int, dayWidth: CGFloat
  ) -> some View {
    HStack(alignment: .top, spacing: 0) {
      ZStack(alignment: .topLeading) {
        Color.clear.frame(width: timeColumnWidth, height: headerHeight + bodyHeight)
        ForEach(hours, id: \.self) { hour in
          let y = headerHeight + CGFloat(hour - hours.lowerBound) * hourHeight
          Text(String(format: "%02d:00", hour))
            .font(.system(size: 11.5))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .offset(x: 4, y: y + 2)
        }
      }

      ForEach(0..<days, id: \.self) { dayIndex in
        let weekday = dayIndex + 1
        let active = !permanent || (schedule?.isActive(on: weekday) ?? false)
        let heading = permanent
          ? (active ? Formatters.weekdayLabel(weekday) : "\(Formatters.weekdayLabel(weekday)) · 休息")
          : "今天  \(todayDateKey)"

        VStack(spacing: 0) {
          Text(heading)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: permanent ? .center : .leading)
            .padding(.horizontal, 4)
            .frame(height: headerHeight)

          ZStack(alignment: .topLeading) {
            ForEach(hours, id: \.self) { hour in
              let y = CGFloat(hour - hours.lowerBound) * hourHeight
              Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 1)
                .offset(y: y)
            }

            if active {
              ForEach(segments) { seg in
                let startOffset = CGFloat(seg.start.totalMinutes - hours.lowerBound * 60) * hourHeight / 60.0
                let durationHeight = CGFloat(seg.durationMinutes) * hourHeight / 60.0
                // 一分钟不足 1 pt，按钮仍需留在本时段内。
                let blockHeight = min(durationHeight, max(1.0, durationHeight - 1.0))
                let kindColor = WidgetPalette.kindColor(seg.kind)
                let time = Formatters.range(seg)
                let caption = permanent ? seg.label : "\(seg.label)  ·  \(time)"

                Button {
                  onEditSegment(seg)
                } label: {
                  HStack {
                    if durationHeight >= 19 {
                      Text(caption)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                  }
                  .padding(.horizontal, 5)
                  .frame(maxWidth: .infinity, minHeight: blockHeight, maxHeight: blockHeight)
                  .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                      .fill(kindColor.opacity(0.24))
                      .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                          .strokeBorder(kindColor.opacity(0.45), lineWidth: 0.7)
                      )
                  )
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 3)
                .offset(y: startOffset)
                .help("\(seg.label)  \(time)")
                .accessibilityLabel("课表编辑 \(heading)  \(seg.label)  \(time)")
              }
            }
          }
          .frame(height: bodyHeight, alignment: .topLeading)
        }
        .frame(width: dayWidth)
        .overlay(alignment: .leading) {
          Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(width: 1)
            .padding(.top, headerHeight)
        }
      }
    }
  }
}
