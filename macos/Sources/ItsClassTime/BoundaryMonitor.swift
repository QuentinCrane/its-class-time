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
        || previous.timeZone.secondsFromGMT(for: previous.date) != timeZone.secondsFromGMT(for: date)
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
      let lowerBound = BoundaryWait.lowerBound(
        previous: previous.wall.secondsSinceMidnight,
        now: now.secondsSinceMidnight,
        newDay: newDay,
        interrupted: currentGeneration != previousGeneration || sample.interrupted(since: previous)
      )
      if newDay {
        services.advanceNotificationDate(now.dateKey)
        services.refresh()
      }
      previous = sample
      previousGeneration = currentGeneration

      // At most one minute boundary can fall inside the 30-second tolerance.
      var boundary = now
      boundary.second = 0
      if boundary.secondsSinceMidnight > lowerBound, now.second <= BoundaryWait.lateTolerance {
        let events = eventsAt(plan.segments, now: boundary)
        if !events.isEmpty {
          let date = Date(timeIntervalSinceReferenceDate: floor(sample.date.timeIntervalSinceReferenceDate))
            .addingTimeInterval(-Double(now.second))
          onFire(FiredBatch(events: events, revision: plan.revision, date: date,
                            generation: currentGeneration))
        }
      }

      let next = evaluate(plan.segments, now: now).nextBoundary?.secondsSinceMidnight
      let wait = BoundaryWait.secondsUntilCheck(now: now.secondsSinceMidnight, next: next)
      let deadline = Date(
        timeIntervalSinceReferenceDate: floor(sample.date.timeIntervalSinceReferenceDate) + Double(wait)
      )
      condition.lock()
      while !stopping && generation == currentGeneration {
        if !condition.wait(until: deadline) { break }
      }
      condition.unlock()
    }
  }
}
