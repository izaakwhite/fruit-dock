import Foundation
@testable import FruitDockCore

/// A Mac whose clock only moves when told to.
@MainActor
final class FakeWidgetSystem: WidgetSystemProviding {
    /// 2026-01-15 14:32:20 UTC.
    var now = Date(timeIntervalSince1970: 1_768_487_540)
    var locale = Locale(identifier: "en_GB")
    var timeZone = TimeZone(identifier: "UTC")!

    var battery: BatteryReading? = BatteryReading(level: 0.82, isCharging: true, isPluggedIn: true)
    var memory: MemoryReading? = MemoryReading(usedBytes: 8 << 30, totalBytes: 16 << 30)
    var storage: StorageReading? = StorageReading(freeBytes: 212_000_000_000, totalBytes: 494_000_000_000)

    var processorReading: ProcessorReading? = ProcessorReading(busyTicks: 100, idleTicks: 900)
    private(set) var processorReadCount = 0
    var processor: ProcessorReading? {
        processorReadCount += 1
        return processorReading
    }

    private var batteryHandler: (@MainActor () -> Void)?
    private var clockHandler: (@MainActor () -> Void)?
    private(set) var pendingWake: (delay: TimeInterval, handler: @MainActor () -> Void)?
    private(set) var openedPanes: [WidgetSettingsPane] = []

    var observesBattery: Bool { batteryHandler != nil }
    var observesClock: Bool { clockHandler != nil }
    var isIdle: Bool { pendingWake == nil && !observesBattery && !observesClock }

    func onBatteryChange(_ handler: (@MainActor () -> Void)?) { batteryHandler = handler }
    func onClockChange(_ handler: (@MainActor () -> Void)?) { clockHandler = handler }
    func wake(
        after delay: TimeInterval, tolerance: TimeInterval,
        _ handler: @escaping @MainActor () -> Void
    ) { pendingWake = (delay, handler) }
    func cancelWake() { pendingWake = nil }
    func openSettings(_ pane: WidgetSettingsPane) { openedPanes.append(pane) }

    /// Lets the pending wake-up arrive, on time.
    func elapse() {
        guard let wake = pendingWake else { return }
        pendingWake = nil
        now += wake.delay
        wake.handler()
    }

    func simulateBatteryChange(to reading: BatteryReading?) {
        battery = reading
        batteryHandler?()
    }

    func simulateClockChange(to date: Date) {
        now = date
        clockHandler?()
    }
}
