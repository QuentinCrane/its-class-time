import ClassTimeEngine
import Foundation

struct FiredBatch: Sendable {
  let events: [BoundaryEvent]
  let revision: Int
  let date: Date
  let generation: UInt64
}

final class BoundaryMonitor: @unchecked Sendable {
  private let condition = NSCondition()
  private var thread: Thread?
  private var stopping = false
  private var sleeping = false
  private var generation: UInt64 = 0

  func start(_ onFire: @escaping @Sendable (FiredBatch) -> Void) {
    condition.lock()
    defer { condition.unlock() }
    guard thread == nil, !stopping else { return }
    let worker = Thread { [weak self] in self?.runLoop(onFire) }
    worker.name = "ClassTime.BoundaryMonitor"
    worker.qualityOfService = .utility
    thread = worker
    worker.start()
  }

  func stop() {
    condition.lock()
    stopping = true
    condition.broadcast()
    condition.unlock()
  }

  func requestRefresh() {
    condition.lock()
    generation &+= 1
    condition.broadcast()
    condition.unlock()
  }

  func setSleeping(_ sleeping: Bool) {
    condition.lock()
    self.sleeping = sleeping
    generation &+= 1
    condition.broadcast()
    condition.unlock()
  }

  func isCurrent(_ batch: FiredBatch) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return !stopping && !sleeping && generation == batch.generation
  }

  private struct Sample {
    let instant = ContinuousClock.now
    let date = Date()
    let wall: WallClock
    let timeZone: TimeZone

    init() {
      timeZone = .current
      wall = nowClock(at: date, in: timeZone)
    }

    func interrupted(since previous: Sample) -> Bool {
      let elapsed = previous.instant.duration(to: instant)
      let wallElapsed = date.timeIntervalSince(previous.date)
      let components = elapsed.components
      let realElapsed = Double(components.seconds) + Double(components.attoseconds) / 1e18
      return elapsed > .seconds(BoundaryWait.watchdog + BoundaryWait.lateTolerance)
        || abs(realElapsed - wallElapsed) > 2
        || previous.timeZone.identifier != timeZone.identifier
    }
  }

  private func runLoop(_ onFire: @escaping @Sendable (FiredBatch) -> Void) {
    var previous = Sample()
    var previousGeneration: UInt64 = 0
    let services = Services.shared
    services.advanceNotificationDate(previous.wall.dateKey)

    while true {
      condition.lock()
      while sleeping && !stopping { condition.wait() }
      let currentGeneration = generation
      let shouldStop = stopping
      condition.unlock()
      if shouldStop { return }

      let sample = Sample()
      let now = sample.wall
      let plan = services.plan(for: now)
      let newDay = now.dateKey != previous.wall.dateKey
      let interrupted = currentGeneration != previousGeneration || sample.interrupted(since: previous)
      let dueDate = interrupted ? nil : BoundaryWait.dueBoundary(
        at: sample.date, wall: now, after: previous.date, in: sample.timeZone
      )
      let changedOffset = sample.timeZone.secondsFromGMT(for: sample.date)
        != previous.timeZone.secondsFromGMT(for: previous.date)
      if newDay {
        services.advanceNotificationDate(now.dateKey)
      }
      if newDay || changedOffset {
        services.refresh()
      }
      previous = sample
      previousGeneration = currentGeneration

      // At most one minute boundary can fall inside the 30-second tolerance.
      if let dueDate {
        var boundary = now
        boundary.second = 0
        let events = eventsAt(plan.segments, now: boundary)
        if !events.isEmpty {
          onFire(FiredBatch(events: events, revision: plan.revision, date: dueDate,
                            generation: currentGeneration))
        }
      }

      let deadline = BoundaryWait.deadline(
        at: sample.date, wall: now, next: evaluate(plan.segments, now: now).nextBoundary, in: sample.timeZone
      )
      condition.lock()
      while !stopping && generation == currentGeneration {
        if !condition.wait(until: deadline) { break }
      }
      condition.unlock()
    }
  }
}
