import AppKit
import ApplicationServices
import FruitDockCore

/// The unread counts Apple's Dock is showing.
///
/// An application's badge is known only to itself and the Dock, but the Dock
/// publishes it to assistive apps as each item's status label. Reading it there
/// uses the Accessibility permission already asked for; without it there are
/// simply no badges.
///
/// Polled, because the Dock announces no change to it — the second deliberate
/// exception to that rule after the Dock's location (T10). It runs only while a
/// dock is on screen, and off the main thread.
@MainActor
final class DockBadges {
    var onChange: () -> Void = {}

    /// Labels by application path.
    private(set) var labels: [String: String] = [:]

    private var timer: Timer?
    private var isReading = false
    private static let interval: TimeInterval = 3

    func setActive(_ isActive: Bool) {
        guard isActive != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard isActive else { return }

        let timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) {
            [weak self] _ in MainActor.assumeIsolated { self?.read() }
        }
        timer.tolerance = 1
        self.timer = timer
        read()
    }

    private func read() {
        guard !isReading else { return }
        guard SystemSettings.hasAccessibilityPermission,
              let dock = NSRunningApplication
                .runningApplications(withBundleIdentifier: "com.apple.dock").first
        else {
            store([:])
            return
        }
        isReading = true
        let pid = dock.processIdentifier
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let labels = Self.labels(dockPID: pid)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.isReading = false
                    self?.store(labels)
                }
            }
        }
    }

    private func store(_ labels: [String: String]) {
        guard labels != self.labels else { return }
        self.labels = labels
        onChange()
    }

    private nonisolated static func labels(dockPID: pid_t) -> [String: String] {
        func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
            var raw: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success
                ? raw : nil
        }
        func children(_ element: AXUIElement) -> [AXUIElement] {
            value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }

        var labels: [String: String] = [:]
        for item in children(AXUIElementCreateApplication(dockPID)).flatMap(children) {
            // No constant for this one in the headers.
            guard let label = value(item, "AXStatusLabel") as? String, !label.isEmpty,
                  let url = value(item, kAXURLAttribute) as? URL
            else { continue }
            labels[url.path] = label
        }
        return labels
    }
}
