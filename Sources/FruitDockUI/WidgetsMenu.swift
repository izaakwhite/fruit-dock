import AppKit
import FruitDockCore

/// The "Widgets" submenu of the menu bar item.
@MainActor
final class WidgetsMenu: NSObject {
    private let coordinator: DockCoordinator

    private init(coordinator: DockCoordinator) {
        self.coordinator = coordinator
    }

    static func item(for coordinator: DockCoordinator) -> NSMenuItem {
        let actions = WidgetsMenu(coordinator: coordinator)
        let configuration = coordinator.configuration
        let menu = NSMenu()

        for widget in coordinator.offeredWidgets {
            let item = NSMenuItem(
                title: widget.title, action: #selector(toggle(_:)), keyEquivalent: "")
            item.target = actions
            item.representedObject = widget
            item.state = configuration.widgets.contains(widget) ? .on : .off
            menu.addItem(item)

            // Beside the widget it belongs to, and only once that is shown.
            guard widget == .clock, item.state == .on else { continue }
            let digital = NSMenuItem(
                title: "Digital", action: #selector(toggleDigital(_:)), keyEquivalent: "")
            digital.target = actions
            digital.indentationLevel = 1
            digital.state = configuration.clockStyle == .digital ? .on : .off
            menu.addItem(digital)
        }

        let parent = NSMenuItem(title: "Widgets", action: nil, keyEquivalent: "")
        parent.submenu = menu
        // Menu items hold their target weakly, so something must keep it.
        parent.representedObject = actions
        return parent
    }

    @objc private func toggle(_ sender: NSMenuItem) {
        guard let widget = sender.representedObject as? DockWidget else { return }
        coordinator.setWidget(widget, isShown: sender.state == .off)
    }

    @objc private func toggleDigital(_ sender: NSMenuItem) {
        coordinator.setClockStyle(sender.state == .off ? .digital : .analogue)
    }
}
