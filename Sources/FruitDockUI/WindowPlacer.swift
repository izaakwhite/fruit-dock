import AppKit
import ApplicationServices
import FruitDockCore

/// Moves an application's window onto a chosen display.
///
/// There is no `NSWorkspace` call for this — macOS decides where an app's
/// windows open. Repositioning another process's window requires the
/// Accessibility API, and therefore the user's explicit permission.
///
/// Every entry point is best-effort. Without permission, for a window the user
/// has minimised or sent full-screen, or for an app that simply refuses, the
/// app still comes to the front on whatever screen macOS chose. Failing to
/// move a window must never mean failing to switch, so nothing here is on the
/// path to activation and nothing here reports an error to the user. The one
/// thing a failure does do is ask, once, for the permission that would have
/// made it work.
///
/// An instance rather than static functions: the retry chains are state, and
/// they have to be cancellable per process.
@MainActor
final class WindowPlacer {

    /// How long to keep looking after a click.
    ///
    /// A freshly launched app has no windows for a moment, and one that has
    /// been activated with all its windows closed may open one in response, so
    /// a single attempt usually lands before there is anything to move. Only
    /// the genuinely unsettled case retries — a window that exists and is not
    /// eligible ends the chain immediately rather than burning four seconds of
    /// Accessibility round-trips on an answer that will not change.
    private static let retryWindow: TimeInterval = 4
    private static let retryInterval: TimeInterval = 0.25

    /// Accessibility calls are synchronous IPC into another process. An app
    /// that is wedged, or still unpacking itself on first launch, would
    /// otherwise hold the main thread for the default timeout and beachball a
    /// menu-bar agent that is only doing something optional.
    private static let messagingTimeout: Float = 0.5

    private let permission: AccessibilityPermission

    /// At most one live retry chain per process.
    private var retries: [pid_t: Timer] = [:]

    /// How long a restored window is given to leave the Dock before it is moved.
    /// While it animates it reports its docked position.
    static let restoreSettle: TimeInterval = 0.5

    init(permission: AccessibilityPermission) {
        self.permission = permission

        // On the system-wide element, which sets it for the whole process. Set
        // on an application's element it would cover that object only, leaving
        // every read of that application's *windows* on the long default.
        _ = AXUIElementSetMessagingTimeout(
            AXUIElementCreateSystemWide(), Self.messagingTimeout)
    }

    /// Moves the process's main window onto the given display.
    ///
    /// Takes a `DisplayID` rather than an `NSScreen` because the screen is
    /// re-resolved on every attempt: `NSScreen` is neither `Sendable` nor
    /// stable, and a display can be unplugged mid-retry. Looking it up again
    /// each time means a vanished display simply ends the retries.
    ///
    /// `afterRestoring` says a window was un-minimised by the same click, so it
    /// needs a moment before it can be moved.
    func place(pid: pid_t, onto displayID: DisplayID, afterRestoring: Bool = false) {
        // The newest request wins. Clicking the same app on a second display
        // while the first chain is still alive would otherwise leave two
        // chains fighting over the window, and repeated clicks would stack
        // chains without bound.
        cancelRetries(for: pid)

        let deadline = Date().addingTimeInterval(Self.retryWindow)
        if afterRestoring {
            scheduleAttempt(
                in: Self.restoreSettle, pid: pid, onto: displayID,
                deadline: deadline, awaitingRestore: true)
        } else {
            attempt(pid: pid, onto: displayID, deadline: deadline, awaitingRestore: false)
        }
    }

    /// Ends any retry chain for a process, e.g. once it has terminated.
    func cancelRetries(for pid: pid_t) {
        retries.removeValue(forKey: pid)?.invalidate()
    }

    /// Whether the Accessibility API can be used at all right now.
    var hasPermission: Bool { permission.isGranted }

    /// The minimised windows of each process that answers.
    ///
    /// `nonisolated` so it can run off the main thread: this asks every window
    /// of every process given, and one that is hung costs a full timeout per
    /// question. A process that does not answer is left out rather than
    /// reported as having none.
    nonisolated static func minimizedWindows(
        pids: Set<pid_t>
    ) -> [pid_t: [MinimizedWindow]] {
        var results: [pid_t: [MinimizedWindow]] = [:]
        for pid in pids {
            guard let windows = windows(of: AXUIElementCreateApplication(pid)) else { continue }
            results[pid] = minimizedTitles(of: windows).enumerated().compactMap { index, title in
                title.map {
                    MinimizedWindow(title: $0, index: index, frame: frame(of: windows[index]))
                }
            }
        }
        return results
    }

    /// Each window's title if it is minimised, nil if it is not.
    private nonisolated static func minimizedTitles(of windows: [AXUIElement]) -> [String?] {
        windows.map { window in
            guard boolValue(window, kAXMinimizedAttribute) == true else { return nil }
            return stringValue(window, kAXTitleAttribute) ?? ""
        }
    }

    private nonisolated static func frame(of window: AXUIElement) -> ScreenRect? {
        guard let origin = position(of: window), let size = size(of: window) else { return nil }
        return ScreenRect(origin: ScreenPoint(origin), size: ScreenSize(size))
    }

    /// An application's titled windows. Untitled ones are palettes and helpers,
    /// which a menu has nothing to call.
    func openWindows(pid: pid_t) -> [OpenWindow] {
        let app = AXUIElementCreateApplication(pid)
        guard permission.isGranted, let windows = Self.windows(of: app) else { return [] }
        let main = elementValue(of: app, kAXMainWindowAttribute)

        return windows.enumerated().compactMap { index, window in
            guard let title = Self.stringValue(window, kAXTitleAttribute), !title.isEmpty
            else { return nil }
            return OpenWindow(
                title: title, index: index,
                isMain: main.map { CFEqual(window, $0) } ?? false,
                isMinimized: Self.boolValue(window, kAXMinimizedAttribute) ?? false)
        }
    }

    /// Puts one window in front of the application's others.
    func raise(_ window: OpenWindow, pid: pid_t) {
        guard permission.isGranted,
              let windows = Self.windows(of: AXUIElementCreateApplication(pid)),
              let index = WindowPlacementRules.windowToRestore(
                matching: MinimizedWindow(title: window.title, index: window.index),
                among: windows.map { Self.stringValue($0, kAXTitleAttribute) })
        else { return }
        AXUIElementPerformAction(windows[index], kAXRaiseAction as CFString)
    }

    /// Un-minimises one specific window.
    ///
    /// Re-read rather than trusting the recorded position: the list can change
    /// between the tile being drawn and the click arriving, and un-minimising
    /// the wrong window is worse than doing nothing.
    func restore(_ window: MinimizedWindow, pid: pid_t) -> Bool {
        guard permission.isGranted,
              let windows = Self.windows(of: AXUIElementCreateApplication(pid)),
              let index = WindowPlacementRules.windowToRestore(
                matching: window, among: Self.minimizedTitles(of: windows))
        else { return false }

        return AXUIElementSetAttributeValue(
            windows[index], kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
    }

    /// Un-minimises a window if the click asked for one to come back.
    ///
    /// `NSRunningApplication.activate()` does not do this. An app whose windows
    /// are all in the Dock activates with nothing on screen, so the click looks
    /// like it did nothing — which is exactly how it was reported.
    ///
    /// Returns the index of the window restored, so the caller can wait for it
    /// to come back before trying to place it: a window still animating out of
    /// the Dock reports its docked position, and moving it then lands it in the
    /// wrong place.
    func restoreMinimisedWindow(pid: pid_t) -> Int? {
        guard permission.isGranted else { return nil }

        let app = AXUIElementCreateApplication(pid)
        guard let windows = Self.windows(of: app), !windows.isEmpty else { return nil }
        let candidates = candidates(for: windows, of: app)

        guard let index = WindowPlacementRules.windowToRestore(among: candidates) else {
            return nil
        }

        let result = AXUIElementSetAttributeValue(
            windows[index], kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        return result == .success ? index : nil
    }

    private func attempt(
        pid: pid_t, onto displayID: DisplayID, deadline: Date, awaitingRestore: Bool
    ) {
        guard permission.isGranted else {
            // The app is already activated by this point; only the placement
            // is lost. Ask once, then stay out of the way.
            permission.consider(.placementAttempt)
            return
        }
        guard let screen = SystemDisplayProvider.screen(for: displayID) else { return }

        let outcome = moveMainWindow(pid: pid, onto: screen, awaitingRestore: awaitingRestore)
        guard outcome == .waitForWindows, Date() < deadline else { return }

        scheduleAttempt(
            in: Self.retryInterval, pid: pid, onto: displayID,
            deadline: deadline, awaitingRestore: awaitingRestore)
    }

    private func scheduleAttempt(
        in delay: TimeInterval, pid: pid_t, onto displayID: DisplayID,
        deadline: Date, awaitingRestore: Bool
    ) {
        let timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.retries[pid] = nil
                self.attempt(
                    pid: pid, onto: displayID,
                    deadline: deadline, awaitingRestore: awaitingRestore)
            }
        }
        retries[pid] = timer
    }

    // MARK: - Accessibility

    private func moveMainWindow(
        pid: pid_t, onto screen: NSScreen, awaitingRestore: Bool
    ) -> WindowPlacementOutcome {
        let app = AXUIElementCreateApplication(pid)
        guard let windows = Self.windows(of: app), !windows.isEmpty else {
            return .waitForWindows
        }

        let outcome = WindowPlacementRules.windowToMove(
            among: candidates(for: windows, of: app), awaitingRestore: awaitingRestore)
        guard case .move(let index) = outcome else { return outcome }

        // A window that refuses the write behaves like one that was never
        // eligible: stop, quietly. Retrying would not change the answer, and
        // logging would produce a line on every click for the rest of the
        // session.
        return move(windows[index], onto: screen) ? outcome : .nothingToMove
    }

    private func candidates(
        for windows: [AXUIElement], of app: AXUIElement
    ) -> [WindowCandidate] {
        let main = elementValue(of: app, kAXMainWindowAttribute)
        return windows.map { window in
            describe(window, isMain: main.map { CFEqual(window, $0) } ?? false)
        }
    }

    private func describe(_ window: AXUIElement, isMain: Bool) -> WindowCandidate {
        WindowCandidate(
            isMain: isMain,
            isMinimised: Self.boolValue(window, kAXMinimizedAttribute) ?? false,
            // Not a `kAX…` constant: full-screen state is exposed under this
            // attribute name with no symbol in the headers. A window that does
            // not publish it is simply not full-screen.
            isFullScreen: Self.boolValue(window, "AXFullScreen") ?? false,
            canBeMoved: isSettable(window, kAXPositionAttribute)
        )
    }

    private func move(_ window: AXUIElement, onto screen: NSScreen) -> Bool {
        guard let size = Self.size(of: window) else { return false }

        // Both coordinate systems are anchored to the primary display — the
        // one with the menu bar, which AppKit guarantees is first.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let displayInAX = WindowGeometry.accessibilityRect(
            forCocoaRect: ScreenRect(screen.frame), primaryDisplayHeight: primaryHeight)

        if let current = Self.position(of: window) {
            let windowInAX = ScreenRect(origin: ScreenPoint(current), size: ScreenSize(size))
            // Already there. Writing the position anyway would drag a window
            // the user had arranged into the middle of the same screen.
            if WindowGeometry.isWindow(windowInAX, on: displayInAX) { return true }
        }

        // `visibleFrame`, so the window does not land under the menu bar or
        // Apple's Dock. Only the origin is written — resizing another app's
        // window is a bigger liberty than moving it, and an oversized window
        // is pinned to the corner instead.
        let target = WindowGeometry.centred(ScreenSize(size), in: ScreenRect(screen.visibleFrame))
        var point = CGPoint(
            WindowGeometry.accessibilityOrigin(
                forCocoaRect: target, primaryDisplayHeight: primaryHeight))

        guard let axValue = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(
            window, kAXPositionAttribute as CFString, axValue) == .success
    }

    // MARK: - Attribute reading

    /// Nil when the application did not answer, as opposed to having none.
    private nonisolated static func windows(of app: AXUIElement) -> [AXUIElement]? {
        var raw: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
            let windows = raw as? [AXUIElement]
        else { return nil }
        return windows
    }

    private func elementValue(of app: AXUIElement, _ attribute: String) -> AXUIElement? {
        var raw: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(app, attribute as CFString, &raw) == .success,
            let value = raw, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    /// Absent means "no", not "unknown": an app that does not publish
    /// `AXFullScreen` at all is one that has no full-screen windows.
    private nonisolated static func boolValue(_ target: AXUIElement, _ attribute: String) -> Bool? {
        var raw: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(target, attribute as CFString, &raw) == .success,
            let object = raw
        else { return nil }

        // These arrive as `CFBoolean`, which Foundation hands back as an
        // `NSNumber` subclass. Going through `NSNumber` rather than a forced
        // cast means an app answering with something else yields nil instead
        // of a trap.
        return (object as? NSNumber)?.boolValue
    }

    private nonisolated static func stringValue(_ target: AXUIElement, _ attribute: String) -> String? {
        var raw: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(target, attribute as CFString, &raw) == .success
        else { return nil }
        return raw as? String
    }

    private func isSettable(_ target: AXUIElement, _ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        guard
            AXUIElementIsAttributeSettable(target, attribute as CFString, &settable) == .success
        else { return false }
        return settable.boolValue
    }

    private nonisolated static func size(of window: AXUIElement) -> CGSize? {
        axValue(window, kAXSizeAttribute, as: .cgSize) { AXValueGetValue($0, .cgSize, &$1) }
    }

    private nonisolated static func position(of window: AXUIElement) -> CGPoint? {
        axValue(window, kAXPositionAttribute, as: .cgPoint) { AXValueGetValue($0, .cgPoint, &$1) }
    }

    /// Reads an `AXValue`-wrapped attribute.
    ///
    /// The type is checked with `CFGetTypeID` rather than a Swift cast: a
    /// forced cast to `AXValue` traps if an application ever answers with
    /// something else, and taking down the dock because another app returned
    /// an odd attribute would be a poor trade for an optional feature.
    private nonisolated static func axValue<T>(
        _ target: AXUIElement,
        _ attribute: String,
        as type: AXValueType,
        extract: (AXValue, inout T) -> Bool
    ) -> T? where T: AXValueUnwrappable {
        var raw: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(target, attribute as CFString, &raw) == .success,
            let object = raw, CFGetTypeID(object) == AXValueGetTypeID()
        else { return nil }

        let value = unsafeDowncast(object, to: AXValue.self)
        guard AXValueGetType(value) == type else { return nil }

        var result = T.zero
        return extract(value, &result) ? result : nil
    }
}

/// Lets the reader above return either a point or a size without duplicating it.
protocol AXValueUnwrappable {
    static var zero: Self { get }
}

extension CGPoint: AXValueUnwrappable {}
extension CGSize: AXValueUnwrappable {}

// Conversions between the domain's plain geometry and CoreGraphics live in
// ScreenGeometry+CoreGraphics.swift.
