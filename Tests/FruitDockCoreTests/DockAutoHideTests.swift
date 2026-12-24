import Testing
@testable import FruitDockCore

@Suite("Dock auto-hide")
struct DockAutoHideTests {

    private let timing = AutoHideTiming(
        revealDelay: 0.2, sharedEdgeDelay: 0.5, hideDelay: 0.1, slideDuration: 0.5)

    /// One display's dock, driven through time by hand.
    private struct Subject {
        var hide: DockAutoHide
        var geometry: AutoHideGeometry
        let timing: AutoHideTiming

        mutating func at(
            _ time: Double, _ x: Double, _ y: Double, down: Bool = false, held: Bool = false
        ) -> DockAutoHide.Decision {
            hide.update(
                .init(
                    pointer: ScreenPoint(x: x, y: y), isButtonDown: down, isHeld: held, time: time),
                geometry: geometry, timing: timing)
        }
    }

    private static let display = ScreenRect(x: 0, y: 0, width: 1000, height: 800)

    /// A dock 400 long and 60 deep, 4 from its edge.
    private static func geometry(
        _ edge: DockEdge = .bottom, on display: ScreenRect = display,
        neighbours: [ScreenRect] = []
    ) -> AutoHideGeometry {
        AutoHideGeometry(
            display: display, neighbours: neighbours, edge: edge,
            dock: DockLayout.frame(
                for: edge.isVertical
                    ? ScreenSize(width: 60, height: 400) : ScreenSize(width: 400, height: 60),
                edge: edge, in: display, margin: 4))
    }

    private func subject(
        revealed: Bool, _ geometry: AutoHideGeometry = geometry()
    ) -> Subject {
        Subject(hide: DockAutoHide(isRevealed: revealed), geometry: geometry, timing: timing)
    }

    /// Where a real pointer pushed against `edge` is reported, and a point well
    /// inside. Cocoa counts rows from one, so the bottom row is `minY + 1` and
    /// the top row is `maxY`.
    private func pushed(against edge: DockEdge, of display: ScreenRect) -> ScreenPoint {
        switch edge {
        case .bottom: ScreenPoint(x: display.midX, y: display.minY + 1)
        case .top: ScreenPoint(x: display.midX, y: display.maxY)
        case .left: ScreenPoint(x: display.minX, y: display.midY)
        case .right: ScreenPoint(x: display.maxX - 1, y: display.midY)
        }
    }

    // MARK: - Appearing

    @Test("The dock appears once the pointer has rested at the edge")
    func revealsAfterDelay() {
        var subject = subject(revealed: false)

        #expect(subject.at(0, 500, 400) == .none)
        #expect(subject.at(1, 500, 1) == .wait(until: 1.2))
        // Moving along the edge is still resting at it.
        #expect(subject.at(1.1, 700, 1) == .wait(until: 1.2))
        #expect(subject.at(1.2, 700, 1) == .show)
        #expect(subject.at(1.3, 700, 1) == .none)
    }

    @Test("Touching the edge and leaving does nothing, and the wait starts afresh")
    func briefTouchIsIgnored() {
        var subject = subject(revealed: false)
        #expect(subject.at(0, 500, 1) == .wait(until: 0.2))
        #expect(subject.at(0.1, 500, 50) == .none)
        #expect(subject.at(5, 500, 1) == .wait(until: 5.2))
    }

    @Test("With no delay the dock appears at once")
    func zeroDelay() {
        var immediate = timing
        immediate.revealDelay = 0
        var hide = DockAutoHide(isRevealed: false)
        #expect(hide.update(
            .init(pointer: ScreenPoint(x: 5, y: 1), isButtonDown: false, isHeld: false, time: 0),
            geometry: Self.geometry(), timing: immediate) == .show)
    }

    @Test("Passing over where a hidden dock would be does not bring it out")
    func hiddenDockAreaIsInert() {
        var subject = subject(revealed: false)
        #expect(subject.at(0, 500, 30) == .none)
        #expect(subject.at(9, 500, 30) == .none)
    }

    @Test("Something holding the dock keeps it but does not summon it")
    func holdDoesNotReveal() {
        var subject = subject(revealed: false)
        #expect(subject.at(0, 500, 400, held: true) == .none)
    }

    @Test("A file can be carried to a hidden dock")
    func dragReveals() {
        var subject = subject(revealed: false)
        #expect(subject.at(0, 500, 1, down: true) == .wait(until: 0.2))
        #expect(subject.at(0.2, 500, 1, down: true) == .show)
        // Carried on past it, rather than dropped.
        #expect(subject.at(1, 500, 30, down: true) == .none)
        #expect(subject.at(2, 500, 400, down: true) == .wait(until: 2.1))
        #expect(subject.at(2.1, 500, 400, down: true) == .hide)
    }

    // MARK: - Leaving

    @Test("The dock hides after the pointer leaves it")
    func hidesAfterLeaving() {
        var subject = subject(revealed: true)
        #expect(subject.at(0, 500, 30) == .none)
        #expect(subject.at(1, 500, 200) == .wait(until: 1.1))
        #expect(subject.at(1.1, 500, 200) == .hide)
        #expect(subject.at(1.2, 500, 200) == .none)
    }

    @Test("Coming back in time keeps the dock")
    func returningCancelsHide() {
        var subject = subject(revealed: true)
        #expect(subject.at(0, 500, 200) == .wait(until: 0.1))
        #expect(subject.at(0.05, 500, 30) == .none)
        #expect(subject.at(9, 500, 30) == .none)
    }

    @Test("The edge and the gap beside it count as the dock")
    func edgeAndGapKeepDock() {
        var subject = subject(revealed: true)
        // Far along the edge, where the pointer that summoned it may be.
        #expect(subject.at(0, 2, 1) == .none)
        // Between the dock and the edge.
        #expect(subject.at(1, 500, 3) == .none)
        // Off the end of the dock and off the edge is away.
        #expect(subject.at(2, 2, 30) == .wait(until: 2.1))
    }

    @Test("A menu, label or stack keeps the dock until it closes")
    func holdKeepsDock() {
        var subject = subject(revealed: true)
        #expect(subject.at(0, 500, 400, held: true) == .none)
        #expect(subject.at(60, 500, 400, held: true) == .none)
        // From then, not from when the pointer left.
        #expect(subject.at(61, 500, 400) == .wait(until: 61.1))
    }

    @Test("A press begun on the dock keeps it wherever it is dragged")
    func pressKeepsDock() {
        var subject = subject(revealed: true)
        #expect(subject.at(0, 500, 30) == .none)
        #expect(subject.at(1, 500, 30, down: true) == .none)
        #expect(subject.at(2, 500, 400, down: true) == .none)
        #expect(subject.at(3, 500, 400) == .wait(until: 3.1))
    }

    // MARK: - Displays

    @Test("Every edge works on displays with any origin", arguments: DockEdge.allCases)
    func everyEdgeAndOrigin(edge: DockEdge) {
        for (x, y) in [(0, 0), (-1920, -300), (1512, 200), (-200, 982), (100, -1080)] {
            let display = ScreenRect(
                x: Double(x), y: Double(y), width: 1920, height: 1080)
            var subject = subject(revealed: false, Self.geometry(edge, on: display))
            let point = pushed(against: edge, of: display)
            let dock = subject.geometry.dock.centre

            #expect(subject.at(0, display.midX, display.midY) == .none)
            #expect(subject.at(1, point.x, point.y) == .wait(until: 1.2))
            #expect(subject.at(1.2, point.x, point.y) == .show)
            #expect(subject.at(2, dock.x, dock.y) == .none)
            #expect(subject.at(3, display.midX, display.midY) == .wait(until: 3.1))
        }
    }

    @Test("The other three edges do nothing", arguments: DockEdge.allCases)
    func otherEdgesAreInert(edge: DockEdge) {
        for other in DockEdge.allCases where other != edge {
            var subject = subject(revealed: false, Self.geometry(edge))
            let point = pushed(against: other, of: Self.display)
            #expect(subject.at(0, point.x, point.y) == .none)
        }
    }

    @Test("Of two stacked displays, only the one the pointer is on responds")
    func stackedDisplaysAreIndependent() {
        let lower = Self.display
        let upper = ScreenRect(x: 0, y: 800, width: 1000, height: 800)
        let above = Self.geometry(.bottom, on: upper, neighbours: [lower])
        let below = Self.geometry(.top, on: lower, neighbours: [upper])

        // The lower display's top row, which `ScreenRect.contains` would call
        // the upper one's.
        let topRow = ScreenPoint(x: 500, y: 800)
        #expect(below.edgeContact(at: topRow) == .shared)
        #expect(above.edgeContact(at: topRow) == nil)
        #expect(!above.keepsRevealed(at: topRow))

        let bottomRow = ScreenPoint(x: 500, y: 801)
        #expect(above.edgeContact(at: bottomRow) == .shared)
        #expect(below.edgeContact(at: bottomRow) == nil)
    }

    @Test("Crossing a shared edge does not bring the dock out; stopping there does",
          arguments: DockEdge.allCases)
    func sharedEdge(edge: DockEdge) {
        let display = Self.display
        let neighbour = switch edge {
        case .bottom: ScreenRect(x: 0, y: -800, width: 1000, height: 800)
        case .top: ScreenRect(x: 0, y: 800, width: 1000, height: 800)
        case .left: ScreenRect(x: -1000, y: 0, width: 1000, height: 800)
        case .right: ScreenRect(x: 1000, y: 0, width: 1000, height: 800)
        }
        var subject = subject(
            revealed: false, Self.geometry(edge, on: display, neighbours: [neighbour]))
        let point = pushed(against: edge, of: display)

        #expect(subject.at(0, point.x, point.y) == .wait(until: 0.5))
        #expect(subject.at(0.1, neighbour.midX, neighbour.midY) == .none)

        #expect(subject.at(1, point.x, point.y) == .wait(until: 1.5))
        #expect(subject.at(1.5, point.x, point.y) == .show)
        // On the neighbour is away, however close.
        #expect(subject.at(2, neighbour.midX, neighbour.midY) == .wait(until: 2.1))
    }

    @Test("Only the part of an edge that is shared is treated as shared")
    func partlySharedEdge() {
        let small = ScreenRect(x: 0, y: -600, width: 300, height: 600)
        let geometry = Self.geometry(.bottom, neighbours: [small])
        #expect(geometry.edgeContact(at: ScreenPoint(x: 100, y: 1)) == .shared)
        #expect(geometry.edgeContact(at: ScreenPoint(x: 100, y: 4)) == .shared)
        #expect(geometry.edgeContact(at: ScreenPoint(x: 600, y: 1)) == .outer)
        #expect(geometry.edgeContact(at: ScreenPoint(x: 600, y: 4)) == nil)
    }

    @Test("A pointer reported exactly on an outer edge still counts")
    func exactOuterEdge() {
        #expect(Self.geometry(.bottom).edgeContact(at: ScreenPoint(x: 500, y: 0)) == .outer)
        #expect(Self.geometry(.right).edgeContact(at: ScreenPoint(x: 1000, y: 400)) == .outer)
    }
}
