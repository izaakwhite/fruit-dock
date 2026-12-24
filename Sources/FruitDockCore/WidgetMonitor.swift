import Foundation

/// What widgets need from the system.
///
/// Raw readings, for the same reason as `SystemDockReading`: what they mean and
/// when they are taken are decisions, and those are tested without a battery.
@MainActor
public protocol WidgetSystemProviding: AnyObject {
    var now: Date { get }
    var locale: Locale { get }
    var timeZone: TimeZone { get }

    /// Nil on a Mac without one.
    var battery: BatteryReading? { get }
    var memory: MemoryReading? { get }
    var processor: ProcessorReading? { get }
    var storage: StorageReading? { get }

    /// Invokes `handler` as the battery's level or charging changes. Replaces
    /// any previous handler, and nil stops observing.
    func onBatteryChange(_ handler: (@MainActor () -> Void)?)

    /// Invokes `handler` when the time shown may be wrong other than by a
    /// minute passing: waking from sleep, or a new clock, time zone, or region.
    /// Replaces any previous handler, and nil stops observing.
    func onClockChange(_ handler: (@MainActor () -> Void)?)

    /// Invokes `handler` once, replacing any wake-up already pending.
    func wake(
        after delay: TimeInterval, tolerance: TimeInterval,
        _ handler: @escaping @MainActor () -> Void)
    func cancelWake()

    func openSettings(_ pane: WidgetSettingsPane)
}

/// Keeps the shown widgets up to date, and does nothing while there are none.
@MainActor
final class WidgetMonitor {
    private let system: any WidgetSystemProviding

    /// Called only when what a widget shows has actually changed.
    var onChange: (DockWidget, WidgetSnapshot) -> Void = { _, _ in }

    private var widgets: Set<DockWidget> = []
    private var clockStyle: ClockStyle = .analogue
    private var snapshots: [DockWidget: WidgetSnapshot] = [:]
    private var schedule: [DockWidget: Date] = [:]
    private var lastProcessorReading: ProcessorReading?

    init(system: any WidgetSystemProviding) {
        self.system = system
    }

    /// Runs exactly these widgets. Those already running are left to their own
    /// schedule, since this is called every time the dock's contents change.
    func run(_ shown: [DockWidget], clockStyle: ClockStyle) {
        let shown = Set(shown)
        var toRead = shown.subtracting(widgets)
        if clockStyle != self.clockStyle, shown.contains(.clock) { toRead.insert(.clock) }
        guard shown != widgets || !toRead.isEmpty else { return }

        observe(shown)
        for widget in widgets.subtracting(shown) {
            snapshots[widget] = nil
            schedule[widget] = nil
        }
        // Usage since the widget was last on screen would be an average over
        // however long that was, not the present.
        if toRead.contains(.processor) { lastProcessorReading = nil }

        widgets = shown
        self.clockStyle = clockStyle
        read(toRead)
        scheduleWake()
    }

    private func observe(_ shown: Set<DockWidget>) {
        if shown.contains(.battery) != widgets.contains(.battery) {
            if shown.contains(.battery) {
                system.onBatteryChange { [weak self] in self?.read([.battery]) }
            } else {
                system.onBatteryChange(nil)
            }
        }
        // Every reading, not only the clock's: timers stand still while the
        // Mac sleeps, so all of them are out of date on waking.
        if shown.isEmpty != widgets.isEmpty {
            if shown.isEmpty {
                system.onClockChange(nil)
            } else {
                system.onClockChange { [weak self] in self?.readAll() }
            }
        }
    }

    private func readAll() {
        read(widgets)
        scheduleWake()
    }

    private func wakeUp() {
        read(WidgetSchedule.due(schedule, at: system.now))
        scheduleWake()
    }

    private func scheduleWake() {
        guard let (delay, tolerance) = WidgetSchedule.wake(for: schedule, at: system.now) else {
            system.cancelWake()
            return
        }
        system.wake(after: delay, tolerance: tolerance) { [weak self] in self?.wakeUp() }
    }

    private func read(_ widgets: Set<DockWidget>) {
        for widget in widgets {
            let isFirstReading = widget == .processor && lastProcessorReading == nil
            let snapshot = snapshot(of: widget)
            schedule[widget] = WidgetSchedule.nextUpdate(
                for: widget, after: system.now, isFirstReading: isFirstReading)

            guard let snapshot, snapshot != snapshots[widget] else { continue }
            snapshots[widget] = snapshot
            onChange(widget, snapshot)
        }
    }

    private func snapshot(of widget: DockWidget) -> WidgetSnapshot? {
        let locale = system.locale
        switch widget {
        case .clock:
            return .clock(
                at: system.now, style: clockStyle, locale: locale, timeZone: system.timeZone)
        case .battery:
            // Gone for a moment, as while the power source is being replaced.
            // The last level is a better answer than none.
            return system.battery.map { .battery($0, locale: locale) }
        case .processor:
            let reading = system.processor
            let previous = lastProcessorReading
            lastProcessorReading = reading
            let usage = previous.flatMap { reading?.usage(since: $0) }
            return .processor(usage: usage, locale: locale)
        case .memory:
            return .memory(system.memory, locale: locale)
        case .storage:
            return .storage(system.storage, locale: locale)
        }
    }
}
