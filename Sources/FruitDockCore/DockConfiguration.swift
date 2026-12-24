/// Which edge of a display the dock is pinned to.
public enum DockEdge: String, Codable, Sendable, CaseIterable {
    case bottom, left, right, top

    /// Left and right edges stack icons vertically.
    public var isVertical: Bool { self == .left || self == .right }
}

/// User-facing settings, persisted across launches.
public struct DockConfiguration: Codable, Equatable, Sendable {
    /// Bumped whenever the persisted shape changes incompatibly.
    ///
    /// Present from the very first write. Adding a version field costs one
    /// line now and is impossible to add retroactively — released builds will
    /// already have written unversioned data.
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int

    /// Displays the user has explicitly switched *off*.
    ///
    /// Storing the disabled set rather than the enabled set means a newly
    /// connected display shows a dock by default, with no special-casing:
    /// absence from this set is the desired default.
    public var disabledDisplays: Set<DisplayID>

    public var edge: DockEdge

    /// Icon edge length in points, before any hover magnification.
    public var iconSize: Double

    /// Whether tiles grow under the cursor. Off by default, matching macOS.
    public var magnifies: Bool

    /// The size a magnified tile grows to, in points — Apple's `largesize`.
    ///
    /// Meaningless on its own: what matters is its ratio to `iconSize`, and a
    /// value at or below it means no magnification rather than shrinking. See
    /// `DockMagnification.maximumScale`.
    public var largeIconSize: Double

    /// Apps the user pinned, in the order they arranged them. FR-3.1.
    public var pinnedItems: [DockItem]

    /// Whether running-but-unpinned apps appear after the pinned ones. FR-3.4.
    public var showsRunningApps: Bool

    /// Whether the recently-used apps section appears after the running ones.
    ///
    /// Off in the struct's own defaults, and seeded on first launch from the
    /// system Dock's `show-recents` — a user who turned recents off there has
    /// already said what they want, and a section nobody asked for appearing
    /// after an upgrade is worse than one they have to switch on.
    public var showsRecentApps: Bool

    /// Whether to leave the display that currently hosts Apple's Dock alone.
    ///
    /// On by default. Two docks on one screen is redundant and confusing, and
    /// the system Dock cannot be removed — `Dock.app` also owns Mission
    /// Control, Spaces, and Launchpad, so it is not ours to replace. Filling
    /// in the displays it is absent from gives every screen exactly one dock.
    public var avoidsSystemDockDisplay: Bool

    /// Whether minimised windows are drawn as pictures of themselves.
    ///
    /// Off until asked for: it needs Screen Recording, which lets an app see
    /// everything on screen, and nobody should be asked for that by surprise.
    public var showsWindowPreviews: Bool

    /// Widgets the user switched on, in their order. None by default, so a dock
    /// nobody has customised is still a copy of Apple's.
    public var widgets: [DockWidget]

    public var clockStyle: ClockStyle

    /// Whether the dock leaves the screen until the pointer reaches its edge.
    ///
    /// Off by default as on macOS, and seeded from Apple's `autohide` on first
    /// launch only: a dock that vanishes after an upgrade looks like a crash.
    public var autoHides: Bool

    /// Pinned folders macOS has already let us read, by path.
    ///
    /// Reading Downloads, Desktop or Documents makes macOS ask the user, so a
    /// folder is only read once they click it. Remembering that it worked is
    /// what lets a later launch draw the item on top of the pile.
    public var readableFolders: Set<String>

    public init(
        schemaVersion: Int = DockConfiguration.currentSchemaVersion,
        disabledDisplays: Set<DisplayID> = [],
        edge: DockEdge = .bottom,
        iconSize: Double = 48,
        magnifies: Bool = false,
        largeIconSize: Double = 64,
        pinnedItems: [DockItem] = [],
        showsRunningApps: Bool = true,
        showsRecentApps: Bool = false,
        avoidsSystemDockDisplay: Bool = true,
        showsWindowPreviews: Bool = false,
        widgets: [DockWidget] = [],
        clockStyle: ClockStyle = .analogue,
        autoHides: Bool = false,
        readableFolders: Set<String> = []
    ) {
        self.schemaVersion = schemaVersion
        self.disabledDisplays = disabledDisplays
        self.edge = edge
        self.iconSize = iconSize
        self.magnifies = magnifies
        self.largeIconSize = largeIconSize
        self.pinnedItems = pinnedItems
        self.showsRunningApps = showsRunningApps
        self.showsRecentApps = showsRecentApps
        self.avoidsSystemDockDisplay = avoidsSystemDockDisplay
        self.showsWindowPreviews = showsWindowPreviews
        self.widgets = widgets
        self.clockStyle = clockStyle
        self.autoHides = autoHides
        self.readableFolders = readableFolders
    }

    /// Sane fallback when nothing has been persisted, or when persisted data
    /// cannot be read.
    public static let `default` = DockConfiguration()

    // MARK: - Display enablement

    public func isEnabled(_ display: DisplayID) -> Bool {
        !disabledDisplays.contains(display)
    }

    public mutating func setEnabled(_ enabled: Bool, for display: DisplayID) {
        if enabled {
            disabledDisplays.remove(display)
        } else {
            disabledDisplays.insert(display)
        }
    }

    // MARK: - Pinning

    public func isPinned(_ bundleIdentifier: String) -> Bool {
        pinnedItems.contains { $0.bundleIdentifier == bundleIdentifier }
    }

    public mutating func pin(_ application: ApplicationInfo) {
        guard !isPinned(application.bundleIdentifier) else { return }
        pinnedItems.append(DockItem(application))
    }

    public mutating func unpin(_ bundleIdentifier: String) {
        pinnedItems.removeAll { $0.bundleIdentifier == bundleIdentifier }
    }

    // MARK: - Widgets

    public mutating func setWidget(_ widget: DockWidget, isShown: Bool) {
        if !isShown {
            widgets.removeAll { $0 == widget }
        } else if !widgets.contains(widget) {
            widgets.append(widget)
        }
    }

    // MARK: - Decoding

    /// Decoded field by field with defaults rather than relying on the
    /// synthesized initialiser.
    ///
    /// Settings written by an older build are missing any key added since, and
    /// settings written by a newer one may hold values this build does not
    /// know. Synthesized `Codable` treats both as errors, which would throw
    /// away every setting the user had — so each field falls back to its own
    /// default instead, and one bad value costs only itself.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = DockConfiguration()

        func value<T: Decodable>(_ key: CodingKeys, or fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }

        schemaVersion = value(.schemaVersion, or: fallback.schemaVersion)
        disabledDisplays = value(.disabledDisplays, or: fallback.disabledDisplays)
        edge = value(.edge, or: fallback.edge)
        iconSize = value(.iconSize, or: fallback.iconSize)
        magnifies = value(.magnifies, or: fallback.magnifies)
        largeIconSize = value(.largeIconSize, or: fallback.largeIconSize)
        // Per item as well: one unreadable pin must not unpin everything else.
        pinnedItems = value(.pinnedItems, or: [Lenient<DockItem>]()).compactMap(\.value)
        showsRunningApps = value(.showsRunningApps, or: fallback.showsRunningApps)
        showsRecentApps = value(.showsRecentApps, or: fallback.showsRecentApps)
        avoidsSystemDockDisplay = value(
            .avoidsSystemDockDisplay, or: fallback.avoidsSystemDockDisplay)
        showsWindowPreviews = value(.showsWindowPreviews, or: fallback.showsWindowPreviews)
        // Per widget too, so one a newer build added does not cost the rest.
        widgets = WidgetArrangement.unique(
            value(.widgets, or: [Lenient<DockWidget>]()).compactMap(\.value))
        clockStyle = value(.clockStyle, or: fallback.clockStyle)
        autoHides = value(.autoHides, or: fallback.autoHides)
        readableFolders = value(.readableFolders, or: fallback.readableFolders)
    }
}

/// Decodes to nil instead of throwing, so an array can skip a bad element.
private struct Lenient<Wrapped: Decodable>: Decodable {
    let value: Wrapped?

    init(from decoder: any Decoder) throws {
        value = try? Wrapped(from: decoder)
    }
}
