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
}
