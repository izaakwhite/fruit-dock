import Foundation

/// Decides when each widget is read again.
///
/// Widgets are why this app has a timer at all, so each is left alone for as
/// long as it can be without the tile being visibly wrong (NFR-1).
public enum WidgetSchedule {
    /// Usage only exists between two readings, so the second follows quickly
    /// rather than leaving the tile blank for a full interval.
    static let firstProcessorInterval: TimeInterval = 1

    /// How early a reading may be taken to share a wake-up with another.
    static let coalescing: TimeInterval = 1

    /// When to read `widget` next, or nil if it announces its own changes.
    public static func nextUpdate(
        for widget: DockWidget, after now: Date, isFirstReading: Bool = false
    ) -> Date? {
        switch widget {
        case .clock:
            // No time zone in use has an offset with seconds in it, so the
            // minute turns at the same moment in all of them.
            let seconds = now.timeIntervalSinceReferenceDate
            return Date(timeIntervalSinceReferenceDate: (seconds / 60).rounded(.down) * 60 + 60)
        case .battery:
            return nil
        case .processor where isFirstReading:
            return now + firstProcessorInterval
        case .processor, .memory:
            return now + 5
        case .storage:
            return now + 300
        }
    }

    /// The widgets to read on a wake-up at `now`.
    ///
    /// The clock is never early: it would redraw the minute that is ending.
    public static func due(_ schedule: [DockWidget: Date], at now: Date) -> Set<DockWidget> {
        Set(schedule.filter { widget, date in
            date <= (widget == .clock ? now : now + coalescing)
        }.keys)
    }

    /// How long to sleep, and how much longer the system may stretch it to
    /// share a wake-up with something else.
    public static func wake(
        for schedule: [DockWidget: Date], at now: Date
    ) -> (delay: TimeInterval, tolerance: TimeInterval)? {
        guard let next = schedule.min(by: { $0.value < $1.value }) else { return nil }
        // Half a second is as late as a clock can be before it visibly
        // disagrees with the one in the menu bar.
        let tolerance: TimeInterval = switch next.key {
        case .clock: 0.5
        case .storage: 30
        default: 1
        }
        return (max(next.value.timeIntervalSince(now), 0), tolerance)
    }
}
