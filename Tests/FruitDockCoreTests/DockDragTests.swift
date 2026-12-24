import Testing
@testable import FruitDockCore

@Suite("Dragging applications on the dock")
struct DockDragTests {
    private let icon = 48.0
    private let metrics = DockMetrics.default
    /// Tile plus gap.
    private let pitch = 52.0

    private func info(_ id: String) -> ApplicationInfo {
        ApplicationInfo(bundleIdentifier: id, name: id, path: "/Applications/\(id).app")
    }
    private func pinned(_ id: String) -> DockElement {
        .app(DockEntry(application: info(id), isPinned: true, isRunning: false))
    }
    private func running(_ id: String) -> DockElement {
        .app(DockEntry(application: info(id), isPinned: false, isRunning: true))
    }
    private let finder = "com.apple.finder"

    /// The middle of each element at rest, measured from the run's middle.
    private func centres(_ elements: [DockElement]) -> [Double] {
        let extents = elements.map { $0.isTile ? icon : metrics.separatorExtent(iconSize: icon) }
        let spacing = metrics.spacing(iconSize: icon)
        let length = extents.reduce(0, +) + Double(extents.count - 1) * spacing
        var start = -length / 2
        return extents.map { extent in
            defer { start += extent + spacing }
            return start + extent / 2
        }
    }

    private func place(
        _ id: String, in elements: [DockElement], along: Double, across: Double = 30,
        hasMoved: Bool = true
    ) -> DockDragPlacement {
        DockDragRules.placement(
            of: id, in: elements, cursor: DockDragCursor(along: along, across: across),
            iconSize: icon, hasMoved: hasMoved)
    }

    // MARK: - Position

    @Test("Over another pinned tile's place, a pinned app takes that place")
    func reordersToTilePosition() {
        let dock = [pinned(finder), pinned("a"), pinned("b"), pinned("c"), .separator, .trash]
        let centres = centres(dock)

        for (tile, expected) in [(1, 0), (2, 1), (3, 2)] {
            #expect(place("b", in: dock, along: centres[tile]) == .insert(expected))
        }
    }

    @Test("Nothing goes before Finder, however far along the pointer is")
    func finderStaysFirst() {
        let dock = [pinned(finder), pinned("a"), pinned("b"), .separator, .trash]
        #expect(place("b", in: dock, along: centres(dock)[0]) == .insert(0))
        #expect(place("b", in: dock, along: centres(dock)[0] - 40) == .insert(0))

        let slots = DockDragRules.arrangement(of: dock, moving: "b", placement: .insert(0))
        #expect(slots == [.element(0), .gap, .element(1), .element(3), .element(4)])
    }

    @Test("Finder can be neither picked up nor placed")
    func finderCannotMove() {
        let dock = [pinned(finder), pinned("a"), .separator, .trash]
        #expect(!DockDragRules.canLift(dock[0]))
        #expect(DockDragRules.canLift(dock[1]))
        #expect(!DockDragRules.canLift(.trash))
        #expect(!DockDragRules.canLift(.separator))
        #expect(place(finder, in: dock, along: 0) == .home)
        #expect(place(finder, in: dock, along: 0, across: 900) == .home)
    }

    @Test("A pinned app held over a later section goes last among the pinned")
    func clampsToLastPinned() {
        let dock = [pinned("a"), pinned("b"), .separator, running("r"), .separator, .trash]
        for tile in 3...5 {
            #expect(place("a", in: dock, along: centres(dock)[tile]) == .insert(1))
        }
    }

    @Test("The opened gap is under the pointer, so it does not flicker")
    func gapOpensUnderPointer() {
        // A narrow separator in the run is what would throw a tile count off.
        let dock = [pinned(finder), pinned("a"), pinned("b"), .separator, running("r"),
                    .separator, .trash]
        for along in stride(from: -170.0, through: 0, by: 7) {
            guard case .insert(let index) = place("new", in: dock, along: along) else { continue }
            let slots = DockDragRules.arrangement(of: dock, moving: "new", placement: .insert(index))
            let drawn = slots.map { slot -> DockElement in
                if case .element(let i) = slot { return dock[i] }
                return pinned("new")
            }
            let gap = centres(drawn)[slots.firstIndex(of: .gap)!]
            let isFirstPlace = index == 0
            #expect(abs(gap - along) <= pitch / 2 || isFirstPlace)
        }
    }

    // MARK: - Pinning

    @Test("An unpinned app is pinned only within the pinned part")
    func unpinnedNeedsPinnedSection() {
        let dock = [pinned(finder), pinned("a"), .separator, running("r"), running("s"),
                    .separator, .trash]
        let centres = centres(dock)
        #expect(place("s", in: dock, along: centres[1]) == .insert(0))
        #expect(place("s", in: dock, along: centres[4], hasMoved: false) == .home)
        #expect(place("s", in: dock, along: centres[4]) == .home)
        #expect(place("s", in: dock, along: centres[6]) == .home)
        // Next to the pinned part, where the gap would open over the app itself.
        #expect(place("r", in: dock, along: centres[3], hasMoved: false) == .home)
    }

    @Test("Nudging a running app beside the pinned ones does not pin it")
    func nudgeIsNotPin() {
        let dock = [pinned("a"), running("r"), running("s"), .separator, .trash]
        let home = centres(dock)[1]
        #expect(place("r", in: dock, along: home, hasMoved: false) == .home)
        // Having been elsewhere, coming back is a choice.
        #expect(place("r", in: dock, along: home) == .insert(1))
        // Its neighbour has not been there, so for it this is a real move.
        #expect(place("s", in: dock, along: home, hasMoved: false) == .insert(1))
    }

    @Test("A dock with nothing pinned still takes an app at its start")
    func emptyDockAcceptsApp() {
        #expect(place("a", in: [.trash], along: -20) == .insert(0))
        #expect(place("a", in: [], along: 0) == .insert(0))
    }

    // MARK: - Removal

    @Test("Only well away from the dock does releasing remove")
    func removalDistance() {
        let dock = [pinned(finder), pinned("a"), pinned("b"), .separator, .trash]
        let top = metrics.breadth(iconSize: icon)
        #expect(place("a", in: dock, along: 0, across: top + 20) == .insert(1))
        #expect(place("a", in: dock, along: 0, across: top + 60) == .home)
        #expect(place("a", in: dock, along: 0, across: top + 99) == .home)
        #expect(place("a", in: dock, along: 0, across: top + 100) == .remove)
        // Off its end, and off its outer side onto another display.
        #expect(place("a", in: dock, along: 400) == .remove)
        #expect(place("a", in: dock, along: 0, across: -100) == .remove)
    }

    @Test("An app that is not pinned has nothing to be removed from")
    func unpinnedIsNotRemoved() {
        let dock = [pinned("a"), running("r"), .separator, .trash]
        #expect(place("r", in: dock, along: 0, across: 900) == .home)
        #expect(place("new", in: dock, along: 0, across: 900) == .home)
    }

    @Test("A click may drift a little")
    func clickTolerance() {
        #expect(!DockDragRules.startsDrag(dx: 2, dy: -3))
        #expect(DockDragRules.startsDrag(dx: 0, dy: 5))
        #expect(DockDragRules.startsDrag(dx: -4, dy: 4))
    }

    // MARK: - Arrangement

    @Test("Home keeps the app's place open, and removal closes it")
    func homeAndRemoval() {
        let dock = [pinned("a"), pinned("b"), .separator, .trash]
        #expect(DockDragRules.arrangement(of: dock, moving: "a", placement: .home)
            == [.gap, .element(1), .element(2), .element(3)])
        #expect(DockDragRules.arrangement(of: dock, moving: "a", placement: .remove)
            == [.element(1), .element(2), .element(3)])
        #expect(DockDragRules.arrangement(of: dock, moving: "new", placement: .home)
            == (0..<4).map(DockDragSlot.element))
    }

    @Test("A section emptied by the drag loses its separator")
    func emptySectionLosesSeparator() {
        let dock = [pinned("a"), .separator, running("r"), .separator, .trash]
        #expect(DockDragRules.arrangement(of: dock, moving: "r", placement: .insert(0))
            == [.gap, .element(0), .element(3), .element(4)])
        #expect(DockDragRules.arrangement(of: dock, moving: "a", placement: .remove)
            == [.element(2), .element(3), .element(4)])
    }

    // MARK: - Resulting order

    private func order(_ ids: [String], pinning id: String, at index: Int) -> [String] {
        var configuration = DockConfiguration(pinnedItems: ids.map { DockItem(info($0)) })
        configuration.pin(info(id), at: index)
        return configuration.pinnedItems.map(\.bundleIdentifier)
    }

    @Test("Pinning at a position moves or inserts, and never duplicates")
    func resultingOrder() {
        #expect(order(["a", "b", "c"], pinning: "a", at: 2) == ["b", "c", "a"])
        #expect(order(["a", "b", "c"], pinning: "c", at: 0) == ["c", "a", "b"])
        #expect(order(["a", "b", "c"], pinning: "b", at: 1) == ["a", "b", "c"])
        #expect(order(["a", "b"], pinning: "new", at: 1) == ["a", "new", "b"])
        #expect(order(["a"], pinning: "new", at: 99) == ["a", "new"])
        #expect(order(["a"], pinning: "new", at: -1) == ["new", "a"])
    }

    @Test("A pinned Finder does not shift the positions of the rest")
    func finderIsNotCounted() {
        #expect(order(["a", finder, "b"], pinning: "b", at: 0) == [finder, "b", "a"])
        #expect(order(["a", "b"], pinning: finder, at: 1) == ["a", "b"])
    }
}

@Suite("Dropping files")
struct FileDropTests {
    private func file(_ path: String, on volume: String? = "main") -> FileLocation {
        FileLocation(path: path, volume: volume)
    }
    private let any: FileDropPermissions = [.copy, .move]
    private let folder = FileLocation(path: "/Users/me/Docs/", volume: "main")

    @Test("Files move within a volume and are copied across volumes, as in Finder")
    func movesOrCopies() {
        let into = folder.path
        #expect(FileDropRules.action(for: [file("/tmp/a")], into: folder, permitted: any)
            == .move(into: into))
        #expect(FileDropRules.action(for: [file("/x/a", on: "usb")], into: folder, permitted: any)
            == .copy(into: into))
        // Option, then Command.
        #expect(FileDropRules.action(for: [file("/tmp/a")], into: folder, permitted: .copy)
            == .copy(into: into))
        #expect(FileDropRules.action(for: [file("/x/a", on: "usb")], into: folder, permitted: .move)
            == .move(into: into))
        #expect(FileDropRules.action(for: [file("/tmp/a")], into: folder, permitted: []) == nil)
    }

    @Test("A mixed or unreadable selection is copied, which loses nothing")
    func doubtMeansCopy() {
        let mixed = [file("/tmp/a"), file("/x/b", on: "usb")]
        #expect(FileDropRules.action(for: mixed, into: folder, permitted: any)
            == .copy(into: folder.path))
        #expect(FileDropRules.action(for: [file("/tmp/a", on: nil)], into: folder, permitted: any)
            == .copy(into: folder.path))
    }

    @Test("A folder cannot go into itself, but its near-namesake can")
    func refusesSelf() {
        #expect(FileDropRules.action(for: [file("/Users/me/Docs")], into: folder, permitted: any) == nil)
        #expect(FileDropRules.action(for: [file("/Users/me")], into: folder, permitted: .copy) == nil)
        #expect(FileDropRules.action(for: [file("/Users/me/Doc")], into: folder, permitted: any) != nil)
        #expect(FileDropRules.action(for: [], into: folder, permitted: any) == nil)
    }

    @Test("Moving a file to where it already is does nothing; copying duplicates it")
    func inPlace() {
        let inside = [file("/Users/me/Docs/a")]
        #expect(FileDropRules.action(for: inside, into: folder, permitted: any) == nil)
        #expect(FileDropRules.action(for: inside, into: folder, permitted: .copy)
            == .copy(into: folder.path))
        #expect(FileDropRules.action(for: [file("/Users/me/Docs/s/a")], into: folder, permitted: any)
            == .move(into: folder.path))
    }

    @Test("A disk is copied rather than moved, and never trashed")
    func disks() {
        let disk = FileLocation(path: "/Volumes/USB", volume: "usb", isVolume: true)
        #expect(FileDropRules.action(for: [disk], into: folder, permitted: any)
            == .copy(into: folder.path))
        #expect(FileDropRules.action(for: [disk], into: folder, permitted: .move) == nil)
        #expect(FileDropRules.trashAction(for: [disk], permitted: any) == nil)
    }

    @Test("Trashing needs leave to move, and skips what is in the Trash already")
    func trashing() {
        #expect(FileDropRules.trashAction(for: [file("/tmp/a")], permitted: any) == .trash)
        #expect(FileDropRules.trashAction(for: [file("/tmp/a")], permitted: .copy) == nil)
        #expect(FileDropRules.trashAction(for: [], permitted: any) == nil)
        for path in ["/Users/me/.Trash/a", "/Volumes/USB/.Trashes/501/a"] {
            #expect(FileDropRules.trashAction(for: [file(path)], permitted: any) == nil)
        }
    }

    @Test("A taken name is numbered, before its extension")
    func names() {
        func name(_ name: String, taken: Set<String>) -> String {
            FileDropRules.availableName(for: name, isTaken: taken.contains)
        }
        #expect(name("a.txt", taken: []) == "a.txt")
        #expect(name("a.txt", taken: ["a.txt"]) == "a 2.txt")
        #expect(name("a.txt", taken: ["a.txt", "a 2.txt"]) == "a 3.txt")
        #expect(name("Folder", taken: ["Folder"]) == "Folder 2")
        #expect(name(".env", taken: [".env"]) == ".env 2")
    }
}
