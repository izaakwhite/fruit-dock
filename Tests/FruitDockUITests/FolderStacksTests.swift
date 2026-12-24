import AppKit
import Testing
@testable import FruitDockUI
import FruitDockCore

/// Clicking folders for real, in windows that are never shown.
@MainActor
@Suite("Opening folder stacks", .enabled(if: !NSScreen.screens.isEmpty))
struct FolderStacksTests {

    final class Reader: FolderReading {
        var folders: [String: [StackItem]] = [:]
        private(set) var reads: [String] = []

        func contents(ofFolderAtPath path: String) async -> [StackItem]? {
            reads.append(path)
            return folders[path]
        }
    }

    /// A dock holding one folder, and everything a click on it reaches.
    @MainActor
    final class Subject {
        let reader = Reader()
        let handler = DockRenderingTests.Handler()
        let stacks: FolderStacks
        let bar = DockBarView(edge: .bottom)
        let window: NSWindow
        let folder: DockFolder
        var presented: [FolderStackPanel] = []
        var menus: [NSMenu] = []
        var opened: [String] = []

        init(showAs: DockFolder.ViewStyle, items: Int?) {
            folder = DockFolder(name: "Stuff", path: "/stack", showAs: showAs, arrangement: .name)
            reader.folders["/stack"] = items.map { count in
                (0..<count).map { StackItem(name: "Item \($0)", path: "/stack/\($0)") }
            }
            stacks = FolderStacks(reader: reader)
            window = NSWindow(
                contentRect: NSRect(x: 400, y: 0, width: 100, height: 70),
                styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = bar

            stacks.actionHandler = handler
            stacks.present = { [weak self] in self?.presented.append($0) }
            stacks.popUp = { [weak self] menu, _ in self?.menus.append(menu) }
            stacks.openItem = { [weak self] in self?.opened.append($0.path) }
            stacks.onChange = { [weak self] in self?.bar.refreshArtwork() }
            bar.actionHandler = handler
            bar.artwork.folder = { [stacks] in stacks.topImage(of: $0) }
            bar.onOpenFolder = { [stacks] in stacks.toggle($0, from: $1, edge: .bottom) }
            render()
        }

        func render() {
            bar.update(elements: [.folder(folder)], iconSize: 48)
            window.layoutIfNeeded()
            stacks.update(for: [.folder(folder)])
        }

        func click() {
            _ = bar.subviews.compactMap { $0 as? NSStackView }.first?
                .arrangedSubviews.first?.accessibilityPerformPress()
        }

        /// What the open stack lists, in order.
        var labels: [String]? {
            switch stacks.panel?.content {
            case .fan(_, let entries), .grid(_, let entries): entries.map(\.label)
            case nil: nil
            }
        }
        var isFan: Bool {
            if case .fan = stacks.panel?.content { return true }
            return false
        }
    }

    /// Waits for the tasks a click starts, which this runs on the same thread as.
    private func wait(until isDone: () -> Bool) async throws {
        for _ in 0..<200 {
            if isDone() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("nothing happened")
    }

    /// Long enough for anything that wrongly happens to have happened.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(50)) }

    // MARK: - Privacy

    @Test("Drawing a dock never reads a folder that has not been clicked")
    func drawingReadsNothing() async throws {
        let subject = Subject(showAs: .fan, items: 3)
        subject.render()
        subject.bar.refreshArtwork()
        try await settle()

        #expect(subject.reader.reads.isEmpty)
        #expect(subject.stacks.topImage(of: subject.folder) == nil)
    }

    @Test("Once read, a folder's tile shows its top item, now and at the next launch")
    func readFolderShowsItsTop() async throws {
        let subject = Subject(showAs: .fan, items: 3)
        subject.click()
        try await wait { subject.stacks.topImage(of: subject.folder) != nil }
        #expect(subject.reader.reads.count == 1)
        #expect(subject.handler.readable == ["/stack"])

        let relaunched = FolderStacks(reader: subject.reader)
        relaunched.actionHandler = subject.handler
        relaunched.update(for: [.folder(subject.folder)])
        try await wait { relaunched.topImage(of: subject.folder) != nil }

        // And reads once, however often the dock is drawn.
        relaunched.update(for: [.folder(subject.folder)])
        try await settle()
        #expect(subject.reader.reads.count == 2)
    }

    @Test("A folder set to show as a folder keeps its own icon")
    func displayAsFolderKeepsIcon() async throws {
        let subject = Subject(showAs: .fan, items: 3)
        subject.handler.readable = ["/stack"]
        var folder = subject.folder
        folder.displayAs = .folder
        subject.stacks.update(for: [.folder(folder)])
        try await settle()
        #expect(subject.reader.reads.isEmpty)
    }

    @Test("Being refused opens the folder in Finder, and is not asked again at launch")
    func refusalFallsBackToFinder() async throws {
        let subject = Subject(showAs: .fan, items: nil)
        subject.handler.readable = ["/stack"]
        subject.click()
        try await wait { !subject.handler.openedInFinder.isEmpty }

        #expect(subject.handler.openedInFinder == ["/stack"])
        #expect(subject.handler.readable.isEmpty)
        #expect(!subject.stacks.isOpen)
    }

    // MARK: - Opening and closing

    @Test("A click opens the stack and another closes it")
    func clickToggles() async throws {
        let subject = Subject(showAs: .fan, items: 3)
        subject.click()
        // Impatience must not cancel the first click.
        subject.click()
        try await wait { subject.stacks.isOpen }

        #expect(subject.isFan)
        #expect(subject.labels == ["Item 0", "Item 1", "Item 2", "Open in Finder"])
        #expect(subject.presented.count == 1)

        subject.click()
        try await settle()
        #expect(!subject.stacks.isOpen)
        #expect(subject.reader.reads.count == 1)
    }

    @Test("A full folder fans what fits, and says how much more there is")
    func fanCountsTheRest() async throws {
        let subject = Subject(showAs: .fan, items: 30)
        subject.click()
        try await wait { subject.stacks.isOpen }

        let labels = try #require(subject.labels)
        #expect(labels.count <= StackLayout.maximumFanItems + 1)
        #expect(labels.last == "\(30 - labels.count + 1) More in Finder")
    }

    @Test("A grid holds everything")
    func gridHoldsEverything() async throws {
        let subject = Subject(showAs: .automatic, items: 30)
        subject.click()
        try await wait { subject.stacks.isOpen }

        #expect(!subject.isFan)
        #expect(subject.labels?.count == 31)
        #expect(subject.labels?.last == "Open in Finder")
    }

    @Test("Choosing an item opens it and closes the stack")
    func choosingOpens() async throws {
        for (index, opened, inFinder) in [(1, ["/stack/1"], []), (3, [], ["/stack"])] {
            let subject = Subject(showAs: .fan, items: 3)
            subject.click()
            try await wait { subject.stacks.isOpen }
            let panel = try #require(subject.stacks.panel)
            guard case .fan(_, let entries) = panel.content else { return }

            panel.onOpen(entries[index])

            #expect(subject.opened == opened)
            #expect(subject.handler.openedInFinder == inFinder)
            #expect(!subject.stacks.isOpen)
        }
    }

    @Test("Escape closes the stack, and so does losing the keyboard")
    func closes() async throws {
        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53))
        for close in [{ $0.sendEvent(escape) }, { $0.resignKey() }]
            as [@MainActor (FolderStackPanel) -> Void]
        {
            let subject = Subject(showAs: .grid, items: 3)
            subject.click()
            try await wait { subject.stacks.isOpen }
            close(try #require(subject.stacks.panel))
            #expect(!subject.stacks.isOpen)
        }
    }

    @Test("A dock the presenter puts up opens folders, and closes them when it goes")
    func presenterIsWired() async throws {
        let subject = Subject(showAs: .grid, items: 3)
        let presenter = PanelPresenter(stacks: subject.stacks)
        presenter.actionHandler = subject.handler
        let id = try #require(
            NSScreen.screens.first.flatMap(SystemDisplayProvider.displayID(for:)))
        // Transparent until it is rendered, which this never does.
        presenter.present(on: DisplayInfo(id: id, name: "Test"), configuration: .default)
        defer { presenter.dismissAll() }

        let panel = try #require(NSApplication.shared.windows
            .compactMap { $0 as? DockPanel }.last { $0.actionHandler === subject.handler })
        panel.update(elements: [.folder(subject.folder)])
        let bar = try #require(
            panel.contentView?.subviews.flatMap(\.subviews)
                .compactMap { $0 as? DockBarView }.first)
        let tile = try #require(
            bar.subviews.compactMap { $0 as? NSStackView }.first?.arrangedSubviews.first)

        #expect(tile.accessibilityPerformPress())
        try await wait { subject.stacks.isOpen }
        // An auto-hiding dock would otherwise leave as the pointer moved up
        // into what it had just opened.
        #expect(panel.isHeldRevealed)
        subject.stacks.close()
        #expect(!panel.isHeldRevealed)

        #expect(tile.accessibilityPerformPress())
        try await wait { subject.stacks.isOpen }
        presenter.dismissAll()
        #expect(!subject.stacks.isOpen)
    }

    @Test("The grid's background leaves clicks to what is in it")
    func gridTakesClicks() async throws {
        let subject = Subject(showAs: .grid, items: 3)
        subject.click()
        try await wait { subject.stacks.isOpen }
        let content = try #require(subject.stacks.panel?.contentView)
        content.layoutSubtreeIfNeeded()
        let hit = content.hitTest(NSPoint(x: content.bounds.midX, y: content.bounds.midY))
        #expect(hit != nil && hit !== content)
    }

    // MARK: - Views

    /// What VoiceOver finds, by walking the tree as it does. By key, because
    /// SwiftUI's elements answer the protocol's methods without adopting it.
    private func buttons(in element: NSObject) -> [NSObject] {
        let own = element.value(forKey: "accessibilityRole") as? String == "AXButton"
        let children = element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []
        return (own ? [element] : []) + children.flatMap(buttons)
    }

    @Test("VoiceOver can press every item, by name",
          arguments: [DockFolder.ViewStyle.fan, .grid])
    func itemsAreAccessible(style: DockFolder.ViewStyle) async throws {
        let subject = Subject(showAs: style, items: 3)
        subject.click()
        try await wait { subject.stacks.isOpen }
        let panel = try #require(subject.stacks.panel)
        #expect(panel.accessibilityLabel() == "Stuff")

        let content = try #require(panel.contentView)
        content.layoutSubtreeIfNeeded()
        // SwiftUI builds nothing for VoiceOver until something asks this way.
        // Called by name because Swift knows it only as deprecated.
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: true, with: "AXEnhancedUserInterface")
        try await wait { !buttons(in: content).isEmpty }
        let found = buttons(in: content)
        #expect(found.compactMap { $0.value(forKey: "accessibilityLabel") as? String } == subject.labels)

        _ = found[1].perform(NSSelectorFromString("accessibilityPerformPress"))
        #expect(subject.opened == ["/stack/1"])
    }

    /// One at a time: there is only one mouse, and presses that overlap in two
    /// windows are not both clicks.
    @Test("An item can be clicked on its icon and on its label, whichever side that is",
          .serialized, arguments: [0.02, 0.5])
    func itemsAreClickable(position: Double) async throws {
        let display = ScreenRect(x: 0, y: 0, width: 1440, height: 875)
        let items = (0..<3).map { StackItem(name: "Item number \($0)", path: "/stack/\($0)") }
        let layout = StackLayout.fan(
            itemCount: 3,
            anchor: ScreenRect(x: 1440 * position, y: 14, width: 48, height: 48),
            in: display, labelWidth: StackFanView.labelWidth(for: items, itemCount: 3))
        let panel = FolderStackPanel(
            folder: DockFolder(name: "Stuff", path: "/stack"),
            content: .fan(layout, StackEntry.entries(for: items, hiddenCount: 0)),
            anchor: .zero, animates: false)
        var opened: [String] = []
        panel.onOpen = { opened.append($0.label) }
        // SwiftUI ignores clicks in a window that is not on screen, so this one
        // is, but transparent.
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        defer { panel.close() }
        try await settle()

        func click(_ x: Double) async throws {
            let centre = layout.items[1].centre
            let point = NSPoint(
                x: centre.x - layout.frame.minX + x, y: centre.y - layout.frame.minY)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                panel.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1)))
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        let outside: Double = layout.labelsOnLeft ? -1 : 1
        #expect(layout.labelsOnLeft == (position == 0.5))
        try await click(0)
        try await click(outside * 70)
        #expect(opened == ["Item number 1", "Item number 1"])
        // The side without a label is not part of the item.
        try await click(outside * -34)
        #expect(opened.count == 2)
    }

    // MARK: - Lists

    @Test("A list is a menu, whose submenus are read only as they open")
    func listsAreLazy() async throws {
        let subject = Subject(showAs: .list, items: 2)
        subject.reader.folders["/stack"]?.append(
            StackItem(name: "Older", path: "/stack/Older", isFolder: true))
        subject.reader.folders["/stack/Older"] = [StackItem(name: "Deep", path: "/stack/Older/d")]
        subject.click()
        try await wait { !subject.menus.isEmpty }

        let menu = try #require(subject.menus.first)
        #expect(menu.items.map(\.title) == ["Item 0", "Item 1", "Older", "", "Open in Finder"])
        #expect(subject.reader.reads == ["/stack"])

        let submenu = try #require(menu.items[2].submenu)
        submenu.delegate?.menuNeedsUpdate?(submenu)
        try await wait { submenu.items.count > 1 }
        #expect(submenu.items.map(\.title) == ["Deep", "", "Open in Finder"])
        #expect(subject.reader.reads == ["/stack", "/stack/Older"])

        submenu.performActionForItem(at: 0)
        submenu.performActionForItem(at: 2)
        #expect(subject.opened == ["/stack/Older/d", "/stack/Older"])
        menu.performActionForItem(at: 4)
        #expect(subject.handler.openedInFinder == ["/stack"])
    }

    // MARK: - Reading for real

    @Test("A real folder is listed without hidden files, and followed as it changes")
    func realFolder() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fruit-dock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("Folder"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        for name in ["b.txt", ".hidden"] {
            try Data("hello".utf8).write(to: url.appendingPathComponent(name))
        }

        let reader = SystemFolderReader()
        let items = try #require(await reader.contents(ofFolderAtPath: url.path))
        #expect(FolderStack.ordered(items, by: .name).map(\.path.lastComponent)
            == ["b.txt", "Folder"])
        #expect(items.filter(\.isFolder).map(\.name) == ["Folder"])
        #expect(items.allSatisfy { $0.dateAdded != nil && $0.dateModified != nil })
        #expect(await reader.contents(ofFolderAtPath: url.path + "/missing") == nil)

        let handler = DockRenderingTests.Handler()
        let folder = DockFolder(name: "Stuff", path: url.path, arrangement: .name)
        handler.readable = [url.path]
        let stacks = FolderStacks()
        stacks.actionHandler = handler
        var changes = 0
        stacks.onChange = { changes += 1 }
        stacks.update(for: [.folder(folder)])
        // The icon, then its thumbnail.
        try await wait { stacks.topItem(of: folder)?.path.lastComponent == "b.txt" }

        try Data("new".utf8).write(to: url.appendingPathComponent("a.txt"))
        try await wait { stacks.topItem(of: folder)?.path.lastComponent == "a.txt" }
        #expect(changes >= 2)
    }
}

private extension String {
    var lastComponent: String { (self as NSString).lastPathComponent }
}
