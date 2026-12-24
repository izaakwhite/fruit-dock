import Foundation

/// What a widget tile should draw right now.
///
/// A finished description rather than live values, so the decision about what
/// to show is testable and the view only draws. Rounded to what is visible, so
/// comparing two of them answers whether the tile needs redrawing at all.
public struct WidgetSnapshot: Equatable, Sendable {
    public var face: WidgetFace

    /// The exact value in words, for the hover label and VoiceOver.
    public var label: String

    public init(face: WidgetFace, label: String) {
        self.face = face
        self.label = label
    }
}

public enum WidgetFace: Equatable, Sendable {
    /// Degrees clockwise from twelve.
    case analogueClock(hourHand: Double, minuteHand: Double)
    /// `period` is AM or PM, nil on a 24-hour clock.
    case digitalClock(time: String, period: String?)
    case battery(percent: Int, symbol: BatterySymbol?)
    /// `percent` is nil until there is something to report.
    case gauge(GaugeKind, percent: Int?, isHigh: Bool)
    case storage(free: String, unit: String, usedPercent: Int, isLow: Bool)
}

public enum GaugeKind: Equatable, Sendable {
    case processor, memory
}

/// Drawn inside the battery. Low has one of its own so that it does not rest on
/// colour alone, which Differentiate Without Color asks for.
public enum BatterySymbol: Equatable, Sendable {
    case charging, pluggedIn, low
}

// MARK: - Readings

public struct BatteryReading: Equatable, Sendable {
    /// 0 to 1.
    public var level: Double
    public var isCharging: Bool
    public var isPluggedIn: Bool

    public init(level: Double, isCharging: Bool, isPluggedIn: Bool) {
        self.level = level
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
    }
}

public struct MemoryReading: Equatable, Sendable {
    public var usedBytes: Int64
    public var totalBytes: Int64

    public init(usedBytes: Int64, totalBytes: Int64) {
        self.usedBytes = usedBytes
        self.totalBytes = totalBytes
    }
}

public struct StorageReading: Equatable, Sendable {
    public var freeBytes: Int64
    public var totalBytes: Int64

    public init(freeBytes: Int64, totalBytes: Int64) {
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
    }
}

/// Processor time since startup, summed over every core.
///
/// The kernel only publishes running totals, so usage exists only between two
/// readings.
public struct ProcessorReading: Equatable, Sendable {
    /// 32-bit because the kernel's counters are, and they do wrap: at 100 ticks
    /// a second for each core, within weeks on a machine with many.
    public var busyTicks: UInt32
    public var idleTicks: UInt32

    public init(busyTicks: UInt32, idleTicks: UInt32) {
        self.busyTicks = busyTicks
        self.idleTicks = idleTicks
    }

    /// The share of time spent busy since `earlier`, or nil if none has passed.
    public func usage(since earlier: ProcessorReading) -> Double? {
        let busy = Double(busyTicks &- earlier.busyTicks)
        let idle = Double(idleTicks &- earlier.idleTicks)
        guard busy + idle > 0 else { return nil }
        return busy / (busy + idle)
    }
}

// MARK: - Describing them

extension WidgetSnapshot {
    /// Where macOS itself warns that the battery is low.
    static let lowBatteryPercent = 20
    static let highUsagePercent = 90
    static let fullStoragePercent = 90

    public static func clock(
        at date: Date, style: ClockStyle, locale: Locale, timeZone: TimeZone
    ) -> WidgetSnapshot {
        func text(_ format: String) -> String {
            ClockFormat.text(date, format: format, locale: locale, timeZone: timeZone)
        }
        let format = ClockFormat.hoursAndMinutes(locale)
        // The period gets a line of its own: at dock size "10:09 AM" on one
        // line is too small to read.
        let time = ClockFormat.withoutPeriod(format)
        let label = "Clock: \(text(format))"

        switch style {
        case .digital:
            return WidgetSnapshot(
                face: .digitalClock(
                    time: text(time), period: time == format ? nil : text("a")),
                label: label)
        case .analogue:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            let minute = Double(parts.minute ?? 0)
            let hour = Double((parts.hour ?? 0) % 12)
            return WidgetSnapshot(
                face: .analogueClock(
                    hourHand: hour * 30 + minute / 2, minuteHand: minute * 6),
                label: label)
        }
    }

    public static func battery(_ reading: BatteryReading, locale: Locale) -> WidgetSnapshot {
        let percent = percent(reading.level)

        let state: String
        let symbol: BatterySymbol?
        if reading.isCharging {
            (state, symbol) = (", charging", .charging)
        } else if reading.isPluggedIn {
            // macOS holds a full battery, and an optimised one at 80%, without
            // charging it. Calling either "charging" would be wrong.
            (state, symbol) = (percent == 100 ? ", fully charged" : ", plugged in", .pluggedIn)
        } else if percent <= lowBatteryPercent {
            (state, symbol) = (", low", .low)
        } else {
            (state, symbol) = ("", nil)
        }
        return WidgetSnapshot(
            face: .battery(percent: percent, symbol: symbol),
            label: "Battery: \(text(percent, locale))\(state)")
    }

    /// - Parameter usage: nil when only one reading has been taken so far.
    public static func processor(usage: Double?, locale: Locale) -> WidgetSnapshot {
        let percent = usage.map(percent)
        return WidgetSnapshot(
            face: .gauge(
                .processor, percent: percent, isHigh: (percent ?? 0) >= highUsagePercent),
            label: "CPU: \(percent.map { "\(text($0, locale)) used" } ?? "measuring")")
    }

    public static func memory(_ reading: MemoryReading?, locale: Locale) -> WidgetSnapshot {
        guard let reading, reading.totalBytes > 0 else {
            return WidgetSnapshot(
                face: .gauge(.memory, percent: nil, isHigh: false),
                label: "Memory: unavailable")
        }
        let percent = percent(Double(reading.usedBytes) / Double(reading.totalBytes))
        let style = ByteCountFormatStyle(style: .memory, allowedUnits: .gb, locale: locale)
        return WidgetSnapshot(
            face: .gauge(.memory, percent: percent, isHigh: percent >= highUsagePercent),
            label: "Memory: \(text(percent, locale)) used, \(style.format(reading.usedBytes))"
                + " of \(style.format(reading.totalBytes))")
    }

    public static func storage(_ reading: StorageReading?, locale: Locale) -> WidgetSnapshot {
        guard let reading, reading.totalBytes > 0 else {
            return WidgetSnapshot(
                face: .storage(free: "–", unit: "", usedPercent: 0, isLow: false),
                label: "Storage: unavailable")
        }
        let used = percent(1 - Double(reading.freeBytes) / Double(reading.totalBytes))
        let style = ByteCountFormatStyle(style: .file, locale: locale)

        // Three significant figures are all that fits, and all that matters.
        let isTerabytes = reading.freeBytes >= 1_000_000_000_000
        let amount = Double(reading.freeBytes) / (isTerabytes ? 1e12 : 1e9)
        let free = amount.formatted(
            .number.precision(.fractionLength(isTerabytes || amount < 10 ? 0...1 : 0...0))
                .locale(locale))
        return WidgetSnapshot(
            face: .storage(
                free: free, unit: isTerabytes ? "TB" : "GB", usedPercent: used,
                isLow: used >= fullStoragePercent),
            label: "Storage: \(style.format(reading.freeBytes)) free"
                + " of \(style.format(reading.totalBytes))")
    }

    private static func percent(_ share: Double) -> Int {
        Int((share.clamped(to: 0...1) * 100).rounded())
    }

    private static func text(_ percent: Int, _ locale: Locale) -> String {
        percent.formatted(.percent.locale(locale))
    }
}

enum ClockFormat {
    /// From the "j" template, which asks for whichever clock the user reads: the
    /// region's own, or the one chosen over it in System Settings.
    static func hoursAndMinutes(_ locale: Locale) -> String {
        DateFormatter.dateFormat(fromTemplate: "jmm", options: 0, locale: locale) ?? "HH:mm"
    }

    /// Taken out of the format, since `Date.FormatStyle` told to omit the period
    /// also pads the hour, giving an American 02:32.
    static func withoutPeriod(_ format: String) -> String {
        format.filter { !"abB".contains($0) }.trimmingCharacters(in: .whitespaces)
    }

    static func text(
        _ date: Date, format: String, locale: Locale, timeZone: TimeZone
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
