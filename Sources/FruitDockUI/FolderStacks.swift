import AppKit
import FruitDockCore

/// Opens pinned folders beside the dock, and draws what is on top of them.
///
/// One for every dock, since only one stack is ever open.
///
/// A folder is read when it is clicked, and otherwise only if that has worked
/// before: reading Downloads, Desktop or Documents makes macOS ask the user
/// for access, and a dock appearing must never be what raises the question.
@MainActor
final class FolderStacks {
    weak var actionHandler: (any DockActionHandling)?

    /// Called when a folder's tile should be drawn differently.
    var onChange: () -> Void = {}

    // Replaced in tests, which must not put anything on screen or open files.
    var present: (FolderStackPanel) -> Void = { $0.present() }
    var popUp: @MainActor (NSMenu, NSPoint) -> Void = { $0.popUp(positioning: nil, at: $1, in: nil) }
    var openItem: (StackItem) -> Void = {
        NSWorkspace.shared.open(URL(fileURLWithPath: $0.path))
    }

    private let reader: any FolderReading

    private(set) var panel: FolderStackPanel?
    var isOpen: Bool { panel != nil }
    /// Kept for as long as its menu may be open: menu items do not retain it.
    private var list: FolderStackMenu?
    /// The folder a click is waiting on.
    private var opening: DockFolder?

    /// A folder whose tile shows its top item.
    private struct Pile {
        var folder: DockFolder
        var top: StackItem?
        var image: NSImage?
        var watch: FolderWatch?
    }
    private var piles: [String: Pile] = [:]
    private var pendingRefresh: Set<String> = []

    init(reader: any FolderReading = SystemFolderReader()) {
        self.reader = reader
    }

    // MARK: - Opening

    /// Opens the folder, or closes it if it is what is open.
    func toggle(_ folder: DockFolder, from tile: NSView, edge: DockEdge) {
        // A second click while macOS is asking for access is not another
        // request, and must not cancel the first.
        guard opening != folder else { return }

        let wasOpen = panel?.folder.path == folder.path
        close()
        guard !wasOpen, let place = Place(tile: tile, edge: edge)
        else { return }

        opening = folder
        Task {
            let items = await read(folder)
            // Another folder may have been clicked in the meantime.
            guard opening == folder else { return }
            opening = nil

            guard let items else {
                actionHandler?.open(folder)
                return
            }
            let ordered = FolderStack.ordered(items, by: folder.arrangement)
            // The dock may have been rebuilt or moved while macOS was asking.
            show(ordered, of: folder, at: Place(tile: tile, edge: edge) ?? place)
            track(folder, items: ordered)
        }
    }

    func close() {
        opening = nil
        panel?.dismiss()
        panel = nil
    }

    /// Where a stack opens: beside a tile, on that tile's display.
    private struct Place {
        var anchor: NSRect
        var visible: NSRect
        var edge: DockEdge
        weak var dock: (any AutoHidingDock)?

        @MainActor init?(tile: NSView, edge: DockEdge) {
            guard let window = tile.window, let screen = window.screen ?? NSScreen.main
            else { return nil }
            self.anchor = window.convertToScreen(tile.convert(tile.bounds, to: nil))
            self.visible = screen.visibleFrame
            self.edge = edge
            self.dock = window as? any AutoHidingDock
        }
    }

    private func show(_ items: [StackItem], of folder: DockFolder, at place: Place) {
        let anchor = ScreenRect(place.anchor), visible = ScreenRect(place.visible)
        let labelWidth = StackFanView.labelWidth(
            for: items.prefix(StackLayout.maximumFanItems), itemCount: items.count)
        let capacity = StackLayout.fanCapacity(
            anchor: anchor, in: visible, labelWidth: labelWidth)

        let content: FolderStackPanel.Content
        switch FolderStack.style(
            for: folder.showAs, itemCount: items.count, fanCapacity: capacity, edge: place.edge)
        {
        case .list:
            showList(items, of: folder, at: place)
            return
        case .fan:
            let shown = Array(items.prefix(capacity))
            content = .fan(
                StackLayout.fan(
                    itemCount: shown.count, anchor: anchor, in: visible, labelWidth: labelWidth),
                StackEntry.entries(for: shown, hiddenCount: items.count - shown.count))
        case .grid:
            content = .grid(
                StackLayout.grid(
                    itemCount: items.count, anchor: anchor, edge: place.edge, in: visible),
                StackEntry.entries(for: items, hiddenCount: 0))
        }

        let panel = FolderStackPanel(folder: folder, content: content, anchor: place.anchor)
        panel.onOpen = { [weak self] entry in
            self?.close()
            self?.open(entry.item, in: folder)
        }
        panel.onDismiss = { [weak self, weak panel, weak dock = place.dock] in
            dock?.keepRevealed(false, for: .stack)
            if let panel, self?.panel === panel { self?.panel = nil }
        }
        self.panel = panel
        // A list needs none of this: every menu already holds the dock.
        place.dock?.keepRevealed(true, for: .stack)
        present(panel)
    }

    private func showList(_ items: [StackItem], of folder: DockFolder, at place: Place) {
        let list = FolderStackMenu(folder: folder, reader: reader) { [weak self] item in
            self?.open(item, in: folder)
        }
        list.fill(with: items)
        self.list = list

        let frame = StackLayout.place(
            ScreenSize(list.menu.size), beside: ScreenRect(place.anchor), edge: place.edge,
            in: ScreenRect(place.visible))
        // A menu blocks until it closes. Started from inside a task it would
        // hold up the main queue for as long, and submenus are filled from it.
        RunLoop.main.perform(inModes: [.common]) { [popUp] in
            MainActor.assumeIsolated {
                popUp(list.menu, NSPoint(x: frame.minX, y: frame.maxY))
            }
        }
    }

    /// - Parameter item: nil for the folder itself.
    private func open(_ item: StackItem?, in folder: DockFolder) {
        if let item { openItem(item) } else { actionHandler?.open(folder) }
    }

    private func read(_ folder: DockFolder) async -> [StackItem]? {
        let items = await reader.contents(ofFolderAtPath: folder.path)
        actionHandler?.didRead(folder, succeeded: items != nil)
        return items
    }

    // MARK: - Tiles

    /// What the folder's tile shows, or nil for the folder itself.
    func topImage(of folder: DockFolder) -> NSImage? { piles[folder.path]?.image }

    func topItem(of folder: DockFolder) -> StackItem? { piles[folder.path]?.top }

    /// Starts and stops following folders as they come and go from the dock.
    func update(for elements: [DockElement]) {
        let folders = elements.compactMap { element -> DockFolder? in
            if case .folder(let folder) = element, folder.displayAs == .stack { return folder }
            return nil
        }
        let paths = Set(folders.map(\.path))
        piles = piles.filter { paths.contains($0.key) }

        for folder in folders where piles[folder.path]?.folder != folder {
            guard actionHandler?.canReadWithoutAsking(folder) == true else { continue }
            // Claimed before reading, so the next render does not read again.
            piles[folder.path, default: Pile(folder: folder)].folder = folder
            refresh(folder)
        }
    }

    private func refresh(_ folder: DockFolder) {
        Task {
            let items = await read(folder)
            guard piles[folder.path]?.folder == folder else { return }
            guard let items else {
                piles[folder.path] = nil
                onChange()
                return
            }
            track(folder, items: FolderStack.ordered(items, by: folder.arrangement))
        }
    }

    private func track(_ folder: DockFolder, items: [StackItem]) {
        guard folder.displayAs == .stack else { return }
        var pile = piles[folder.path] ?? Pile(folder: folder)
        pile.folder = folder
        if pile.watch == nil {
            pile.watch = FolderWatch(path: folder.path) { [weak self] in
                self?.folderChanged(folder.path)
            }
        }
        let isNew = pile.top != items.first
        pile.top = items.first
        if isNew { pile.image = items.first.map(StackArtwork.icon(for:)) }
        piles[folder.path] = pile

        guard isNew else { return }
        onChange()
        guard let top = items.first else { return }
        Task {
            guard let picture = await StackArtwork.thumbnail(for: top),
                  piles[folder.path]?.top == top
            else { return }
            piles[folder.path]?.image = picture
            onChange()
        }
    }

    /// A download or an unpacked archive changes a folder many times over, so
    /// what follows shortly after counts as the same change.
    private func folderChanged(_ path: String) {
        guard pendingRefresh.insert(path).inserted else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            pendingRefresh.remove(path)
            guard let folder = piles[path]?.folder else { return }
            refresh(folder)
        }
    }
}
