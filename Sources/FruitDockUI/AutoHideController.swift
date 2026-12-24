import AppKit
import FruitDockCore

/// A dock surface that can leave its display and come back.
@MainActor
protocol AutoHidingDock: AnyObject {
    var autoHideGeometry: AutoHideGeometry { get }
    var isHeldRevealed: Bool { get }
    var onRevealHoldsChange: () -> Void { get set }

    /// Keeps the dock on screen while something opened from it is up. Nothing
    /// happens while auto-hide is off, and a hidden dock is not brought out.
    ///
    /// Every hold must be released, or the dock never hides again.
    func keepRevealed(_ keeps: Bool, for hold: DockRevealHold)

    func setAutoHides(_ hides: Bool)
    func setRevealed(_ revealed: Bool, duration: TimeInterval)
}

/// Feeds the mouse to each dock's `DockAutoHide` and carries out the answer.
///
/// Watches only while auto-hide is on and there is a dock to hide. Nothing is
/// polled: between movements the only thing that can run is a single timer,
/// and only while a dock is about to appear or leave.
@MainActor
final class AutoHideController {
    /// What is read from the system, replaceable so a test needs no real mouse.
    struct Environment {
        var pointer: @MainActor () -> NSPoint = { NSEvent.mouseLocation }
        var isButtonDown: @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }
        var now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var reducesMotion: @MainActor () -> Bool = { SystemAppearance.reducesMotion }
        /// Calls back on mouse activity until the returned closure is called.
        var watchMouse: @MainActor (@escaping @MainActor () -> Void) -> (@MainActor () -> Void)
            = AutoHideController.monitorMouse
    }

    private let environment: Environment
    private var timing: AutoHideTiming?
    private var docks: [DisplayID: any AutoHidingDock] = [:]
    /// Present for every dock while auto-hide is on, and empty otherwise.
    private var states: [DisplayID: DockAutoHide] = [:]
    private var waits: [DisplayID: (deadline: Double, timer: Timer)] = [:]
    private var stopWatching: (@MainActor () -> Void)?
    private var menuObservers: [NSObjectProtocol] = []

    init(environment: Environment = Environment()) {
        self.environment = environment
    }

    var isWatching: Bool { stopWatching != nil }

    // MARK: - Docks and settings

    /// Replacing a display's dock keeps its state, so one rebuilt under the
    /// pointer does not vanish from under it. A new one starts hidden.
    func attach(_ dock: any AutoHidingDock, to id: DisplayID) {
        docks[id] = dock
        dock.onRevealHoldsChange = { [weak self] in self?.evaluate(id) }

        if timing != nil {
            let state = states[id] ?? DockAutoHide(isRevealed: false)
            states[id] = state
            dock.setAutoHides(true)
            if !state.isRevealed { dock.setRevealed(false, duration: 0) }
        }
        updateWatching()
    }

    func detach(_ id: DisplayID) {
        docks.removeValue(forKey: id)?.onRevealHoldsChange = {}
        states[id] = nil
        cancelWait(id)
        updateWatching()
    }

    func detachAll() {
        for id in Array(docks.keys) { detach(id) }
    }

    func setTiming(_ timing: AutoHideTiming?) {
        let previous = self.timing
        self.timing = timing

        if timing != nil, previous == nil {
            for (id, dock) in docks {
                states[id] = DockAutoHide(isRevealed: true)
                dock.setAutoHides(true)
            }
        } else if timing == nil, let previous {
            for (id, dock) in docks {
                cancelWait(id)
                dock.setAutoHides(false)
                dock.setRevealed(true, duration: slideDuration(previous))
            }
            states = [:]
        }
        updateWatching()
        // Leaves at once when switched on, rather than at the next movement.
        evaluateAll()
    }

    // MARK: - Deciding

    private func evaluateAll() {
        for id in Array(states.keys) { evaluate(id) }
    }

    private func evaluate(_ id: DisplayID) {
        guard let timing, let dock = docks[id], var state = states[id] else { return }

        let decision = state.update(
            DockAutoHide.Input(
                pointer: ScreenPoint(environment.pointer()),
                isButtonDown: environment.isButtonDown(),
                isHeld: dock.isHeldRevealed,
                time: environment.now()),
            geometry: dock.autoHideGeometry,
            timing: timing)
        states[id] = state

        switch decision {
        case .none:
            cancelWait(id)
        case .show, .hide:
            cancelWait(id)
            dock.setRevealed(decision == .show, duration: slideDuration(timing))
        case .wait(let deadline):
            wait(until: deadline, for: id)
        }
    }

    private func slideDuration(_ timing: AutoHideTiming) -> TimeInterval {
        environment.reducesMotion() ? 0 : timing.slideDuration
    }

    private func wait(until deadline: Double, for id: DisplayID) {
        // The same wait is asked for on every movement along the edge.
        guard waits[id]?.deadline != deadline else { return }
        cancelWait(id)

        let timer = Timer(
            timeInterval: max(deadline - environment.now(), 0.001), repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.waits[id] = nil
                self?.evaluate(id)
            }
        }
        // Common modes, or an open menu anywhere would stop it.
        RunLoop.main.add(timer, forMode: .common)
        waits[id] = (deadline, timer)
    }

    private func cancelWait(_ id: DisplayID) {
        waits.removeValue(forKey: id)?.timer.invalidate()
    }

    // MARK: - Watching

    private func updateWatching() {
        let shouldWatch = !states.isEmpty
        guard shouldWatch != isWatching else { return }

        if shouldWatch {
            stopWatching = environment.watchMouse { [weak self] in self?.evaluateAll() }
            observeMenus()
        } else {
            stopWatching?()
            stopWatching = nil
            menuObservers.forEach(NotificationCenter.default.removeObserver)
            menuObservers = []
            releaseMenus()
        }
    }

    /// Mouse events only. Watching those needs no permission, unlike the
    /// keyboard's.
    private static func monitorMouse(
        _ handler: @escaping @MainActor () -> Void
    ) -> @MainActor () -> Void {
        // Each sees what the other cannot: global monitors miss events sent to
        // this app, which are the ones over its own docks. Dragging counts as
        // moving, so a file can be carried to a hidden dock.
        let global = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged]
        ) { _ in
            MainActor.assumeIsolated { handler() }
        }
        let local = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { event in
            MainActor.assumeIsolated { handler() }
            return event
        }
        return {
            for monitor in [global, local] { monitor.map(NSEvent.removeMonitor) }
        }
    }

    /// Holds a dock for any menu opened over it, whichever view it came from.
    ///
    /// By where the pointer is, since a menu does not say what opened it. The
    /// menu bar's own menu is opened elsewhere, so it holds nothing.
    private func observeMenus() {
        func observe(
            _ name: Notification.Name, _ handler: @escaping @MainActor (AutoHideController) -> Void
        ) {
            menuObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self.map(handler) }
            })
        }
        observe(NSMenu.didBeginTrackingNotification) { $0.holdForMenu() }
        observe(NSMenu.didEndTrackingNotification) { $0.releaseMenus() }
    }

    private func holdForMenu() {
        let pointer = ScreenPoint(environment.pointer())
        for (id, dock) in docks
        where states[id]?.isRevealed == true && dock.autoHideGeometry.keepsRevealed(at: pointer) {
            dock.keepRevealed(true, for: .menu)
        }
    }

    private func releaseMenus() {
        for dock in docks.values { dock.keepRevealed(false, for: .menu) }
    }
}
