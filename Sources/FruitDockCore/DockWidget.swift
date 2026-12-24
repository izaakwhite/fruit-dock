/// A non-application tile that displays live information.
///
/// Only widgets that cost the user nothing to show are here. The app requests
/// permission only for window placement and previews, and that is worth keeping:
/// a calendar or reminders widget needs EventKit consent, weather needs the
/// network and location, and Now Playing is only reachable through private
/// framework SPI that Apple may change without notice (backlog B8). Each of
/// those is a deliberate later decision rather than an oversight.
public enum DockWidget: String, Codable, CaseIterable, Sendable {
    case clock
    case battery
    case processor
    case memory
    case storage

    public var title: String {
        switch self {
        case .clock: "Clock"
        case .battery: "Battery"
        case .processor: "CPU"
        case .memory: "Memory"
        case .storage: "Storage"
        }
    }

    /// Where a click leads: whatever macOS already has for the subject.
    public var destination: WidgetDestination {
        switch self {
        case .clock:
            .application(ApplicationInfo(
                bundleIdentifier: "com.apple.clock", name: "Clock",
                path: "/System/Applications/Clock.app"))
        case .battery: .settings(.battery)
        case .processor, .memory:
            .application(ApplicationInfo(
                bundleIdentifier: "com.apple.ActivityMonitor", name: "Activity Monitor",
                path: "/System/Applications/Utilities/Activity Monitor.app"))
        case .storage: .settings(.storage)
        }
    }
}

public enum WidgetDestination: Equatable, Sendable {
    case application(ApplicationInfo)
    case settings(WidgetSettingsPane)
}

/// The System Settings panes a widget can lead to.
public enum WidgetSettingsPane: Equatable, Sendable {
    case battery, storage
}

public enum ClockStyle: String, Codable, Sendable {
    case analogue, digital
}

/// Which widgets are shown, and in what order.
public enum WidgetArrangement {
    /// A repeated widget would be two tiles with one identity, which a
    /// hand-edited or badly merged settings file can ask for.
    public static func unique(_ widgets: [DockWidget]) -> [DockWidget] {
        var seen = Set<DockWidget>()
        return widgets.filter { seen.insert($0).inserted }
    }

    /// The widgets this Mac can show. Battery is dropped rather than drawn
    /// empty on a Mac without one, but stays in the settings.
    public static func shown(_ widgets: [DockWidget], hasBattery: Bool) -> [DockWidget] {
        unique(widgets).filter { $0 != .battery || hasBattery }
    }

    /// Swaps `widget` with the nearest *shown* neighbour in that direction, so
    /// a widget this Mac cannot show never makes a move appear to do nothing.
    public static func moving(
        _ widget: DockWidget, _ direction: WidgetMove,
        in widgets: [DockWidget], hasBattery: Bool
    ) -> [DockWidget] {
        let shown = shown(widgets, hasBattery: hasBattery)
        guard let place = shown.firstIndex(of: widget) else { return widgets }
        let target = direction == .earlier ? place - 1 : place + 1
        guard shown.indices.contains(target),
              let from = widgets.firstIndex(of: widget),
              let to = widgets.firstIndex(of: shown[target])
        else { return widgets }

        var moved = widgets
        moved.swapAt(from, to)
        return moved
    }
}

public enum WidgetMove: Sendable {
    /// Towards the start of the dock: left, or up when it is vertical.
    case earlier, later
}
