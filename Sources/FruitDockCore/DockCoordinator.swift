/// Keeps dock surfaces in step with the hardware, the running applications,
/// and the user's settings.
///
/// Deliberately thin. It decides nothing itself: `DisplayReconciler` decides
/// which surfaces should exist and `DockContentBuilder` decides what goes in
/// them. This type wires those decisions to the outside world.
///
/// Lives in the domain layer and imports no UI framework, so its wiring —
/// which callback triggers which refresh — is testable with fakes. That
/// wiring is where the display-follows-Dock bug lived while every pure-function
/// test passed.
@MainActor
public final class DockCoordinator {
    private let displayProvider: any DisplayProviding
    let applicationProvider: any ApplicationProviding
    let fileOperations: any FileOperating
    private let systemDock: any SystemDockReading
    private let applicationCatalog: any InstalledApplicationProviding
    private let store: any ConfigurationStoring
    private let presenter: any DockPresenting
    private let widgetSystem: any WidgetSystemProviding
    private let widgetMonitor: WidgetMonitor

    public private(set) var configuration: DockConfiguration

    public init(
        displayProvider: any DisplayProviding,
        applicationProvider: any ApplicationProviding,
        systemDock: any SystemDockReading,
        applicationCatalog: any InstalledApplicationProviding,
        fileOperations: any FileOperating,
        store: any ConfigurationStoring,
        presenter: any DockPresenting,
        widgetSystem: any WidgetSystemProviding
    ) {
        self.displayProvider = displayProvider
        self.applicationProvider = applicationProvider
        self.systemDock = systemDock
        self.applicationCatalog = applicationCatalog
        self.fileOperations = fileOperations
        self.store = store
        self.presenter = presenter
        self.widgetSystem = widgetSystem
        self.widgetMonitor = WidgetMonitor(system: widgetSystem)

        // FR-4.2: unreadable or absent settings must still yield a usable app.
        if let stored = store.load() {
            self.configuration = stored
        } else {
            // Nothing stored means a first launch, so the settings the user
            // already made on the system Dock are the best guess available —
            // better than an arbitrary default. Seed-then-diverge: from the
            // first save onwards, ours wins. (T8 Tier 2.)
            var seeded = DockConfiguration.default
            seeded.showsRecentApps = SystemDockPreferences.showsRecentApplications(
                systemDock.showsRecentApplications)

            // Someone who enlarged their Dock wanted larger icons, and that
            // intent should carry across rather than being overridden by a
            // constant that happens to differ. Each display shrinks it only
            // when the dock would not fit — see `DockSizing`.
            seeded.iconSize = SystemDockPreferences.tileSize(systemDock.tileSize)

            // Magnification comes over too, so the second dock behaves like the
            // first rather than merely resembling it.
            seeded.magnifies = systemDock.magnificationEnabled
            // Only when the system actually has a value. Running it through the
            // same fallback as `tilesize` would resolve an unset `largesize` to
            // the *tile* default and make the magnified size smaller than the
            // resting one — magnification that shrinks, from a key nobody set.
            if let largeSize = systemDock.largeTileSize {
                seeded.largeIconSize = SystemDockPreferences.tileSize(largeSize)
            }

            seeded.autoHides = systemDock.autoHides

            // Pinned apps are seeded too, not just the preferences. An empty
            // dock on first launch shows nothing but whatever happens to be
            // running, so every icon is an app the user could already reach and
            // clicking one can only ever switch to it — the dock looks broken
            // precisely because it cannot launch anything. Importing here is
            // also what the dock was asked to be: a second copy of the one they
            // already have. Still a seed rather than a mirror, so anything they
            // pin or remove afterwards is theirs and survives.
            seeded.pinnedItems = SystemDockPreferences.applications(
                fromTiles: systemDock.persistentApplicationTiles,
                isInstalled: applicationCatalog.applicationExists(atPath:)
            ).map(DockItem.init)

            self.configuration = seeded
        }
    }

    public func start() {
        widgetMonitor.onChange = { [weak presenter] in presenter?.show($1, for: $0) }
        presenter.setShowsWindowPreviews(configuration.showsWindowPreviews)
        applyAutoHide()
        displayProvider.onDisplayChange { [weak self] in
            self?.refreshDisplays()
        }
        applicationProvider.onRunningApplicationsChange { [weak self] in
            self?.refreshContents()
        }
        refreshDisplays()
    }

    // MARK: - Holding still during a drag

    private enum HeldRefresh { case displays, contents, appearance }
    private var held: Set<HeldRefresh> = []
    /// Counted, because dragging from one dock to the next can enter the second
    /// before leaving the first.
    private var activeDrags = 0

    /// Notes a refresh for later if a drag is under way.
    private func holds(_ refresh: HeldRefresh) -> Bool {
        guard activeDrags > 0 else { return false }
        held.insert(refresh)
        return true
    }

    public func beginDrag() { activeDrags += 1 }

    public func endDrag() {
        guard activeDrags > 0 else { return }
        activeDrags -= 1
        guard activeDrags == 0, !held.isEmpty else { return }

        let missed = held
        held = []
        if missed.contains(.appearance) { presenter.refreshAppearance() }
        // Either way this ends by rendering the contents.
        if missed.contains(.displays) { refreshDisplays() } else { refreshContents() }
    }

    // MARK: - Displays

    /// Brings surfaces in line with the currently connected, enabled displays.
    public func refreshDisplays() {
        let connected = displayProvider.connectedDisplays
        if holds(.displays) {
            // A dock cannot wait for the drag when its display has gone.
            for id in presenter.presentedDisplays.subtracting(connected.map(\.id)) {
                presenter.dismiss(id)
            }
            return
        }
        let plan = DisplayReconciler.plan(
            connected: connected,
            existingPanels: presenter.presentedDisplays,
            configuration: configuration
        )

        if !plan.isEmpty {
            apply(plan, connected: connected)
        }
        refreshContents()
    }

    private func apply(_ plan: ReconciliationPlan, connected: [DisplayInfo]) {
        for id in plan.toRemove {
            presenter.dismiss(id)
        }
        for id in plan.toCreate {
            guard let info = connected.first(where: { $0.id == id }) else { continue }
            presenter.present(on: info, configuration: configuration)
        }
        // Resolution or arrangement may have changed under a surviving surface.
        for id in plan.toUpdate {
            presenter.reposition(id)
        }
    }

    // MARK: - Contents

    /// Recomputes what every surface shows.
    ///
    /// Every surface shows the same contents, so the list is built once and
    /// rendered everywhere — not rebuilt per display.
    public func refreshContents() {
        guard !holds(.contents) else { return }
        let widgets = WidgetArrangement.shown(
            configuration.widgets, hasBattery: hasBattery(for: configuration.widgets))
        // Before rendering, so a new tile already has something to draw. With
        // no dock on screen there is nobody to read them for.
        widgetMonitor.run(
            presenter.presentedDisplays.isEmpty ? [] : widgets,
            clockStyle: configuration.clockStyle)

        presenter.render(
            DockContentBuilder.elements(
                pinned: configuration.pinnedItems,
                running: applicationProvider.runningApplications,
                recents: recentApplications(),
                folders: pinnedFolders(),
                minimizedWindows: applicationProvider.minimizedWindows,
                widgets: widgets,
                showsRunningApps: configuration.showsRunningApps,
                showsRecentApps: configuration.showsRecentApps
            )
        )
    }

    /// Re-read on every refresh rather than cached at launch.
    ///
    /// The Dock rewrites `recent-apps` as applications are used, so a list
    /// captured once is stale by the time anyone looks at it. This is a
    /// defaults lookup, not a file watch — the alternative, watching the plist
    /// as ExtraDock does, costs a file descriptor and rules out sandboxing.
    private func recentApplications() -> [ApplicationInfo] {
        guard configuration.showsRecentApps else { return [] }

        return SystemDockPreferences.applications(
            fromTiles: systemDock.recentApplicationTiles,
            isInstalled: applicationCatalog.applicationExists(atPath:)
        )
    }

    /// Folders the user pinned to their Dock, re-read for the same reason.
    ///
    /// Mirrored rather than seeded, unlike the applications: a folder has no
    /// running state to diverge from, nothing about it is worth a separate
    /// arrangement, and someone who adds Downloads to their Dock plainly wants
    /// it on both.
    private func pinnedFolders() -> [DockFolder] {
        SystemDockPreferences.folders(
            fromTiles: systemDock.persistentOtherTiles,
            exists: applicationCatalog.applicationExists(atPath:)
        )
    }

    /// Rebuilds surface chrome after an accessibility or appearance change.
    public func refreshAppearance() {
        guard !holds(.appearance) else { return }
        presenter.refreshAppearance()
        refreshContents()
    }

    // MARK: - Browsing and importing

    /// Every installed application, filed by initial for a browser menu.
    ///
    /// Read on demand so an application installed while fruit-dock is running
    /// still appears.
    public var installedApplicationGroups: [ApplicationGroup] {
        ApplicationCatalog.groups(from: applicationCatalog.installedApplications)
    }

    /// Merges the system Dock's pinned applications into ours. FR-3.1.
    ///
    /// A one-off action rather than a live sync. Continuous mirroring would
    /// make the two docks the same dock, which defeats the point of a second
    /// one, and would silently undo any arrangement the user made here.
    /// Merging rather than replacing is the same argument: what they already
    /// pinned is theirs, and an import must never be able to lose it.
    public func importFromSystemDock() {
        let imported = SystemDockPreferences.applications(
            fromTiles: systemDock.persistentApplicationTiles,
            isInstalled: applicationCatalog.applicationExists(atPath:)
        )
        // `pin` is a no-op for anything already pinned, so existing items keep
        // both their place and their order.
        for application in imported {
            configuration.pin(application)
        }

        store.save(configuration)
        refreshContents()
    }

    // MARK: - Settings

    /// Applies a change and shows it, or does nothing if it changes nothing.
    func changeConfiguration(_ change: (inout DockConfiguration) -> Void) {
        var changed = configuration
        change(&changed)
        guard changed != configuration else { return }
        configuration = changed
        store.save(configuration)
        refreshContents()
    }

    public func setEnabled(_ enabled: Bool, for display: DisplayID) {
        configuration.setEnabled(enabled, for: display)
        store.save(configuration)
        refreshDisplays()
    }

    public func setEdge(_ edge: DockEdge) {
        configuration.edge = edge
        store.save(configuration)
        // Orientation is fixed when a surface is built, so an edge change
        // needs new surfaces rather than a reposition.
        presenter.dismissAll()
        refreshDisplays()
    }

    public func setShowsRunningApps(_ shows: Bool) {
        configuration.showsRunningApps = shows
        store.save(configuration)
        refreshContents()
    }

    public func setShowsRecentApps(_ shows: Bool) {
        configuration.showsRecentApps = shows
        store.save(configuration)
        refreshContents()
    }

    public func setShowsWindowPreviews(_ shows: Bool) {
        configuration.showsWindowPreviews = shows
        store.save(configuration)
        presenter.setShowsWindowPreviews(shows)
        refreshContents()
    }

    public func setAutoHides(_ hides: Bool) {
        configuration.autoHides = hides
        store.save(configuration)
        applyAutoHide()
    }

    /// The timing is Apple's rather than ours: it has no setting on macOS either,
    /// and whoever changed it there did so to change how their Dock feels.
    private func applyAutoHide() {
        presenter.setAutoHide(
            configuration.autoHides
                ? AutoHideTiming(
                    delay: systemDock.autoHideDelay,
                    timeModifier: systemDock.autoHideTimeModifier)
                : nil)
    }

    public func setAvoidsSystemDockDisplay(_ avoids: Bool) {
        configuration.avoidsSystemDockDisplay = avoids
        store.save(configuration)
        // Changes which displays qualify, so this is a display-level refresh.
        refreshDisplays()
    }

    // MARK: - Widgets

    /// The widgets this Mac has something to show for.
    public var offeredWidgets: [DockWidget] {
        WidgetArrangement.shown(DockWidget.allCases, hasBattery: widgetSystem.battery != nil)
    }

    /// Asked only when it matters: this runs on every refresh, and most docks
    /// have no battery widget.
    private func hasBattery(for widgets: [DockWidget]) -> Bool {
        widgets.contains(.battery) && widgetSystem.battery != nil
    }

    public func setWidget(_ widget: DockWidget, isShown: Bool) {
        configuration.setWidget(widget, isShown: isShown)
        store.save(configuration)
        refreshContents()
    }

    public func setClockStyle(_ style: ClockStyle) {
        configuration.clockStyle = style
        store.save(configuration)
        refreshContents()
    }
}

// MARK: - DockActionHandling

extension DockCoordinator: DockActionHandling {
    public func activate(_ application: ApplicationInfo, on displayID: DisplayID?) {
        applicationProvider.activateOrLaunch(application, on: displayID)
    }

    public func quit(_ application: ApplicationInfo) {
        applicationProvider.quit(application)
    }

    public func togglePin(_ application: ApplicationInfo) {
        if configuration.isPinned(application.bundleIdentifier) {
            configuration.unpin(application.bundleIdentifier)
        } else {
            configuration.pin(application)
        }
        store.save(configuration)
        refreshContents()
    }

    public func isPinned(_ application: ApplicationInfo) -> Bool {
        configuration.isPinned(application.bundleIdentifier)
    }

    public func hide(_ application: ApplicationInfo) {
        applicationProvider.hide(application)
    }

    public func revealInFinder(_ application: ApplicationInfo) {
        applicationProvider.revealInFinder(application)
    }

    public func open(_ widget: DockWidget, on displayID: DisplayID?) {
        switch widget.destination {
        case .application(let application): activate(application, on: displayID)
        case .settings(let pane): widgetSystem.openSettings(pane)
        }
    }

    public func remove(_ widget: DockWidget) {
        setWidget(widget, isShown: false)
    }

    public func move(_ widget: DockWidget, _ direction: WidgetMove) {
        configuration.widgets = WidgetArrangement.moving(
            widget, direction, in: configuration.widgets,
            hasBattery: hasBattery(for: configuration.widgets))
        store.save(configuration)
        refreshContents()
    }

    public func openTrash() {
        applicationProvider.openTrash()
    }

    public func open(_ folder: DockFolder) {
        applicationProvider.open(folderAtPath: folder.path)
    }

    public func canReadWithoutAsking(_ folder: DockFolder) -> Bool {
        configuration.readableFolders.contains(folder.path)
    }

    public func didRead(_ folder: DockFolder, succeeded: Bool) {
        guard succeeded != canReadWithoutAsking(folder) else { return }
        if succeeded {
            configuration.readableFolders.insert(folder.path)
        } else {
            configuration.readableFolders.remove(folder.path)
        }
        store.save(configuration)
    }

    public func openWindows(of application: ApplicationInfo) -> [OpenWindow] {
        applicationProvider.openWindows(of: application)
    }

    public func raise(_ window: OpenWindow, of application: ApplicationInfo) {
        applicationProvider.raise(window, of: application)
        // It may have been minimised, which nothing announces.
        refreshContents()
    }

    public func restore(_ window: WindowTile) {
        applicationProvider.restore(window)
        // The window leaving the dock changes what belongs on it, and nothing
        // else will notice: minimising and un-minimising are not launches or
        // terminations, so the running-applications notification never fires.
        refreshContents()
    }
}
