import AppKit
import FruitDockCore

/// Turns the coordinator's decisions into real windows.
///
/// The only owner of `DockPanel` instances. Isolating window creation here is
/// what lets `DockCoordinator` be tested without opening windows.
@MainActor
final class PanelPresenter: DockPresenting {
    weak var actionHandler: (any DockActionHandling)? {
        didSet { stacks.actionHandler = actionHandler }
    }
    weak var dragHandler: (any DockDragHandling)?

    private var panels: [DisplayID: DockPanel] = [:]
    private var lastElements: [DockElement] = []

    /// What each panel was built from, so a panel can be rebuilt without the
    /// coordinator having to describe it again. `reposition` is told only which
    /// display moved, and rebuilding needs more than that.
    private var displays: [DisplayID: DisplayInfo] = [:]
    private var configuration: DockConfiguration = .default

    private let previews = WindowPreviews()
    private let badges = DockBadges()
    let autoHide = AutoHideController()
    private let stacks: FolderStacks
    private var dayObserver: NSObjectProtocol?
    private var widgets: [DockWidget: WidgetSnapshot] = [:]

    init(stacks: FolderStacks = FolderStacks()) {
        self.stacks = stacks
        stacks.onChange = { [weak self] in self?.refreshArtwork() }
        previews.onChange = { [weak self] in self?.refreshArtwork() }
        badges.onChange = { [weak self] in self?.refreshArtwork() }
        dayObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshArtwork() }
        }
    }

    /// Redraws what can change without the dock's contents changing.
    private func refreshArtwork() {
        for panel in panels.values { panel.refreshArtwork() }
    }

    func setShowsWindowPreviews(_ shows: Bool) {
        previews.isEnabled = shows
        refreshArtwork()
    }

    func setAutoHide(_ timing: AutoHideTiming?) { autoHide.setTiming(timing) }

    var presentedDisplays: Set<DisplayID> { Set(panels.keys) }

    func present(on display: DisplayInfo, configuration: DockConfiguration) {
        // A display can vanish between the plan being made and carried out.
        // Skipping leaves it absent from `presentedDisplays`, so the next
        // reconciliation simply tries again.
        guard let screen = SystemDisplayProvider.screen(for: display.id) else { return }

        self.displays[display.id] = display
        self.configuration = configuration

        let panel = DockPanel(display: display, screen: screen, configuration: configuration)
        panel.actionHandler = actionHandler
        panel.dragHandler = dragHandler
        panel.artwork = DockBarView.Artwork(
            preview: { [previews] in previews.image(for: $0) },
            badge: { [badges] in badges.labels[$0.path] },
            widget: { [weak self] in self?.widgets[$0] },
            folder: { [stacks] in stacks.topImage(of: $0) })
        panel.onOpenFolder = { [stacks] in stacks.toggle($0, from: $1, edge: $2) }
        panels[display.id] = panel
        autoHide.attach(panel, to: display.id)

        // A surface created mid-session has missed the last render.
        if !lastElements.isEmpty {
            panel.update(elements: lastElements)
            panel.fadeIn()
        }
    }

    func dismiss(_ displayID: DisplayID) {
        stacks.close()
        // Detached from the dictionary before fading, so a surface mid-fade is
        // never mistaken for a live one if displays change again during it.
        panels.removeValue(forKey: displayID)?.fadeOutAndClose()
        autoHide.detach(displayID)
    }

    func dismissAll() {
        stacks.close()
        for panel in panels.values { panel.fadeOutAndClose() }
        panels.removeAll()
        autoHide.detachAll()
    }

    func reposition(_ displayID: DisplayID) {
        guard let panel = panels[displayID] else { return }

        // A resolution change arrives here as a reposition, but icon size is
        // derived from the display's height and fixed when the panel is built.
        // Moving it alone would leave a dock scaled for the resolution the
        // display no longer has.
        if panel.isStale(for: configuration), let display = displays[displayID] {
            rebuild(display)
            return
        }

        panel.updatePosition()
    }

    /// Replaces a panel in place, keeping its contents.
    ///
    /// Closed without fading: a fade would cross with the replacement's fade-in
    /// and read as a flicker, where an instant swap reads as a resize.
    private func rebuild(_ display: DisplayInfo) {
        // Its anchor, and what kept the dock in sight, belong to the old panel.
        stacks.close()
        panels.removeValue(forKey: display.id)?.close()
        present(on: display, configuration: configuration)
    }

    func render(_ elements: [DockElement]) {
        lastElements = elements
        badges.setActive(!panels.isEmpty)
        // Pointless with nowhere to draw them.
        previews.update(for: panels.isEmpty ? [] : elements)
        stacks.update(for: panels.isEmpty ? [] : elements)
        for panel in panels.values {
            panel.update(elements: elements)
            // Panels are created transparent so they never flash at the wrong
            // size; revealing here means contents and frame are already set.
            panel.fadeIn()
        }
    }

    func show(_ snapshot: WidgetSnapshot, for widget: DockWidget) {
        widgets[widget] = snapshot
        for panel in panels.values { panel.refreshWidgets(widget) }
    }

    func refreshAppearance() {
        for panel in panels.values {
            panel.refreshAppearance()
            // Drawn with more contrast when that is asked for.
            panel.refreshWidgets()
        }
    }
}
