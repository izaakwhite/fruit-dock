/// How long an auto-hiding dock waits and how long it takes to move, in seconds.
public struct AutoHideTiming: Equatable, Sendable {
    /// How long the pointer rests against the edge before the dock appears.
    public var revealDelay: Double
    /// The same, where the edge is shared with another display. See
    /// `AutoHideGeometry.edgeContact`.
    public var sharedEdgeDelay: Double
    /// How long the pointer is away before the dock leaves.
    public var hideDelay: Double
    public var slideDuration: Double

    public init(
        revealDelay: Double, sharedEdgeDelay: Double, hideDelay: Double, slideDuration: Double
    ) {
        self.revealDelay = revealDelay
        self.sharedEdgeDelay = sharedEdgeDelay
        self.hideDelay = hideDelay
        self.slideDuration = slideDuration
    }

    /// Longer than it takes to cross to the next display, short enough that
    /// stopping at the edge on purpose does not feel ignored. By eye.
    static let minimumSharedEdgeDelay = 0.3

    /// Forgives clipping a corner of the dock. By eye: Apple's was not measured,
    /// and has no setting.
    static let defaultHideDelay = 0.15

    /// By eye. Apple's modifier scales a duration that was not measured.
    static let baseSlideDuration = 0.5

    /// - Parameters:
    ///   - delay: raw `autohide-delay`, nil when unset.
    ///   - timeModifier: raw `autohide-time-modifier`, nil when unset.
    public init(delay: Double?, timeModifier: Double?) {
        let delay = SystemDockPreferences.autoHideDelay(delay)
        self.init(
            revealDelay: delay,
            sharedEdgeDelay: max(delay, Self.minimumSharedEdgeDelay),
            hideDelay: Self.defaultHideDelay,
            slideDuration: Self.baseSlideDuration
                * SystemDockPreferences.autoHideTimeModifier(timeModifier))
    }
}

/// Where one display's dock is, and what surrounds it, in global coordinates.
public struct AutoHideGeometry: Equatable, Sendable {
    /// The display's full frame.
    public var display: ScreenRect
    /// The full frames of every other display.
    public var neighbours: [ScreenRect]
    public var edge: DockEdge
    /// Where the dock is when shown, including any tile grown out of it.
    public var dock: ScreenRect

    public init(
        display: ScreenRect, neighbours: [ScreenRect], edge: DockEdge, dock: ScreenRect
    ) {
        self.display = display
        self.neighbours = neighbours
        self.edge = edge
        self.dock = dock
    }

    public enum EdgeContact: Equatable, Sendable {
        /// The pointer stops here, so it can be thrown at the edge.
        case outer
        /// Another display lies beyond, so the pointer passes straight through.
        case shared
    }

    /// The pointer stops up to a point short of the right and bottom edges.
    static let outerReach: Double = 1.5
    /// Wider, because here the user has to stop the pointer rather than the
    /// screen doing it for them. Paired with a longer wait, so that merely
    /// crossing does not bring the dock out.
    static let sharedReach: Double = 5

    /// Whether the pointer is against this display's dock edge, anywhere along
    /// it. Judged at the pointer: a small display beside a large one shares only
    /// part of the edge.
    public func edgeContact(at pointer: ScreenPoint) -> EdgeContact? {
        // Cheapest first: this runs for every movement of the mouse.
        guard distanceFromEdge(pointer) <= Self.sharedReach, isOnDisplay(pointer) else {
            return nil
        }
        if neighbours.contains(where: { Self.owns($0, pointJustBeyondEdge(from: pointer)) }) {
            return .shared
        }
        return distanceFromEdge(pointer) <= Self.outerReach ? .outer : nil
    }

    /// Whether a dock already on show should stay for a pointer here.
    ///
    /// Includes the edge itself, away from the dock: that is where the pointer
    /// that summoned it still is. Includes the gap between the two as well, or
    /// moving from the edge onto the dock would count as leaving it.
    public func keepsRevealed(at pointer: ScreenPoint) -> Bool {
        guard isOnDisplay(pointer) else { return false }
        if edgeContact(at: pointer) != nil { return true }

        // The pointer is on this display, so there is no far side to check.
        switch edge {
        case .bottom:
            return pointer.y <= dock.maxY && pointer.x >= dock.minX && pointer.x <= dock.maxX
        case .top:
            return pointer.y >= dock.minY && pointer.x >= dock.minX && pointer.x <= dock.maxX
        case .left:
            return pointer.x <= dock.maxX && pointer.y >= dock.minY && pointer.y <= dock.maxY
        case .right:
            return pointer.x >= dock.minX && pointer.y >= dock.minY && pointer.y <= dock.maxY
        }
    }

    private func distanceFromEdge(_ point: ScreenPoint) -> Double {
        switch edge {
        case .bottom: abs(point.y - display.minY)
        case .top: abs(display.maxY - point.y)
        case .left: abs(point.x - display.minX)
        case .right: abs(display.maxX - point.x)
        }
    }

    private func pointJustBeyondEdge(from point: ScreenPoint) -> ScreenPoint {
        switch edge {
        case .bottom: ScreenPoint(x: point.x, y: display.minY - 1)
        case .top: ScreenPoint(x: point.x, y: display.maxY + 1)
        case .left: ScreenPoint(x: display.minX - 1, y: point.y)
        case .right: ScreenPoint(x: display.maxX + 1, y: point.y)
        }
    }

    /// Whether the mouse at `point` is on `display`.
    ///
    /// Not `ScreenRect.contains`. Cocoa's mouse position names the *bottom* of
    /// the pixel under it, counting from one, so a display's top row is at
    /// `maxY` and `minY` belongs to whatever is below. That is why AppKit has
    /// `NSMouseInRect`; without it, displays stacked vertically each miss their
    /// own top edge and claim the other's.
    private static func owns(_ display: ScreenRect, _ point: ScreenPoint) -> Bool {
        point.x >= display.minX && point.x < display.maxX
            && point.y > display.minY && point.y <= display.maxY
    }

    /// Also accepts the outermost line that no display owns, in case the pointer
    /// is ever reported exactly on it.
    private func isOnDisplay(_ point: ScreenPoint) -> Bool {
        if Self.owns(display, point) { return true }
        return point.x >= display.minX && point.x <= display.maxX
            && point.y >= display.minY && point.y <= display.maxY
            && !neighbours.contains { Self.owns($0, point) }
    }
}

/// Decides when one display's dock appears and disappears.
///
/// Fed the pointer as it moves and again when a wait it asked for is over, so
/// nothing has to run while the mouse is still.
public struct DockAutoHide: Equatable, Sendable {
    public struct Input: Equatable, Sendable {
        public var pointer: ScreenPoint
        public var isButtonDown: Bool
        /// Whether something opened from the dock needs it to stay.
        public var isHeld: Bool
        /// Seconds, on any clock that only moves forwards.
        public var time: Double

        public init(pointer: ScreenPoint, isButtonDown: Bool, isHeld: Bool, time: Double) {
            self.pointer = pointer
            self.isButtonDown = isButtonDown
            self.isHeld = isHeld
            self.time = time
        }
    }

    public enum Decision: Equatable, Sendable {
        /// Stay as it is until something else happens. Cancels any earlier wait.
        case none
        case show
        case hide
        /// Ask again at this time, unless something happens first.
        case wait(until: Double)
    }

    public private(set) var isRevealed: Bool
    /// When the pointer arrived at the edge, or left the dock.
    private var pendingSince: Double?
    private var wasButtonDown = false
    /// A press that began on the dock keeps it, wherever it is dragged. One that
    /// began elsewhere does not: that is a file being carried past.
    private var isPressedFromDock = false

    public init(isRevealed: Bool) {
        self.isRevealed = isRevealed
    }

    public mutating func update(
        _ input: Input, geometry: AutoHideGeometry, timing: AutoHideTiming
    ) -> Decision {
        let isOverDock = isRevealed && geometry.keepsRevealed(at: input.pointer)
        if !input.isButtonDown {
            isPressedFromDock = false
        } else if !wasButtonDown {
            isPressedFromDock = isOverDock
        }
        wasButtonDown = input.isButtonDown

        let delay: Double
        if isRevealed {
            guard !isOverDock, !input.isHeld, !isPressedFromDock else {
                pendingSince = nil
                return .none
            }
            delay = timing.hideDelay
        } else {
            switch geometry.edgeContact(at: input.pointer) {
            case .outer: delay = timing.revealDelay
            case .shared: delay = timing.sharedEdgeDelay
            case nil:
                pendingSince = nil
                return .none
            }
        }

        let since = pendingSince ?? input.time
        guard input.time >= since + delay else {
            pendingSince = since
            return .wait(until: since + delay)
        }
        pendingSince = nil
        isRevealed.toggle()
        return isRevealed ? .show : .hide
    }
}

/// Something opened from the dock that keeps it on screen.
public enum DockRevealHold: Hashable, Sendable {
    case menu, label, stack, drag, widget
}
