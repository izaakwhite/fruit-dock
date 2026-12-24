import Foundation
import Testing
@testable import FruitDockCore

@MainActor
@Suite("Folder stacks")
struct FolderStackTests {

    private func style(
        _ requested: DockFolder.ViewStyle, items: Int, capacity: Int = 10,
        edge: DockEdge = .bottom
    ) -> FolderStack.Style {
        FolderStack.style(for: requested, itemCount: items, fanCapacity: capacity, edge: edge)
    }

    @Test("Automatic fans what fits and grids the rest")
    func automaticStyle() {
        #expect(style(.automatic, items: 0) == .fan)
        #expect(style(.automatic, items: 10) == .fan)
        #expect(style(.automatic, items: 11) == .grid)
    }

    @Test("A fan that was asked for stays a fan, however full the folder")
    func explicitFan() {
        #expect(style(.fan, items: 500) == .fan)
        #expect(style(.fan, items: 5, capacity: 0) == .grid)
    }

    @Test("Only a dock along the bottom can fan", arguments: [DockEdge.left, .right, .top])
    func otherEdgesUseGrid(edge: DockEdge) {
        #expect(style(.fan, items: 3, edge: edge) == .grid)
        #expect(style(.automatic, items: 3, edge: edge) == .grid)
        #expect(style(.list, items: 3, edge: edge) == .list)
    }

    @Test("Each arrangement sorts by its own property, newest first for dates")
    func ordering() {
        func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }
        let items = [
            StackItem(name: "File 10", path: "/a", kind: "Text", dateAdded: date(3),
                      dateModified: date(1), dateCreated: date(2)),
            StackItem(name: "file 2", path: "/b", kind: "PDF", dateAdded: date(1),
                      dateModified: date(3), dateCreated: date(1)),
            StackItem(name: "Zebra", path: "/c", kind: "PDF", dateAdded: date(2),
                      dateModified: date(2), dateCreated: date(3)),
        ]
        func order(_ arrangement: DockFolder.Arrangement) -> [String] {
            FolderStack.ordered(items, by: arrangement).map(\.path)
        }
        // As Finder does: 2 before 10, whatever the case.
        #expect(order(.name) == ["/b", "/a", "/c"])
        #expect(order(.dateAdded) == ["/a", "/c", "/b"])
        #expect(order(.dateModified) == ["/b", "/c", "/a"])
        #expect(order(.dateCreated) == ["/c", "/a", "/b"])
        #expect(order(.kind) == ["/b", "/c", "/a"])
    }

    @Test("Items without a date come last, and ties do not depend on the listing")
    func orderingIsStable() {
        let items = [
            StackItem(name: "b", path: "/b"), StackItem(name: "a", path: "/2/a"),
            StackItem(name: "a", path: "/1/a"),
            StackItem(name: "z", path: "/z", dateAdded: Date(timeIntervalSince1970: 1)),
        ]
        for listing in [items, items.reversed()] {
            #expect(FolderStack.ordered(listing, by: .dateAdded).map(\.path)
                == ["/z", "/1/a", "/2/a", "/b"])
        }
    }

    @Test("The arrangement is read from the tile, and defaults to name")
    func arrangementIsParsed() {
        var tile = Fixture.directoryTile(Fixture.downloads)
        #expect(SystemDockPreferences.folders(fromTiles: [tile]).first?.arrangement == .dateAdded)

        for broken in [nil, 0, 99] as [Int?] {
            var data = tile["tile-data"] as! [String: Any]
            data["arrangement"] = broken
            tile["tile-data"] = data
            #expect(SystemDockPreferences.folders(fromTiles: [tile]).first?.arrangement == .name)
        }
    }

    @Test("Hovering in a list never reads a folder macOS would ask about")
    func hoveringDoesNotPrompt() {
        func canList(_ path: String, in stack: String) -> Bool {
            FolderStack.canListOnHover(path, inStackAt: stack, home: "/Users/me")
        }
        #expect(canList("/Users/me/Projects", in: "/Users/me"))
        #expect(!canList("/Users/me/Documents", in: "/Users/me"))
        #expect(!canList("/Volumes/Disk", in: "/"))
        #expect(canList("/Users/me/Documents/Tax", in: "/Users/me/Documents"))
        #expect(canList("/Users/me/Documents/Tax/2025", in: "/Users/me/Documents/Tax"))
        #expect(canList("/Users/me/Documentsy", in: "/Users/me"))
    }

    // MARK: - Remembering access

    @Test("A folder read once is remembered across launches, and forgotten on failure")
    func readingIsRemembered() {
        let store = FakeConfigurationStore()
        func launch() -> DockCoordinator {
            DockCoordinator(
                displayProvider: FakeDisplayProvider([Fixture.builtIn]),
                applicationProvider: FakeApplicationProvider(),
                systemDock: FakeSystemDock(folders: [Fixture.downloads]),
                applicationCatalog: FakeApplicationCatalog(),
                fileOperations: FakeFileOperations(),
                store: store, presenter: FakePresenter(),
                widgetSystem: FakeWidgetSystem())
        }
        let folder = Fixture.downloads
        let first = launch()
        first.start()
        #expect(!first.canReadWithoutAsking(folder))

        first.didRead(folder, succeeded: true)
        first.didRead(folder, succeeded: true)
        #expect(store.saveCount == 1)
        #expect(launch().canReadWithoutAsking(folder))

        first.didRead(folder, succeeded: false)
        #expect(!launch().canReadWithoutAsking(folder))
    }
}
