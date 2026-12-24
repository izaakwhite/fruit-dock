import AppKit
import FruitDockCore

/// A folder as a menu, with the folders inside it as submenus.
@MainActor
final class FolderStackMenu: NSObject, NSMenuDelegate {
    private final class FolderMenu: NSMenu {
        var path = ""
        var isFilled = false
    }

    let menu: NSMenu
    private let folder: DockFolder
    private let reader: any FolderReading
    private let onOpen: (StackItem?) -> Void

    /// - Parameter onOpen: given nil for the folder itself.
    init(
        folder: DockFolder, reader: any FolderReading, onOpen: @escaping (StackItem?) -> Void
    ) {
        self.folder = folder
        self.reader = reader
        self.onOpen = onOpen
        self.menu = NSMenu(title: folder.name)
        super.init()
    }

    func fill(with items: [StackItem]) { fill(menu, with: items, openingItself: nil) }

    /// - Parameter itself: what "Open in Finder" opens, nil for the stack.
    private func fill(_ menu: NSMenu, with items: [StackItem], openingItself itself: StackItem?) {
        menu.removeAllItems()
        for item in items {
            let entry = entry(item.name, opening: item)
            let icon = StackArtwork.icon(for: item)
            icon.size = NSSize(width: 16, height: 16)
            entry.image = icon

            if item.isFolder, FolderStack.canListOnHover(
                item.path, inStackAt: folder.path, home: NSHomeDirectory())
            {
                let submenu = FolderMenu(title: item.name)
                submenu.path = item.path
                submenu.delegate = self
                entry.submenu = submenu
            }
            menu.addItem(entry)
        }
        if !items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(entry(FolderStack.finderLabel(hiddenCount: 0), opening: itself))
    }

    private func entry(_ title: String, opening item: StackItem?) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: #selector(open(_:)), keyEquivalent: "")
        entry.target = self
        entry.representedObject = item
        return entry
    }

    @objc private func open(_ sender: NSMenuItem) {
        onOpen(sender.representedObject as? StackItem)
    }

    /// Reads a folder only as its submenu opens. Reading ahead would walk the
    /// whole tree to show its first level.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let menu = menu as? FolderMenu, !menu.isFilled else { return }
        menu.isFilled = true
        menu.removeAllItems()
        let waiting = NSMenuItem(title: "Loading…", action: nil, keyEquivalent: "")
        waiting.isEnabled = false
        menu.addItem(waiting)

        Task {
            let items = await reader.contents(ofFolderAtPath: menu.path)
            fill(
                menu, with: FolderStack.ordered(items ?? [], by: folder.arrangement),
                openingItself: StackItem(name: menu.title, path: menu.path, isFolder: true))
        }
    }
}
