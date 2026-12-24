import AppKit
import Testing
@testable import FruitDockUI
import FruitDockCore

/// The parts of auto-hide between the decision and the screen. The mouse, the
/// clock and the docks are stand-ins, so nothing here moves or is moved.
@MainActor
@Suite("Auto-hide")
struct AutoHideTests {

    final class Dock: AutoHidingDock {
        var autoHideGeometry: AutoHideGeometry
        var holds: Set<DockRevealHold> = []
        var isHeldRevealed: Bool { !holds.isEmpty }
        var onRevealHoldsChange: () -> Void = {}
        var autoHides = false
        var moves: [(revealed: Bool, duration: TimeInterval)] = []

        init(x: Double) {
            autoHideGeometry = AutoHideGeometry(
                display: ScreenRect(x: x, y: 0, width: 1000, height: 800), neighbours: [],
                edge: .bottom, dock: ScreenRect(x: x + 300, y: 4, width: 400, height: 60))
        }
        func keepRevealed(_ keeps: Bool, for hold: DockRevealHold) {
            if keeps { holds.insert(hold) } else { holds.remove(hold) }
            onRevealHoldsChange()
        }
        func setAutoHides(_ hides: Bool) { autoHides = hides }
        func setRevealed(_ revealed: Bool, duration: TimeInterval) {
            moves.append((revealed, duration))
        }
    }

    final class Mouse {
        var location = NSPoint(x: 500, y: 400)
        var isDown = false
        var time: TimeInterval = 0
        var reducesMotion = false
        var watcher: (@MainActor () -> Void)?

        @MainActor func move(_ x: Double, _ y: Double, at time: TimeInterval) {
            location = NSPoint(x: x, y: y)
            self.time = time
            watcher?()
        }
        @MainActor var environment: AutoHideController.Environment {
            var environment = AutoHideController.Environment()
            environment.pointer = { self.location }
            environment.isButtonDown = { self.isDown }
            environment.now = { self.time }
            environment.reducesMotion = { self.reducesMotion }
            environment.watchMouse = { handler in
                self.watcher = handler
                return { self.watcher = nil }
            }
            return environment
        }
    }

    // Long enough that no timer fires during a test; the clock is advanced and
    // the mouse nudged instead.
    let timing = AutoHideTiming(
        revealDelay: 100, sharedEdgeDelay: 100, hideDelay: 100, slideDuration: 0.5)
    let left = DisplayID(1), right = DisplayID(2)

    @Test("The mouse is watched only while auto-hide is on and a dock exists")
    func watchesOnlyWhenNeeded() {
        let mouse = Mouse()
        let controller = AutoHideController(environment: mouse.environment)
        #expect(mouse.watcher == nil)

        controller.setTiming(timing)
        #expect(mouse.watcher == nil)
        controller.attach(Dock(x: 0), to: left)
        #expect(mouse.watcher != nil)
        controller.detach(left)
        #expect(mouse.watcher == nil)

        controller.attach(Dock(x: 0), to: left)
        controller.setTiming(nil)
        #expect(mouse.watcher == nil)
    }

    @Test("With auto-hide off a dock is left alone")
    func offDoesNothing() {
        let controller = AutoHideController(environment: Mouse().environment)
        let dock = Dock(x: 0)
        controller.attach(dock, to: left)
        #expect(!dock.autoHides)
        #expect(dock.moves.isEmpty)
    }

    @Test("Each display's dock comes and goes by itself")
    func docksAreIndependent() {
        let mouse = Mouse()
        let controller = AutoHideController(environment: mouse.environment)
        let docks = [Dock(x: 0), Dock(x: 1000)]
        controller.setTiming(timing)
        controller.attach(docks[0], to: left)
        controller.attach(docks[1], to: right)
        // New docks begin hidden, without sliding.
        for dock in docks {
            #expect(dock.moves.map(\.revealed) == [false])
            #expect(dock.moves.map(\.duration) == [0])
        }

        mouse.move(1500, 1, at: 1)
        mouse.move(1500, 1, at: 101)
        #expect(docks[0].moves.count == 1)
        #expect(docks[1].moves.map(\.revealed) == [false, true])
        #expect(docks[1].moves.last?.duration == 0.5)
    }

    @Test("Under Reduce Motion the dock does not slide")
    func reduceMotion() {
        let mouse = Mouse()
        mouse.reducesMotion = true
        let controller = AutoHideController(environment: mouse.environment)
        let dock = Dock(x: 0)
        controller.setTiming(timing)
        controller.attach(dock, to: left)
        mouse.move(500, 1, at: 1)
        mouse.move(500, 1, at: 101)
        #expect(dock.moves.map(\.revealed) == [false, true])
        #expect(dock.moves.last?.duration == 0)
    }

    @Test("Switching off brings a hidden dock back")
    func switchingOffReveals() {
        let controller = AutoHideController(environment: Mouse().environment)
        let dock = Dock(x: 0)
        controller.setTiming(timing)
        controller.attach(dock, to: left)
        controller.setTiming(nil)
        #expect(dock.moves.last?.revealed == true)
        #expect(!dock.autoHides)
    }

    @Test("A dock rebuilt while shown stays shown")
    func rebuildKeepsState() {
        let mouse = Mouse()
        let controller = AutoHideController(environment: mouse.environment)
        controller.attach(Dock(x: 0), to: left)
        controller.setTiming(timing)

        mouse.move(500, 30, at: 1)
        let replacement = Dock(x: 0)
        controller.attach(replacement, to: left)
        #expect(replacement.autoHides)
        #expect(replacement.moves.isEmpty)
    }

    @Test("A wait that runs out acts without the mouse moving again")
    func waitFires() async throws {
        let mouse = Mouse()
        var environment = mouse.environment
        environment.now = { ProcessInfo.processInfo.systemUptime }
        let controller = AutoHideController(environment: environment)
        let dock = Dock(x: 0)
        controller.setTiming(AutoHideTiming(
            revealDelay: 0.02, sharedEdgeDelay: 0.02, hideDelay: 0.02, slideDuration: 0))
        controller.attach(dock, to: left)

        mouse.move(500, 1, at: 0)
        #expect(dock.moves.count == 1)
        for _ in 0..<100 where dock.moves.count < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(dock.moves.map(\.revealed) == [false, true])
    }

    @Test("A menu opened over the dock keeps it; one opened elsewhere does not")
    func menusHold() {
        let mouse = Mouse()
        let controller = AutoHideController(environment: mouse.environment)
        let dock = Dock(x: 0)
        controller.attach(dock, to: left)
        controller.setTiming(timing)
        func post(_ name: Notification.Name) {
            NotificationCenter.default.post(name: name, object: nil)
        }

        mouse.move(500, 30, at: 1)
        post(NSMenu.didBeginTrackingNotification)
        mouse.move(500, 400, at: 2)
        mouse.move(500, 400, at: 500)
        #expect(dock.moves.isEmpty)

        // Closing it starts the wait, with no movement of the mouse.
        post(NSMenu.didEndTrackingNotification)
        #expect(!dock.isHeldRevealed)
        post(NSMenu.didBeginTrackingNotification)
        #expect(!dock.isHeldRevealed)
        mouse.move(500, 400, at: 600)
        #expect(dock.moves.map(\.revealed) == [false])
        post(NSMenu.didEndTrackingNotification)
    }

    // MARK: - Sliding

    /// Records being ordered in and out rather than appearing.
    final class Window: NSWindow {
        var isShown = true
        override func orderFrontRegardless() { isShown = true }
        override func orderOut(_ sender: Any?) { isShown = false }
    }

    func slider(_ edge: DockEdge) -> (window: Window, view: SlidingContentView) {
        let window = Window(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = SlidingContentView(edge: edge)
        window.contentView = view
        view.edgeInset = 4
        view.travel = 104
        return (window, view)
    }

    /// Runs the main loop here rather than sleeping, or the other tests sharing
    /// it can use up the whole slide before its first step.
    func run(for duration: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
    }

    @Test("A hidden dock is out of its window, and the window off screen",
          arguments: DockEdge.allCases)
    func hiddenIsGone(edge: DockEdge) {
        let (window, view) = slider(edge)
        let resting = view.content.frame
        #expect(resting == view.restingContentFrame)
        #expect(edge.isVertical ? resting.width == 296 : resting.height == 196)

        view.setRevealed(false, duration: 0)
        #expect(!window.isShown)
        // Towards its own edge, leaving only the empty room behind.
        let moved = NSPoint(
            x: view.content.frame.minX - resting.minX, y: view.content.frame.minY - resting.minY)
        let expected = switch edge {
        case .bottom: NSPoint(x: 0, y: -104)
        case .top: NSPoint(x: 0, y: 104)
        case .left: NSPoint(x: -104, y: 0)
        case .right: NSPoint(x: 104, y: 0)
        }
        #expect(moved == expected)
        // The window itself never moves, so nothing reaches the next display.
        #expect(window.frame.origin == .zero)

        view.setRevealed(true, duration: 0)
        #expect(window.isShown)
        #expect(view.content.frame == resting)
    }

    @Test("A slide passes through the middle and then takes the window away")
    func slideAnimates() async throws {
        let (window, view) = slider(.bottom)
        var fractions: [CGFloat] = []
        view.onSlide = { fractions.append(view.hiddenFraction) }

        view.setRevealed(false, duration: 0.15)
        #expect(window.isShown)
        run(for: 0.4)
        // The animation's end is reported on the main queue, which only runs
        // once this test lets go of it.
        for _ in 0..<100 where window.isShown { try await Task.sleep(for: .milliseconds(20)) }

        #expect(!window.isShown)
        #expect(view.hiddenFraction == 1)
        #expect(fractions.contains { $0 > 0 && $0 < 1 })
    }

    @Test("A dock called back while leaving stays on screen")
    func interruptedSlide() async throws {
        let (window, view) = slider(.bottom)
        view.setRevealed(false, duration: 0.15)
        run(for: 0.05)
        #expect(view.hiddenFraction > 0 && view.hiddenFraction < 1)
        view.setRevealed(true, duration: 0.05)
        run(for: 0.4)
        try await Task.sleep(for: .milliseconds(200))
        #expect(window.isShown)
        #expect(view.hiddenFraction == 0)
    }

    // MARK: - The real panel, kept transparent throughout

    @Test("The panel reaches the display's edge and its dock stays put",
          .enabled(if: !NSScreen.screens.isEmpty), arguments: DockEdge.allCases)
    func panelGeometry(edge: DockEdge) throws {
        let screen = try #require(NSScreen.screens.first)
        let id = try #require(SystemDisplayProvider.displayID(for: screen))
        let panel = DockPanel(
            display: DisplayInfo(id: id, name: "Test"), screen: screen,
            configuration: DockConfiguration(edge: edge))
        defer { panel.close() }
        panel.setAutoHides(true)
        panel.setRevealed(false, duration: 0)
        #expect(!panel.isVisible)

        panel.update(elements: DockRenderingTests.elements)
        panel.contentView?.layoutSubtreeIfNeeded()
        #expect(!panel.isVisible)

        let area = NSRect(DockLayout.autoHideArea(
            frame: ScreenRect(screen.frame), visibleFrame: ScreenRect(screen.visibleFrame),
            edge: edge))
        switch edge {
        case .bottom: #expect(panel.frame.minY == area.minY)
        case .top: #expect(panel.frame.maxY == area.maxY)
        case .left: #expect(panel.frame.minX == area.minX)
        case .right: #expect(panel.frame.maxX == area.maxX)
        }

        // The same place whether read from the layout or from the settings.
        let hidden = panel.autoHideGeometry.dock
        panel.setRevealed(true, duration: 0)
        let shown = panel.autoHideGeometry.dock
        for (a, b) in [
            (hidden.minX, shown.minX), (hidden.minY, shown.minY),
            (hidden.maxX, shown.maxX), (hidden.maxY, shown.maxY),
        ] {
            #expect(abs(a - b) <= 1)
        }
    }

    @Test("The presenter hands its docks to auto-hide, and takes them back",
          .enabled(if: !NSScreen.screens.isEmpty))
    func presenterWiring() throws {
        let screen = try #require(NSScreen.screens.first)
        let id = try #require(SystemDisplayProvider.displayID(for: screen))
        let presenter = PanelPresenter()
        // Before presenting, so the panel is off screen from the start.
        presenter.setAutoHide(timing)
        #expect(!presenter.autoHide.isWatching)

        presenter.present(on: DisplayInfo(id: id, name: "Test"), configuration: .default)
        #expect(presenter.autoHide.isWatching)
        presenter.dismiss(id)
        #expect(!presenter.autoHide.isWatching)

        presenter.present(on: DisplayInfo(id: id, name: "Test"), configuration: .default)
        presenter.dismissAll()
        #expect(!presenter.autoHide.isWatching)
    }

    @Test("A dock taken off screen forgets what was hovered")
    func hidingEndsHover() throws {
        let dock = DockRenderingTests().dock(.bottom)
        var label: String?
        dock.bar.onHover = { label = $0?.0 }
        let tile = try #require(dock.tiles.first)
        tile.mouseEntered(with: try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: dock.window.windowNumber, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil)))
        #expect(label == "App 0")

        dock.bar.endHover()
        #expect(label == nil)
    }

    @Test("Holding the panel reports each change once")
    func panelHolds() throws {
        let screen = try #require(NSScreen.screens.first)
        let id = try #require(SystemDisplayProvider.displayID(for: screen))
        let panel = DockPanel(
            display: DisplayInfo(id: id, name: "Test"), screen: screen, configuration: .default)
        defer { panel.close() }
        var changes = 0
        panel.onRevealHoldsChange = { changes += 1 }

        panel.keepRevealed(true, for: .stack)
        panel.keepRevealed(true, for: .stack)
        panel.keepRevealed(true, for: .menu)
        panel.keepRevealed(false, for: .stack)
        #expect(panel.isHeldRevealed)
        panel.keepRevealed(false, for: .menu)
        #expect(!panel.isHeldRevealed)
        #expect(changes == 4)
    }
}
