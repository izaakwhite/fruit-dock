import AppKit
import FruitDockCore
import IOKit.ps

/// Reads the clock, battery, processor, memory and disk.
///
/// Public interfaces that need no permission, and nothing that leaves the Mac.
@MainActor
final class WidgetSystem: WidgetSystemProviding {
    private var timer: Timer?
    private var clockObservers: [(centre: NotificationCenter, token: NSObjectProtocol)] = []
    private var batteryObserver: BatteryObserver?

    /// Kept because each call to `mach_host_self` adds a reference to the port
    /// that nothing would ever release.
    private let host = mach_host_self()

    // MARK: - Clock

    var now: Date { Date() }
    var locale: Locale { .current }
    var timeZone: TimeZone { .current }

    func onClockChange(_ handler: (@MainActor () -> Void)?) {
        for observer in clockObservers { observer.centre.removeObserver(observer.token) }
        clockObservers = []
        guard let handler else { return }

        func observe(_ name: Notification.Name, in centre: NotificationCenter) {
            let token = centre.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    // The process keeps the zone it first read until told.
                    NSTimeZone.resetSystemTimeZone()
                    handler()
                }
            }
            clockObservers.append((centre, token))
        }
        observe(NSWorkspace.didWakeNotification, in: NSWorkspace.shared.notificationCenter)
        observe(.NSSystemClockDidChange, in: .default)
        observe(.NSSystemTimeZoneDidChange, in: .default)
        observe(NSLocale.currentLocaleDidChangeNotification, in: .default)
    }

    func wake(
        after delay: TimeInterval, tolerance: TimeInterval,
        _ handler: @escaping @MainActor () -> Void
    ) {
        timer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated(handler)
        }
        timer.tolerance = tolerance
        // Common modes, or the clock would stop while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancelWake() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Battery

    var battery: BatteryReading? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }

        for source in sources {
            guard let values = IOPSGetPowerSourceDescription(info, source)?
                    .takeUnretainedValue() as? [String: Any],
                  // An external backup supply is listed here too.
                  values[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  values[kIOPSIsPresentKey] as? Bool ?? true,
                  let current = values[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = values[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { continue }
            return BatteryReading(
                level: Double(current) / Double(maximum),
                isCharging: values[kIOPSIsChargingKey] as? Bool ?? false,
                isPluggedIn: values[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }

    func onBatteryChange(_ handler: (@MainActor () -> Void)?) {
        batteryObserver?.stop()
        batteryObserver = handler.map(BatteryObserver.init)
    }

    // MARK: - Processor, memory and disk

    var processor: ProcessorReading? {
        var info = host_cpu_load_info()
        let status = withStatistics(&info) {
            host_statistics(host, HOST_CPU_LOAD_INFO, $0, $1)
        }
        guard status == KERN_SUCCESS else { return nil }
        let (user, system, idle, nice) = info.cpu_ticks
        return ProcessorReading(busyTicks: user &+ system &+ nice, idleTicks: idle)
    }

    /// Used memory as Activity Monitor counts it: what applications hold, what
    /// cannot be paged out, and what has been compressed. Files cached in
    /// otherwise empty memory are left out, since they give way on demand.
    var memory: MemoryReading? {
        var info = vm_statistics64()
        let status = withStatistics(&info) {
            host_statistics64(host, HOST_VM_INFO64, $0, $1)
        }
        var pageSize: vm_size_t = 0
        guard status == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS
        else { return nil }

        let pages = Int64(info.internal_page_count) - Int64(info.purgeable_count)
            + Int64(info.wire_count) + Int64(info.compressor_page_count)
        return MemoryReading(
            usedBytes: pages * Int64(pageSize),
            totalBytes: Int64(clamping: ProcessInfo.processInfo.physicalMemory))
    }

    private func withStatistics<Info>(
        _ info: inout Info,
        _ read: (host_info_t, UnsafeMutablePointer<mach_msg_type_number_t>) -> kern_return_t
    ) -> kern_return_t {
        let words = MemoryLayout<Info>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(words)
        return withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: words) { read($0, &count) }
        }
    }

    /// The figure Finder shows, which counts space macOS would clear on demand.
    /// It takes some milliseconds to work out, hence how rarely it is asked.
    var storage: StorageReading? {
        // A new URL each time: one remembers the answers it has given.
        let values = try? URL(fileURLWithPath: "/").resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage,
              let total = values?.volumeTotalCapacity
        else { return nil }
        return StorageReading(freeBytes: free, totalBytes: Int64(total))
    }

    func openSettings(_ pane: WidgetSettingsPane) {
        switch pane {
        case .battery: SystemSettings.open(.battery)
        case .storage: SystemSettings.open(.storage)
        }
    }
}

/// One subscription to power source changes.
@MainActor
private final class BatteryObserver {
    private let handler: @MainActor () -> Void
    private var source: CFRunLoopSource?

    init(handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        // Unretained: `stop` removes the source before this can go away.
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let observer = Unmanaged<BatteryObserver>.fromOpaque(context).takeUnretainedValue()
            // The source is on the main run loop.
            MainActor.assumeIsolated { observer.handler() }
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    func stop() {
        if let source { CFRunLoopSourceInvalidate(source) }
        source = nil
    }
}
