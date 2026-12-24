import AppKit
import UniformTypeIdentifiers
import FruitDockCore

/// Real `NSWorkspace`-backed implementation of `ApplicationProviding`.
///
/// The only file in the app that touches `NSWorkspace`.
@MainActor
final class SystemApplicationProvider: ApplicationProviding {
    private var changeHandler: (() -> Void)?
    private var observers: [NSObjectProtocol] = []
    private let placer: WindowPlacer

    /// What the dock draws from, filled in by scans on `scanQueue`.
    private var minimized = MinimizedWindowCache()
    private let scanQueue = DispatchQueue(
        label: "fruit-dock.minimized-windows", qos: .userInitiated)

    /// The app being switched *away* from is the one whose window was most
    /// likely just minimised, and the activation notification does not name it.
    private var lastActivated: pid_t?
    private var hasScannedEverything = false

    init(accessibility: AccessibilityPermission) {
        self.placer = WindowPlacer(permission: accessibility)
    }

    var runningApplications: [ApplicationInfo] {
        regularApplications.map(\.info)
    }

    private var regularApplications: [(info: ApplicationInfo, pid: pid_t)] {
        let ownPID = ProcessInfo.processInfo.processIdentifier

        return NSWorkspace.shared.runningApplications.compactMap { app in
            // `.regular` excludes background daemons and other menu-bar
            // agents, which have no business in a dock.
            guard app.activationPolicy == .regular,
                  app.processIdentifier != ownPID,
                  let bundleID = app.bundleIdentifier,
                  let url = app.bundleURL
            else { return nil }

            let info = ApplicationInfo(
                bundleIdentifier: bundleID,
                name: app.localizedName ?? url.deletingPathExtension().lastPathComponent,
                path: url.path
            )
            return (info, app.processIdentifier)
        }
    }

    /// Observes launch and terminate notifications rather than polling.
    ///
    /// Polling `runningApplications` on a timer is the standard way an idle
    /// menu-bar agent misses its CPU budget (NFR-1); these notifications cost
    /// nothing while nothing happens.
    func onRunningApplicationsChange(_ handler: @escaping () -> Void) {
        changeHandler = handler

        let center = NSWorkspace.shared.notificationCenter
        for observer in observers {
            center.removeObserver(observer)
        }
        observers = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
        ].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // Read out here, and only the pid crosses: `Notification` is
                // not `Sendable`, so it cannot be touched inside the isolated
                // block.
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication)?.processIdentifier

                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let pid {
                        if name == NSWorkspace.didTerminateApplicationNotification {
                            // A retry chain outliving its process would go on
                            // interrogating the Accessibility API about a pid
                            // that no longer exists, and pids get reused.
                            self.placer.cancelRetries(for: pid)
                            self.minimized.forget(pid)
                            if self.lastActivated == pid { self.lastActivated = nil }
                        } else {
                            self.noteActivity(of: pid)
                        }
                    }
                    self.changeHandler?()
                }
            }
        }

        lastActivated = NSWorkspace.shared.frontmostApplication?.processIdentifier
        scanMinimizedWindows()
    }

    // MARK: - Minimised windows

    private func noteActivity(of pid: pid_t) {
        minimized.request([pid, lastActivated].compactMap { $0 })
        lastActivated = pid
        scanMinimizedWindows()
    }

    /// Scans whatever is outstanding, off the main thread.
    ///
    /// Only the applications a notification concerned, not all of them on every
    /// switch — except the first time, and again if permission is granted later.
    private func scanMinimizedWindows() {
        guard placer.hasPermission else {
            hasScannedEverything = false
            return
        }
        if !hasScannedEverything {
            hasScannedEverything = true
            minimized.request(regularApplications.map(\.pid))
        }
        guard let batch = minimized.nextBatch() else { return }

        scanQueue.async { [weak self] in
            let results = WindowPlacer.minimizedWindows(pids: batch)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.minimized.complete(results) { self.changeHandler?() }
                    self.scanMinimizedWindows()
                }
            }
        }
    }

    /// Takes a restored window off the dock now, and checks once it has landed.
    private func windowWasRestored(pid: pid_t, index: Int) {
        minimized.beginSettling(pid, restoredIndex: index)
        DispatchQueue.main.asyncAfter(deadline: .now() + WindowPlacer.restoreSettle * 2) {
            [weak self] in
            MainActor.assumeIsolated {
                self?.minimized.endSettling(pid)
                self?.scanMinimizedWindows()
            }
        }
    }

    /// Activation comes first and unconditionally; placement is appended to it
    /// and can fail freely. Without Accessibility permission this method still
    /// does everything it did before the feature existed.
    func activateOrLaunch(_ application: ApplicationInfo, on displayID: DisplayID?) {
        if let running = runningApplication(for: application.bundleIdentifier) {
            // Hidden (⌘H) and minimised are different states with different
            // remedies, and an app can be in both. Neither is undone by
            // `activate()`, so a click on either used to bring the app forward
            // with nothing on screen and look like it had done nothing.
            if running.isHidden {
                running.unhide()
            }
            running.activate()

            let pid = running.processIdentifier
            let restored = placer.restoreMinimisedWindow(pid: pid)
            if let restored { windowWasRestored(pid: pid, index: restored) }

            if let displayID {
                placer.place(pid: pid, onto: displayID, afterRestoring: restored != nil)
            }
            return
        }

        let url = URL(fileURLWithPath: application.path)
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] app, error in
            if let error {
                NSLog("fruit-dock: could not launch \(application.name) — \(error)")
                return
            }
            // Only the pid crosses the queue hop: `NSRunningApplication` is not
            // `Sendable`, and this completion arrives on an arbitrary queue.
            guard let displayID, let pid = app?.processIdentifier else { return }

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.placer.place(pid: pid, onto: displayID)
                }
            }
        }
    }

    func canOpen(_ files: [String], with application: ApplicationInfo) -> Bool {
        // By type rather than by file: a selection can be thousands of files,
        // and this is asked while the pointer is moving.
        var types = Set<UTType>()
        for file in files {
            let values = try? URL(fileURLWithPath: file).resourceValues(forKeys: [.contentTypeKey])
            guard let type = values?.contentType else { return false }
            types.insert(type)
        }
        let path = URL(fileURLWithPath: application.path).resolvingSymlinksInPath().path
        return !types.isEmpty && types.allSatisfy { type in
            NSWorkspace.shared.urlsForApplications(toOpen: type)
                .contains { $0.resolvingSymlinksInPath().path == path }
        }
    }

    func open(_ files: [String], with application: ApplicationInfo, on displayID: DisplayID?) {
        let name = application.name
        NSWorkspace.shared.open(
            files.map { URL(fileURLWithPath: $0) },
            withApplicationAt: URL(fileURLWithPath: application.path),
            configuration: .init()
        ) { [weak self] app, error in
            if let error {
                NSLog("fruit-dock: could not open files with \(name) — \(error)")
                return
            }
            guard let displayID, let pid = app?.processIdentifier else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.placer.place(pid: pid, onto: displayID) }
            }
        }
    }

    func open(folderAtPath path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// Every minimised window across the running applications, as last scanned.
    ///
    /// macOS posts no notification when a window is minimised — the same absence
    /// that forces the Dock-location poll (T10) — so this catches up when the
    /// user next switches app. A stale tile until then is cheaper than a timer
    /// interrogating every process on the machine.
    ///
    /// Without Accessibility permission this is empty, which the dock treats as
    /// "none" — the section simply does not appear, rather than appearing empty.
    var minimizedWindows: [WindowTile] {
        guard placer.hasPermission else { return [] }

        return regularApplications.flatMap { application in
            minimized.windows(for: application.pid).map { found in
                WindowTile(
                    title: found.title,
                    application: application.info,
                    processIdentifier: application.pid,
                    windowIndex: found.index,
                    frame: found.frame
                )
            }
        }
    }

    func restore(_ window: WindowTile) {
        let pid = window.processIdentifier

        // Restored before activating: bringing the app forward reorders the
        // very window list the tile's position refers to.
        let target = MinimizedWindow(title: window.title, index: window.windowIndex)
        if placer.restore(target, pid: pid) {
            windowWasRestored(pid: pid, index: window.windowIndex)
        } else {
            // The tile no longer matches anything, so find out what is there.
            minimized.request([pid])
            scanMinimizedWindows()
        }

        // Activated as well as restored: a window that returns behind whatever
        // the user was looking at reads as the click having failed.
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    func openWindows(of application: ApplicationInfo) -> [OpenWindow] {
        guard let running = runningApplication(for: application.bundleIdentifier) else { return [] }
        return placer.openWindows(pid: running.processIdentifier)
    }

    func raise(_ window: OpenWindow, of application: ApplicationInfo) {
        guard let running = runningApplication(for: application.bundleIdentifier) else { return }
        guard !window.isMinimized else {
            restore(WindowTile(
                title: window.title, application: application,
                processIdentifier: running.processIdentifier, windowIndex: window.index))
            return
        }
        placer.raise(window, pid: running.processIdentifier)
        running.activate()
    }

    func openTrash() {
        NSWorkspace.shared.open(
            URL(fileURLWithPath: (NSHomeDirectory() as NSString).appendingPathComponent(".Trash"))
        )
    }

    func quit(_ application: ApplicationInfo) {
        runningApplication(for: application.bundleIdentifier)?.terminate()
    }

    func hide(_ application: ApplicationInfo) {
        runningApplication(for: application.bundleIdentifier)?.hide()
    }

    func revealInFinder(_ application: ApplicationInfo) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: application.path)])
    }

    private func runningApplication(for bundleID: String) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }
    }
}
