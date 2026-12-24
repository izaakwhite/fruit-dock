import AppKit
import Testing
@testable import FruitDockUI
import FruitDockCore

/// Drags driven through the same calls AppKit's callbacks make, in a window
/// that is never shown. No real dragging session is started.
@MainActor
@Suite("Dragging on a laid-out dock")
struct DockDragTests {

    final class DragHandler: DockDragHandling {
        var depth = 0
        var log: [String] = []
        var answer: FileDropAction?
        var questions = 0

        func beginDrag() { depth += 1 }
        func endDrag() { depth -= 1 }
        func pin(_ application: ApplicationInfo, at index: Int) {
            log.append("pin \(application.name) at \(index)")
        }
        func unpin(_ application: ApplicationInfo) { log.append("unpin \(application.name)") }
        func action(
            for files: [String], on element: DockElement, permitted: FileDropPermissions
        ) -> FileDropAction? {
            questions += 1
            return answer
        }
        func perform(_ action: FileDropAction, with files: [String], on displayID: DisplayID?) {
            log.append("perform \(files)")
        }
    }

    private let handler = DragHandler()

    private func dock(_ edge: DockEdge = .bottom, maximum: CGFloat = 1) -> DockRenderingTests.Dock {
        let dock = DockRenderingTests().dock(edge, maximum: maximum)
        dock.bar.dragging.handler = handler
        return dock
    }

    private func centre(_ dock: DockRenderingTests.Dock, _ index: Int) -> NSPoint {
        let frame = dock.frame(dock.tiles[index])
        return NSPoint(x: frame.midX, y: frame.midY)
    }

    private func pickUp(_ dock: DockRenderingTests.Dock, _ index: Int) {
        #expect(dock.bar.dragging.pickUp(at: index, from: centre(dock, index)))
    }

    private func move(_ dock: DockRenderingTests.Dock, to point: NSPoint) {
        dock.bar.dragging.move(to: dock.window.convertPoint(toScreen: point))
    }

    /// Straight away from the screen edge, from the middle of the dock.
    private func away(_ dock: DockRenderingTests.Dock, _ edge: DockEdge, by distance: CGFloat) -> NSPoint {
        let area = dock.bar.backgroundGuide.frame
        return switch edge {
        case .bottom: NSPoint(x: area.midX, y: area.maxY + distance)
        case .top: NSPoint(x: area.midX, y: area.minY - distance)
        case .left: NSPoint(x: area.maxX + distance, y: area.midY)
        case .right: NSPoint(x: area.minX - distance, y: area.midY)
        }
    }

    @Test("Tiles make room under the pointer as an app is dragged along", arguments: DockEdge.allCases)
    func reorders(edge: DockEdge) {
        let dock = dock(edge)
        let resting = dock.tiles.map(dock.frame)
        let target = centre(dock, 3)

        pickUp(dock, 1)
        #expect(handler.depth == 1)
        move(dock, to: target)

        // Everything between shifts one place back, and the gap is at 3.
        let visible = dock.tiles.filter { !$0.isHidden }
        let moved = visible.map(dock.frame)
        #expect(moved.count == resting.count)
        for (now, before) in zip(moved, resting) { #expect(now == before) }
        let names = visible.prefix(5).map { $0.accessibilityLabel() ?? "" }
        #expect(names == ["App 0", "App 2", "App 3", "", "App 4"])

        dock.bar.dragging.finish(isCancelled: false)
        #expect(handler.log == ["pin App 1 at 3"])
        #expect(handler.depth == 0)
        #expect(dock.tiles.map(dock.frame) == resting)
    }

    @Test("Dragged well away it is labelled for removal; nearer, it goes back",
          arguments: DockEdge.allCases)
    func removes(edge: DockEdge) {
        let dock = dock(edge)
        let resting = dock.bar.backgroundGuide.frame.size
        var label: NSRect?
        dock.bar.dragging.onRemovable = { label = $0 }
        let near = away(dock, edge, by: 60)
        let far = away(dock, edge, by: 150)

        pickUp(dock, 1)
        move(dock, to: far)
        #expect(label != nil)
        #expect(dock.bar.backgroundGuide.frame.size != resting)
        move(dock, to: near)
        #expect(label == nil)
        #expect(dock.bar.backgroundGuide.frame.size == resting)
        dock.bar.dragging.finish(isCancelled: false)
        #expect(handler.log.isEmpty)

        pickUp(dock, 1)
        move(dock, to: far)
        dock.bar.dragging.finish(isCancelled: false)
        #expect(handler.log == ["unpin App 1"])
        #expect(label == nil)
    }

    @Test("Escape puts everything back, wherever the icon was")
    func escape() {
        let dock = dock()
        let resting = dock.tiles.map(dock.frame)
        for point in [centre(dock, 3), away(dock, .bottom, by: 300)] {
            pickUp(dock, 1)
            move(dock, to: point)
            dock.bar.dragging.finish(isCancelled: true)
        }
        #expect(handler.log.isEmpty)
        #expect(handler.depth == 0)
        #expect(dock.tiles.map(dock.frame) == resting)
    }

    @Test("An auto-hiding dock stays for as long as something is dragged from or over it")
    func dragKeepsDockRevealed() throws {
        let screen = try #require(NSScreen.screens.first)
        let id = try #require(SystemDisplayProvider.displayID(for: screen))
        let panel = DockPanel(
            display: DisplayInfo(id: id, name: "Test"), screen: screen, configuration: .default)
        defer { panel.close() }
        let bar = try #require(
            panel.contentView?.subviews.flatMap(\.subviews)
                .compactMap { $0 as? DockBarView }.first)

        bar.dragging.beginVisit(files: ["/tmp/a"], application: nil)
        #expect(panel.isHeldRevealed)
        bar.dragging.exit()
        #expect(!panel.isHeldRevealed)
    }

    @Test("A dock closed mid-drag lets go of the others")
    func closing() {
        let dock = dock()
        pickUp(dock, 1)
        move(dock, to: away(dock, .bottom, by: 300))
        dock.bar.removeFromSuperview()
        dock.window.contentView = nil
        #expect(handler.depth == 0)
        #expect(handler.log.isEmpty)
        // The session outlives the dock and still reports its end.
        dock.bar.dragging.finish(isCancelled: false)
        #expect(handler.depth == 0 && handler.log.isEmpty)
    }

    @Test("Magnified tiles settle when a drag starts, and work again after")
    func magnification() {
        let dock = dock(maximum: 2)
        let resting = dock.tiles.map(dock.frame)
        dock.move(to: centre(dock, 1))
        #expect(dock.tiles.map(dock.frame) != resting)

        pickUp(dock, 1)
        dock.bar.dragging.finish(isCancelled: true)
        #expect(dock.tiles.map(dock.frame) == resting)
        dock.move(to: centre(dock, 1))
        #expect(dock.tiles.map(dock.frame) != resting)
    }

    // MARK: - Clicks

    private func event(
        _ type: NSEvent.EventType, _ dock: DockRenderingTests.Dock, at point: NSPoint
    ) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: dock.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @Test("A click that drifts is still a click, and a drag is not one")
    func clickOrDrag() throws {
        let dock = dock()
        let actions = DockRenderingTests.Handler()
        dock.bar.actionHandler = actions
        var sessions = 0
        dock.bar.dragging.startSession = { _, _ in sessions += 1 }

        let tile = dock.tiles[1]
        let start = centre(dock, 1)
        let drift = NSPoint(x: start.x + 3, y: start.y)
        let far = NSPoint(x: start.x + 12, y: start.y)

        tile.mouseDown(with: try event(.leftMouseDown, dock, at: start))
        tile.mouseDragged(with: try event(.leftMouseDragged, dock, at: drift))
        tile.mouseUp(with: try event(.leftMouseUp, dock, at: drift))
        #expect(actions.activated == ["App 1"])
        #expect(sessions == 0)

        tile.mouseDown(with: try event(.leftMouseDown, dock, at: start))
        tile.mouseDragged(with: try event(.leftMouseDragged, dock, at: far))
        tile.mouseDragged(with: try event(.leftMouseDragged, dock, at: far))
        tile.mouseUp(with: try event(.leftMouseUp, dock, at: far))
        #expect(actions.activated == ["App 1"])
        #expect(sessions == 1)
        #expect(handler.depth == 1)
    }

    // MARK: - From outside

    private let newApp = ApplicationInfo(bundleIdentifier: "new", name: "New", path: "/New.app")

    @Test("An app from Finder opens a gap that fits in the window", arguments: DockEdge.allCases)
    func pinsFromFinder(edge: DockEdge) {
        let dock = dock(edge)
        dock.bar.dragging.beginVisit(files: ["/New.app"], application: newApp)
        dock.bar.dragging.updateVisit(at: centre(dock, 2), permitted: [.copy, .move])

        #expect(dock.tiles.count == DockRenderingTests.elements.count + 1)
        let window = dock.bar.bounds.insetBy(dx: -0.5, dy: -0.5)
        #expect(window.contains(dock.bar.backgroundGuide.frame))

        #expect(dock.bar.dragging.drop())
        #expect(handler.log.count == 1)
        #expect(handler.log.first?.hasPrefix("pin New at") == true)
        #expect(handler.depth == 0)
        #expect(dock.tiles.count == DockRenderingTests.elements.count)
    }

    @Test("A tile is named only while it would take the files")
    func highlightsTarget() {
        let dock = dock()
        var label: String?
        dock.bar.onHover = { label = $0?.0 }
        dock.bar.dragging.beginVisit(files: ["/a.txt"], application: nil)
        let trash = centre(dock, dock.tiles.count - 1)

        dock.bar.dragging.updateVisit(at: trash, permitted: .copy)
        #expect(label == nil)
        #expect(!dock.bar.dragging.drop())

        handler.answer = .trash
        dock.bar.dragging.beginVisit(files: ["/a.txt"], application: nil)
        for _ in 0..<5 { dock.bar.dragging.updateVisit(at: trash, permitted: .move) }
        #expect(label?.hasPrefix("Trash") == true)
        // Once per tile, not once per movement.
        #expect(handler.questions == 2)
        #expect(dock.bar.dragging.drop())
        #expect(label == nil)
        #expect(handler.log == [#"perform ["/a.txt"]"#])
        #expect(handler.depth == 0)
    }

    @Test("A drag that leaves changes nothing")
    func leaving() {
        let dock = dock()
        let resting = dock.tiles.map(dock.frame)
        dock.bar.dragging.beginVisit(files: ["/New.app"], application: newApp)
        dock.bar.dragging.updateVisit(at: centre(dock, 2), permitted: .copy)
        dock.bar.dragging.exit()
        dock.bar.dragging.exit()
        #expect(handler.depth == 0 && handler.log.isEmpty)
        #expect(dock.tiles.map(dock.frame) == resting)
    }

    /// What AppKit hands a view, with a pasteboard of its own.
    final class Info: NSObject, NSDraggingInfo {
        let draggingPasteboard = NSPasteboard.withUniqueName()
        var draggingSourceOperationMask: NSDragOperation = []
        var draggingLocation: NSPoint = .zero
        var draggingSource: Any?
        var draggingDestinationWindow: NSWindow? { nil }
        var draggedImageLocation: NSPoint { draggingLocation }
        nonisolated var draggedImage: NSImage? { nil }
        var draggingSequenceNumber: Int { 0 }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 0
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func enumerateDraggingItems(
            options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
        func resetSpringLoading() {}
    }

    @Test("Files dragged in from another app reach the tile, and say what will happen")
    func filesThroughAppKit() {
        let dock = dock()
        let info = Info()
        defer { info.draggingPasteboard.releaseGlobally() }
        info.draggingPasteboard.writeObjects([NSURL(fileURLWithPath: "/tmp/a.txt")])
        info.draggingLocation = centre(dock, 2)

        handler.answer = .copy(into: "/f")
        info.draggingSourceOperationMask = .every
        #expect(dock.bar.draggingEntered(info) == .copy)

        // Command: AppKit narrows the offer, and the answer is asked for again.
        handler.answer = .move(into: "/f")
        info.draggingSourceOperationMask = .generic
        #expect(dock.bar.draggingUpdated(info) == .generic)
        #expect(handler.questions == 2)

        #expect(dock.bar.performDragOperation(info))
        dock.bar.draggingEnded(info)
        #expect(handler.log == [#"perform ["/tmp/a.txt"]"#])
        #expect(handler.depth == 0)
    }

    @Test("An app can be dropped on another display's dock, and is not removed for leaving its own")
    func betweenDocks() {
        let first = dock(), second = dock()
        let info = Info()
        defer { info.draggingPasteboard.releaseGlobally() }
        info.draggingSource = first.bar.dragging
        info.draggingSourceOperationMask = .move
        info.draggingLocation = centre(second, 4)

        var label: NSRect?
        first.bar.dragging.onRemovable = { label = $0 }
        pickUp(first, 1)
        #expect(second.bar.draggingEntered(info) == .move)
        #expect(handler.depth == 2)
        move(first, to: NSPoint(x: 0, y: 2000))
        #expect(label == nil)

        #expect(second.bar.performDragOperation(info))
        second.bar.draggingEnded(info)
        first.bar.dragging.finish(isCancelled: false)
        #expect(handler.log == ["pin App 1 at 4"])
        #expect(handler.depth == 0)
    }

    // MARK: - Files

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("fruit-dock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    private func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    private func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    @Test("Moving and copying keep both files when a name is taken")
    func keepsBoth() async throws {
        try await withFolder { root in
            let target = root.appendingPathComponent("target")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let source = root.appendingPathComponent("a.txt")
            try write("new", to: source)
            try write("old", to: target.appendingPathComponent("a.txt"))
            // A link to nowhere takes its name too.
            try FileManager.default.createSymbolicLink(
                atPath: target.appendingPathComponent("a 2.txt").path, withDestinationPath: "/nowhere")

            var failures: [String] = []
            let operations = FileOperations(
                moveToTrash: { _ in }, reportFailure: { failures.append($1); _ = $0 })
            await withCheckedContinuation { done in
                operations.transfer(
                    [source.path], into: target.path, copying: true) { done.resume() }
            }
            #expect(try read(source) == "new")
            await withCheckedContinuation { done in
                operations.transfer(
                    [source.path], into: target.path, copying: false) { done.resume() }
            }

            #expect(!FileManager.default.fileExists(atPath: source.path))
            #expect(try read(target.appendingPathComponent("a.txt")) == "old")
            #expect(try read(target.appendingPathComponent("a 3.txt")) == "new")
            #expect(try read(target.appendingPathComponent("a 4.txt")) == "new")
            #expect(failures.isEmpty)
        }
    }

    @Test("One file failing is reported and does not stop the rest")
    func reportsFailure() async throws {
        try await withFolder { root in
            let file = root.appendingPathComponent("b.txt")
            try write("b", to: file)
            let target = root.appendingPathComponent("target")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

            let failure: String = await withCheckedContinuation { done in
                FileOperations(moveToTrash: { _ in }, reportFailure: { done.resume(returning: $1); _ = $0 })
                    .transfer(
                        [root.appendingPathComponent("gone").path, file.path],
                        into: target.path, copying: false) {}
            }
            #expect(failure.hasPrefix("gone:"))
            #expect(try read(target.appendingPathComponent("b.txt")) == "b")
        }
    }

    @Test("A file's location resolves the folders on the way but not a link itself")
    func locations() async throws {
        try await withFolder { root in
            let link = root.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr")
            let operations = FileOperations(moveToTrash: { _ in }, reportFailure: { _, _ in })

            #expect(operations.location(of: link.path).path.hasSuffix("/link"))
            #expect(operations.location(of: root.path).volume != nil)
            #expect(operations.location(of: "/").isVolume)
        }
    }

    @Test("TextEdit takes a text file and Launch Services says so; a disk image it does not")
    func canOpen() async throws {
        try await withFolder { root in
            let text = root.appendingPathComponent("a.txt"), image = root.appendingPathComponent("a.dmg")
            try write("a", to: text)
            try write("a", to: image)
            let provider = SystemApplicationProvider(accessibility: AccessibilityPermission())
            let textEdit = ApplicationInfo(
                bundleIdentifier: "com.apple.TextEdit", name: "TextEdit",
                path: "/System/Applications/TextEdit.app")
            #expect(provider.canOpen([text.path], with: textEdit))
            #expect(!provider.canOpen([image.path], with: textEdit))
            #expect(!provider.canOpen([text.path, image.path], with: textEdit))
        }
    }

    @Test("Only a lone application is offered a place on the dock")
    func recognisesApplications() {
        let app = "/System/Applications/TextEdit.app"
        #expect(DockDragController.application(from: [app])?.bundleIdentifier == "com.apple.TextEdit")
        #expect(DockDragController.application(from: [app, app]) == nil)
        #expect(DockDragController.application(from: ["/etc/hosts"]) == nil)
    }
}
