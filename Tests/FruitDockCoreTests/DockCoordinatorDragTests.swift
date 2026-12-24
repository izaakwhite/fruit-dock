import Testing
@testable import FruitDockCore

/// That drags reach the settings, the files and the docks — not what they
/// decide, which `DockDragTests` covers.
@MainActor
@Suite("Dock coordinator — dragging")
struct DockCoordinatorDragTests {
    private let displays = FakeDisplayProvider([Fixture.builtIn, Fixture.external])
    private let apps = FakeApplicationProvider([Fixture.safari])
    private let store = FakeConfigurationStore(DockConfiguration(
        pinnedItems: [Fixture.safari, Fixture.terminal].map(DockItem.init)))
    private let files = FakeFileOperations()
    private let presenter = FakePresenter()
    private let coordinator: DockCoordinator

    init() {
        coordinator = DockCoordinator(
            displayProvider: displays, applicationProvider: apps, systemDock: FakeSystemDock(),
            applicationCatalog: FakeApplicationCatalog(), fileOperations: files, store: store,
            presenter: presenter, widgetSystem: FakeWidgetSystem())
        coordinator.start()
    }

    @Test("A widget takes no files")
    func widgetsRefuseFiles() {
        #expect(coordinator.action(
            for: ["/tmp/a"], on: .widget(.clock), permitted: [.copy, .move]) == nil)
    }

    @Test("An app launching mid-drag waits until the drag ends")
    func holdsContents() {
        coordinator.beginDrag()
        let renders = presenter.renderCount
        apps.simulateChange(to: [Fixture.safari, Fixture.preview])
        #expect(presenter.renderCount == renders)

        coordinator.endDrag()
        #expect(presenter.renderCount == renders + 1)
        #expect(presenter.renderedApps == [Fixture.safari, Fixture.terminal, Fixture.preview])
    }

    @Test("A drag during which nothing happened redraws nothing")
    func quietDrag() {
        let renders = presenter.renderCount
        coordinator.beginDrag()
        coordinator.endDrag()
        // Unbalanced, which must not leave the next drag unheld.
        coordinator.endDrag()
        #expect(presenter.renderCount == renders)

        coordinator.beginDrag()
        apps.simulateChange(to: [])
        #expect(presenter.renderCount == renders)
    }

    @Test("Moving from one dock to the next keeps both held")
    func overlappingDrags() {
        coordinator.beginDrag()
        coordinator.beginDrag()
        coordinator.endDrag()
        let renders = presenter.renderCount
        apps.simulateChange(to: [])
        #expect(presenter.renderCount == renders)
        coordinator.endDrag()
        #expect(presenter.renderCount == renders + 1)
    }

    @Test("A display unplugged mid-drag loses its dock at once; the rest waits")
    func displayChangeMidDrag() {
        coordinator.beginDrag()
        let new = DisplayInfo(id: DisplayID(3), name: "New")
        displays.simulateChange(to: [Fixture.builtIn, new])
        #expect(presenter.presentedDisplays == [Fixture.builtIn.id])
        #expect(presenter.repositioned.isEmpty)

        coordinator.endDrag()
        #expect(presenter.presentedDisplays == [Fixture.builtIn.id, new.id])
    }

    @Test("An appearance change waits too")
    func holdsAppearance() {
        coordinator.beginDrag()
        coordinator.refreshAppearance()
        #expect(presenter.appearanceRefreshCount == 0)
        coordinator.endDrag()
        #expect(presenter.appearanceRefreshCount == 1)
    }

    @Test("Reordering is saved and drawn once the drag ends")
    func reorders() {
        coordinator.beginDrag()
        coordinator.pin(Fixture.terminal, at: 0)
        coordinator.endDrag()
        #expect(store.stored?.pinnedItems.map(\.name) == ["Terminal", "Safari"])
        #expect(presenter.renderedApps == [Fixture.terminal, Fixture.safari])

        let saves = store.saveCount
        coordinator.pin(Fixture.terminal, at: 0)
        #expect(store.saveCount == saves)
    }

    @Test("Removing a running app leaves it on the dock, unpinned")
    func removes() {
        coordinator.unpin(Fixture.safari)
        coordinator.unpin(Fixture.terminal)
        #expect(store.stored?.pinnedItems.isEmpty == true)
        #expect(presenter.renderedElements.compactMap(\.entry)
            == [DockEntry(application: Fixture.safari, isPinned: false, isRunning: true)])
    }

    @Test("Files reach the app they are dropped on, if it can open them")
    func opensFiles() throws {
        let tile = DockElement.app(
            DockEntry(application: Fixture.preview, isPinned: true, isRunning: false))
        #expect(coordinator.action(for: ["/a.pdf"], on: tile, permitted: .copy) == nil)

        apps.openers = [Fixture.preview.id]
        let action = try #require(
            coordinator.action(for: ["/a.pdf"], on: tile, permitted: .copy))
        coordinator.perform(action, with: ["/a.pdf"], on: Fixture.external.id)
        #expect(apps.opened.first?.files == ["/a.pdf"])
        #expect(apps.opened.first?.app == Fixture.preview)
        #expect(apps.opened.first?.display == Fixture.external.id)
    }

    @Test("Files reach folders and the Trash, and the dock is redrawn after")
    func movesFiles() throws {
        func drop(_ file: String, on element: DockElement) throws {
            let action = try #require(
                coordinator.action(for: [file], on: element, permitted: [.copy, .move]))
            coordinator.perform(action, with: [file], on: nil)
        }
        let renders = presenter.renderCount

        try drop("/tmp/a", on: .folder(Fixture.downloads))
        try drop("/Volumes/USB/b", on: .folder(Fixture.downloads))
        #expect(files.transfers.map(\.copying) == [false, true])
        #expect(files.transfers.allSatisfy { $0.folder == Fixture.downloads.path })

        try drop("/tmp/c", on: .trash)
        #expect(files.trashed == [["/tmp/c"]])
        #expect(presenter.renderCount == renders + 3)
    }

    @Test("Nothing can be dropped on a separator")
    func separatorRefuses() {
        #expect(coordinator.action(for: ["/a"], on: .separator, permitted: [.copy, .move]) == nil)
    }
}
