/// Supplies the currently connected displays.
///
/// `NSScreen` cannot be faked and a test cannot unplug a monitor, so every
/// read of the display list goes through this protocol. The real
/// implementation lives in the app target; tests substitute a stub.
@MainActor
public protocol DisplayProviding: AnyObject {
    var connectedDisplays: [DisplayInfo] { get }

    /// Invokes `handler` whenever displays are added, removed, reconfigured,
    /// or the system Dock moves between them. Replaces any previous handler.
    func onDisplayChange(_ handler: @escaping () -> Void)
}

/// Supplies running applications and performs launch/activate.
///
/// Wraps `NSWorkspace`, which is process-global and cannot be faked, so all
/// access funnels through here.
@MainActor
public protocol ApplicationProviding: AnyObject {
    /// Apps with a visible presence — the ones a dock should show.
    var runningApplications: [ApplicationInfo] { get }

    /// Invokes `handler` when an app launches or terminates. Implementations
    /// should observe notifications rather than poll: polling on a timer is
    /// the usual way an idle menu-bar agent blows its CPU budget (NFR-1).
    func onRunningApplicationsChange(_ handler: @escaping () -> Void)

    /// Brings the app to the front, launching it first if needed. FR-3.2.
    ///
    /// `displayID` is the screen whose dock was clicked. Implementations
    /// should place the app's windows there when they are able; doing so
    /// requires Accessibility permission, so this is a best effort and must
    /// still activate the app when placement is unavailable.
    func activateOrLaunch(_ application: ApplicationInfo, on displayID: DisplayID?)

    /// Asks the app to quit. FR-3.5.
    func quit(_ application: ApplicationInfo)

    /// Hides the app's windows, as ⌘H does.
    func hide(_ application: ApplicationInfo)

    /// Selects the app's bundle in Finder.
    func revealInFinder(_ application: ApplicationInfo)

    /// Reveals the Trash in Finder.
    func openTrash()

    /// Reveals a pinned folder in Finder.
    func open(folderAtPath path: String)

    /// Every window currently minimised, across all running applications.
    ///
    /// Reading this needs Accessibility permission, so an empty array means
    /// "cannot see" as well as "none" — which is why the dock simply omits the
    /// section rather than showing an empty one.
    var minimizedWindows: [WindowTile] { get }

    /// Brings a minimised window back out of the dock.
    func restore(_ window: WindowTile)

    /// The app's titled windows, for its menu. Empty without Accessibility
    /// permission, or when the app does not answer.
    func openWindows(of application: ApplicationInfo) -> [OpenWindow]

    /// Brings one of those windows to the front.
    func raise(_ window: OpenWindow, of application: ApplicationInfo)

    /// Whether the app says it can open every one of `files`.
    func canOpen(_ files: [String], with application: ApplicationInfo) -> Bool

    /// Opens `files` in the app, launching it if needed. `displayID` is as for
    /// `activateOrLaunch`.
    func open(_ files: [String], with application: ApplicationInfo, on displayID: DisplayID?)
}

/// Reads Apple's Dock's own preferences.
///
/// Read-only, and deliberately so: `com.apple.dock` is another application's
/// defaults domain, the Dock rewrites it whenever the user rearranges a tile,
/// and nothing good comes of two processes writing the same preferences.
///
/// Values come back in their raw property-list shape rather than as
/// applications, because interpreting that shape is a decision and decisions
/// belong in the domain — `SystemDockPreferences` does the interpreting, and
/// is testable from literal fixtures precisely because this protocol does not.
@MainActor
public protocol SystemDockReading: AnyObject {
    /// Raw `persistent-apps` tiles, in the order the user arranged them.
    var persistentApplicationTiles: [Any] { get }

    /// Raw `recent-apps` tiles, most recent first.
    var recentApplicationTiles: [Any] { get }

    /// Raw `persistent-others` tiles — pinned folders, and whatever else the
    /// user dragged to the right of the separator.
    var persistentOtherTiles: [Any] { get }

    /// The user's "Show recent applications in Dock" setting, or nil when they
    /// have never changed it — a missing key is not the same as `false`.
    var showsRecentApplications: Bool? { get }

    /// `largesize` — the size a magnified tile grows to. Nil when unset.
    var largeTileSize: Double? { get }

    /// Whether hover magnification is switched on.
    var magnificationEnabled: Bool { get }

    /// Apple's Dock icon size (`tilesize`), or nil when never changed from the
    /// default. Raw and unvalidated, as with the tiles: interpreting it is the
    /// domain's job, so the clamping can be tested from literal values.
    var tileSize: Double? { get }

    /// Whether Apple's Dock hides itself.
    var autoHides: Bool { get }

    /// Raw `autohide-delay` and `autohide-time-modifier`, nil when unset.
    var autoHideDelay: Double? { get }
    var autoHideTimeModifier: Double? { get }
}

/// Supplies the applications installed on this Mac.
///
/// Wraps `FileManager` and `Bundle`, which read a filesystem a test has no
/// business depending on: the set of installed applications differs on every
/// machine, so a test written against the real one asserts nothing.
@MainActor
public protocol InstalledApplicationProviding: AnyObject {
    /// Every application bundle in the standard locations, unsorted.
    var installedApplications: [ApplicationInfo] { get }

    /// Whether an application bundle is still present at `path`.
    ///
    /// Apple's Dock keeps tiles for applications that have since been deleted,
    /// and importing one yields an icon that cannot draw and a click that
    /// cannot launch.
    func applicationExists(atPath path: String) -> Bool
}

/// Lists what is inside a folder.
///
/// Reading some folders makes macOS ask the user for access, so when this is
/// called matters as much as what it returns.
@MainActor
public protocol FolderReading: AnyObject {
    /// Unsorted and without hidden files, or nil when the folder could not be
    /// read. Must not block: macOS may be waiting on the user for an answer.
    func contents(ofFolderAtPath path: String) async -> [StackItem]?
}

/// Persists user settings.
///
/// Abstracted for the same reason as `DisplayProviding`: `UserDefaults`
/// reaches for global process state, which makes tests order-dependent.
@MainActor
public protocol ConfigurationStoring: AnyObject {
    /// Returns nil when nothing has been persisted yet, or when stored data
    /// is unreadable — callers fall back to `DockConfiguration.default`.
    func load() -> DockConfiguration?
    func save(_ configuration: DockConfiguration)
}

/// Displays dock surfaces on screens.
///
/// The coordinator decides *which* displays should have a dock and *what* goes
/// in it; this protocol is how those decisions become visible. Keeping window
/// creation behind it means the coordinator can be tested without opening a
/// single window — the gap that let a completely non-functional feature ship
/// with every test passing.
@MainActor
public protocol DockPresenting: AnyObject {
    /// Displays that currently have a dock surface.
    var presentedDisplays: Set<DisplayID> { get }

    func present(on display: DisplayInfo, configuration: DockConfiguration)
    func dismiss(_ displayID: DisplayID)
    func dismissAll()

    /// Re-places an existing surface, e.g. after a resolution change.
    func reposition(_ displayID: DisplayID)

    /// Renders `elements` on every presented surface.
    func render(_ elements: [DockElement])

    /// Whether minimised windows are drawn as pictures rather than as icons.
    func setShowsWindowPreviews(_ shows: Bool)

    /// Redraws one widget's tile. Separate from `render` because a widget
    /// changes on its own, and the dock around it must not be rebuilt for that.
    func show(_ snapshot: WidgetSnapshot, for widget: DockWidget)

    /// Hides docks until the pointer reaches their edge, or stops doing so when
    /// nil. Applies to surfaces already presented and to any presented later.
    func setAutoHide(_ timing: AutoHideTiming?)

    /// Rebuilds surface chrome after a system appearance change.
    func refreshAppearance()
}

/// What a dock surface asks of the coordinator when the user acts.
@MainActor
public protocol DockActionHandling: AnyObject {
    /// `displayID` identifies which display's dock was clicked, so the app can
    /// be brought up on that screen rather than wherever macOS would default.
    func activate(_ application: ApplicationInfo, on displayID: DisplayID?)
    func quit(_ application: ApplicationInfo)
    func hide(_ application: ApplicationInfo)
    func revealInFinder(_ application: ApplicationInfo)
    func togglePin(_ application: ApplicationInfo)
    func isPinned(_ application: ApplicationInfo) -> Bool
    func openTrash()

    /// Opens a pinned folder in Finder, which is also what a click falls back
    /// to when its contents cannot be read.
    func open(_ folder: DockFolder)

    /// Whether reading this folder has worked before, and so will not make
    /// macOS ask the user for access.
    func canReadWithoutAsking(_ folder: DockFolder) -> Bool

    /// Reports how reading a folder's contents went. A failure forgets an
    /// earlier success, since access can be withdrawn in System Settings.
    func didRead(_ folder: DockFolder, succeeded: Bool)

    /// Brings a minimised window back.
    func restore(_ window: WindowTile)

    func openWindows(of application: ApplicationInfo) -> [OpenWindow]
    func raise(_ window: OpenWindow, of application: ApplicationInfo)

    /// Opens whatever macOS has for the widget's subject.
    func open(_ widget: DockWidget, on displayID: DisplayID?)
    func remove(_ widget: DockWidget)
    func move(_ widget: DockWidget, _ direction: WidgetMove)
}
