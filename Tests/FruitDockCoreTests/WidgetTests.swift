import Foundation
import Testing
@testable import FruitDockCore

/// The rules, without a dock around them.
@Suite("Widget rules")
struct WidgetTests {
    let utc = TimeZone(identifier: "UTC")!
    let british = Locale(identifier: "en_GB")
    let american = Locale(identifier: "en_US")
    /// 2026-01-15 14:32:20 UTC.
    let afternoon = Date(timeIntervalSince1970: 1_768_487_540)

    /// Newer systems put a narrow no-break space before PM.
    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202f}", with: " ")
    }

    // MARK: - Clock

    @Test("The digital clock follows the user's 12- or 24-hour habit")
    func digitalClock() {
        let day = WidgetSnapshot.clock(
            at: afternoon, style: .digital, locale: british, timeZone: utc)
        #expect(day.face == .digitalClock(time: "14:32", period: nil))
        #expect(day.label == "Clock: 14:32")

        let us = WidgetSnapshot.clock(
            at: afternoon, style: .digital, locale: american, timeZone: utc)
        #expect(us.face == .digitalClock(time: "2:32", period: "PM"))
        #expect(plain(us.label) == "Clock: 2:32 PM")
    }

    @Test("An American who chose the 24-hour clock gets it")
    func hourCycleOverride() {
        let snapshot = WidgetSnapshot.clock(
            at: afternoon, style: .digital,
            locale: Locale(identifier: "en_US@hours=h23"), timeZone: utc)
        #expect(snapshot.face == .digitalClock(time: "14:32", period: nil))
    }

    @Test("The hour hand moves between the hours, in the user's time zone")
    func analogueClock() {
        let snapshot = WidgetSnapshot.clock(
            at: afternoon, style: .analogue, locale: british,
            timeZone: TimeZone(secondsFromGMT: 5 * 3600 + 1800)!)  // 20:02
        #expect(snapshot.face == .analogueClock(hourHand: 241, minuteHand: 12))
        #expect(snapshot.label == "Clock: 20:02")
    }

    // MARK: - Battery

    @Test("The battery says what it is doing", arguments: [
        (0.82, true, true, 82, BatterySymbol.charging, "Battery: 82%, charging"),
        (1.0, false, true, 100, .pluggedIn, "Battery: 100%, fully charged"),
        (0.8, false, true, 80, .pluggedIn, "Battery: 80%, plugged in"),
        (0.2, false, false, 20, .low, "Battery: 20%, low"),
        (0.1, true, true, 10, .charging, "Battery: 10%, charging"),
        (0.21, false, false, 21, nil, "Battery: 21%"),
    ] as [(Double, Bool, Bool, Int, BatterySymbol?, String)])
    func battery(
        level: Double, isCharging: Bool, isPluggedIn: Bool,
        percent: Int, symbol: BatterySymbol?, label: String
    ) {
        let snapshot = WidgetSnapshot.battery(
            BatteryReading(level: level, isCharging: isCharging, isPluggedIn: isPluggedIn),
            locale: british)
        #expect(snapshot.face == .battery(percent: percent, symbol: symbol))
        #expect(snapshot.label == label)
    }

    // MARK: - Processor, memory, storage

    @Test("Processor usage is the change between two readings, even as the counters wrap")
    func processorUsage() {
        let earlier = ProcessorReading(busyTicks: .max - 9, idleTicks: 100)
        let later = ProcessorReading(busyTicks: 15, idleTicks: 175)
        #expect(later.usage(since: earlier) == 0.25)
        #expect(later.usage(since: later) == nil)
    }

    @Test("Usage is high from 90%, and unknown rather than zero before it is measured")
    func processorSnapshot() {
        #expect(WidgetSnapshot.processor(usage: nil, locale: british)
            == WidgetSnapshot(
                face: .gauge(.processor, percent: nil, isHigh: false), label: "CPU: measuring"))
        #expect(WidgetSnapshot.processor(usage: 0.894, locale: british).face
            == .gauge(.processor, percent: 89, isHigh: false))
        #expect(WidgetSnapshot.processor(usage: 0.9, locale: british)
            == WidgetSnapshot(
                face: .gauge(.processor, percent: 90, isHigh: true), label: "CPU: 90% used"))
    }

    @Test("Memory gives the share and the amounts")
    func memory() {
        let snapshot = WidgetSnapshot.memory(
            MemoryReading(usedBytes: 12 << 30, totalBytes: 16 << 30), locale: british)
        #expect(snapshot.face == .gauge(.memory, percent: 75, isHigh: false))
        #expect(snapshot.label == "Memory: 75% used, 12 GB of 16 GB")
        #expect(WidgetSnapshot.memory(nil, locale: british).label == "Memory: unavailable")
    }

    @Test("Free space is short enough for the tile", arguments: [
        (212_400_000_000, "212", "GB"), (8_460_000_000, "8.5", "GB"),
        (1_840_000_000_000, "1.8", "TB"), (0, "0", "GB"),
    ] as [(Int64, String, String)])
    func storage(free: Int64, text: String, unit: String) {
        let snapshot = WidgetSnapshot.storage(
            StorageReading(freeBytes: free, totalBytes: 2_000_000_000_000), locale: british)
        guard case .storage(text, unit, let used, let isLow) = snapshot.face else {
            Issue.record("unexpected face \(snapshot.face)")
            return
        }
        #expect(isLow == (used >= 90))
    }

    @Test("A disk that cannot be read is not reported as full")
    func unreadableStorage() {
        for reading in [nil, StorageReading(freeBytes: 0, totalBytes: 0)] {
            let snapshot = WidgetSnapshot.storage(reading, locale: british)
            #expect(snapshot.label == "Storage: unavailable")
        }
    }

    // MARK: - Schedule

    @Test("The clock is next read on the minute, never the moment it is read")
    func clockSchedule() {
        let minute = Date(timeIntervalSince1970: 1_768_487_580)  // 14:33:00
        #expect(WidgetSchedule.nextUpdate(for: .clock, after: afternoon) == minute)
        #expect(WidgetSchedule.nextUpdate(for: .clock, after: minute) == minute + 60)
    }

    @Test("The battery has no schedule: it announces its own changes")
    func batterySchedule() {
        #expect(WidgetSchedule.nextUpdate(for: .battery, after: afternoon) == nil)
        #expect(WidgetSchedule.wake(for: [:], at: afternoon) == nil)
    }

    @Test("Readings share a wake-up, but the clock is never early")
    func coalescing() {
        let soon = afternoon + 0.6
        #expect(WidgetSchedule.due([.memory: soon, .processor: afternoon, .clock: soon], at: afternoon)
            == [.memory, .processor])
        #expect(WidgetSchedule.due([.clock: afternoon], at: afternoon) == [.clock])
    }

    @Test("The next wake-up is the earliest, and never in the past")
    func nextWake() throws {
        let wake = try #require(WidgetSchedule.wake(
            for: [.clock: afternoon + 40, .memory: afternoon + 5], at: afternoon))
        #expect(wake.delay == 5)
        #expect(wake.tolerance == 1)
        #expect(WidgetSchedule.wake(for: [.clock: afternoon - 9], at: afternoon)?.delay == 0)
    }

    // MARK: - Arrangement

    @Test("Without a battery its widget is hidden, and moves step over it")
    func arrangementWithoutBattery() {
        let widgets: [DockWidget] = [.clock, .battery, .memory]
        #expect(WidgetArrangement.shown(widgets, hasBattery: false) == [.clock, .memory])
        #expect(WidgetArrangement.moving(.memory, .earlier, in: widgets, hasBattery: false)
            == [.memory, .battery, .clock])
        #expect(WidgetArrangement.moving(.memory, .earlier, in: widgets, hasBattery: true)
            == [.clock, .memory, .battery])
    }

    @Test("Moving past either end, or a widget that is not shown, changes nothing")
    func arrangementEnds() {
        let widgets: [DockWidget] = [.clock, .memory]
        #expect(WidgetArrangement.moving(.clock, .earlier, in: widgets, hasBattery: true) == widgets)
        #expect(WidgetArrangement.moving(.memory, .later, in: widgets, hasBattery: true) == widgets)
        #expect(WidgetArrangement.moving(.storage, .later, in: widgets, hasBattery: true) == widgets)
    }

    @Test("Widgets sit between recents and folders, behind their own separator")
    func placement() {
        let safari = ApplicationInfo(bundleIdentifier: "s", name: "S", path: "/S.app")
        let notes = ApplicationInfo(bundleIdentifier: "n", name: "N", path: "/N.app")
        let downloads = DockFolder(name: "Downloads", path: "/Downloads/")
        func ids(_ widgets: [DockWidget], pinned: [DockItem]) -> [String] {
            DockContentBuilder.elements(
                pinned: pinned, running: [], recents: [notes], folders: [downloads],
                widgets: widgets, showsRunningApps: true, showsRecentApps: true).map(\.id)
        }
        let line = DockElement.separator.id
        #expect(ids([.memory, .clock], pinned: [DockItem(safari)]) == [
            "s", line, "n", line, "widget:memory", "widget:clock", line,
            "folder:/Downloads/", DockElement.trash.id,
        ])
        #expect(ids([], pinned: [DockItem(safari)])
            == ["s", line, "n", line, "folder:/Downloads/", DockElement.trash.id])

        #expect(DockContentBuilder.elements(
            pinned: [], running: [], widgets: [.clock], showsRunningApps: true, showsTrash: false)
            == [.widget(.clock)])
        #expect(DockElement.widget(.clock).isTile)
    }
}
