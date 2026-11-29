import Foundation

public enum BoundaryWait {
  public static let lateTolerance = 30
  public static let watchdog = 60
  private static let daySeconds = 24 * 60 * 60

  public static func secondsUntilCheck(now: Int, next: Int?) -> Int {
    min(watchdog, daySeconds - now, next.map { $0 - now } ?? watchdog)
  }

  // The lower bound is exclusive. A normal date rollover includes 00:00.
  public static func lowerBound(previous: Int, now: Int, newDay: Bool, interrupted: Bool) -> Int {
    guard !interrupted else { return now }
    guard newDay else { return min(previous, now) }
    let window = watchdog + lateTolerance
    return previous >= daySeconds - window && now < window ? -1 : now
  }

  /// A time-zone transition can bring the next valid wall-clock minute forward.
  public static func deadline(at date: Date, wall: WallClock, next: WallClock?, in timeZone: TimeZone) -> Date {
    let wait = secondsUntilCheck(now: wall.secondsSinceMidnight, next: next?.secondsSinceMidnight)
    let deadline = Date(timeIntervalSinceReferenceDate: floor(date.timeIntervalSinceReferenceDate) + Double(wait))
    guard let transition = timeZone.nextDaylightSavingTimeTransition(after: date) else { return deadline }
    return min(deadline, transition)
  }

  /// Admit only a recently crossed minute and only the first occurrence of a repeated wall time.
  public static func dueBoundary(
    at date: Date,
    wall: WallClock,
    after previous: Date,
    in timeZone: TimeZone
  ) -> Date? {
    guard wall.second <= lateTolerance else { return nil }
    let boundary = Date(timeIntervalSinceReferenceDate: floor(date.timeIntervalSinceReferenceDate) - Double(wall.second))
    guard boundary > previous else { return nil }

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let firstOccurrence = calendar.date(
      bySettingHour: wall.hour, minute: wall.minute, second: 0, of: date,
      matchingPolicy: .strict, repeatedTimePolicy: .first
    )
    return firstOccurrence == boundary ? boundary : nil
  }
}
