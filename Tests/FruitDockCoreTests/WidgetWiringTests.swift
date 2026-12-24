import Foundation
import Testing
@testable import FruitDockCore

/// That widgets are read, drawn and stopped when they should be, rather than
/// that each rule about them is right — see `DockCoordinatorTests`.
@MainActor
@Suite("Widget wiring")
struct WidgetWiringTests {
    let system = FakeWidgetSystem()
    let presenter = FakePresenter()
    let store = FakeConfigurationStore()
    let apps = FakeApplicationProvider([Fixture.safari])
    let displays = FakeDisplayProvider([Fixture.builtIn])

    private func start(_ widgets: [DockWidget] = []) -> DockCoordinator {
        store.stored = DockConfiguration(widgets: widgets)
        let coordinator = DockCoordinator(
            displayProvider: displays, applicationProvider: apps, systemDock: FakeSystemDock(),
            applicationCatalog: FakeApplicationCatalog(), fileOperations: FakeFileOperations(),
            store: store, presenter: presenter,
            widgetSystem: system)
        coordinator.start()
        return coordinator
    }

    private var rendered: [DockWidget] {
        presenter.renderedElements.compactMap {
            if case .widget(let widget) = $0 { widget } else { nil }
        }
    }
    private func label(_ widget: DockWidget) -> String? {
        presenter.widgetUpdates.last { $0.widget == widget }?.snapshot.label
    }

    @Test("With no widgets nothing is drawn, observed or scheduled — NFR-1")
    func idleByDefault() {
        let coordinator = start()
        #expect(rendered.isEmpty)
        #expect(presenter.widgetUpdates.isEmpty)
        #expect(system.isIdle)
        withExtendedLifetime(coordinator) {}
    }

    @Test("Switching a widget on draws it, saves it, and starts it")
    func switchingOn() {
        let coordinator = start()
        coordinator.setWidget(.memory, isShown: true)
        coordinator.setWidget(.clock, isShown: true)
        // Already there, so its place is kept.
        coordinator.setWidget(.memory, isShown: true)

        #expect(rendered == [.memory, .clock])
        #expect(store.stored?.widgets == [.memory, .clock])
        #expect(label(.memory) == "Memory: 50% used, 8 GB of 16 GB")
        #expect(system.pendingWake != nil)

        coordinator.setWidget(.memory, isShown: false)
        coordinator.setWidget(.clock, isShown: false)
        #expect(rendered.isEmpty)
        #expect(system.isIdle)
    }

    @Test("The clock changes on the minute, without the dock being rebuilt")
    func clockTicks() {
        let coordinator = start([.clock])
        #expect(label(.clock) == "Clock: 14:32")
        #expect(system.pendingWake?.delay == 40)
        let renders = presenter.renderCount

        system.elapse()
        #expect(label(.clock) == "Clock: 14:33")
        #expect(system.pendingWake?.delay == 60)
        #expect(presenter.renderCount == renders)
        withExtendedLifetime(coordinator) {}
    }

    @Test("Waking from sleep, or a new time zone, corrects the clock at once")
    func clockChange() {
        let coordinator = start([.clock])
        system.simulateClockChange(to: system.now + 3600)
        #expect(label(.clock) == "Clock: 15:32")
        withExtendedLifetime(coordinator) {}
    }

    @Test("The battery follows its notification and never a timer")
    func batteryFollowsNotification() {
        let coordinator = start([.battery])
        #expect(system.observesBattery)
        #expect(system.pendingWake == nil)

        system.simulateBatteryChange(
            to: BatteryReading(level: 0.5, isCharging: false, isPluggedIn: false))
        #expect(label(.battery) == "Battery: 50%")
        withExtendedLifetime(coordinator) {}
    }

    @Test("A reading that shows the same thing redraws nothing")
    func unchangedValuesAreNotRedrawn() {
        let coordinator = start([.memory])
        let updates = presenter.widgetUpdates.count
        for _ in 0..<5 { system.elapse() }
        #expect(presenter.widgetUpdates.count == updates)

        system.memory?.usedBytes += 2 << 30
        system.elapse()
        #expect(presenter.widgetUpdates.count == updates + 1)
        withExtendedLifetime(coordinator) {}
    }

    @Test("Processor usage appears a second after the widget does")
    func processorMeasures() {
        let coordinator = start([.processor])
        #expect(label(.processor) == "CPU: measuring")
        #expect(system.pendingWake?.delay == 1)

        system.processorReading = ProcessorReading(busyTicks: 130, idleTicks: 970)
        system.elapse()
        #expect(label(.processor) == "CPU: 30% used")
        #expect(system.pendingWake?.delay == 5)
        withExtendedLifetime(coordinator) {}
    }

    @Test("Apps coming and going does not take extra readings")
    func contentChangesDoNotRead() {
        let coordinator = start([.processor])
        let reads = system.processorReadCount
        apps.simulateChange(to: [Fixture.safari, Fixture.terminal])
        apps.simulateChange(to: [Fixture.safari])
        #expect(system.processorReadCount == reads)
        withExtendedLifetime(coordinator) {}
    }

    @Test("Widgets stop with the last dock and resume with the next — NFR-1")
    func stopsWithoutADock() {
        let coordinator = start(DockWidget.allCases)
        #expect(!system.isIdle)

        displays.simulateChange(to: [])
        #expect(system.isIdle)

        system.now += 7200
        displays.simulateChange(to: [Fixture.external])
        #expect(!system.isIdle)
        #expect(label(.clock) == "Clock: 16:32")
        withExtendedLifetime(coordinator) {}
    }

    @Test("A Mac without a battery is not offered one, but keeps the setting")
    func noBattery() {
        system.battery = nil
        let coordinator = start([.battery, .clock])
        #expect(!coordinator.offeredWidgets.contains(.battery))
        #expect(rendered == [.clock])
        #expect(!system.observesBattery)
        coordinator.setWidget(.memory, isShown: true)
        #expect(store.stored?.widgets == [.battery, .clock, .memory])
    }

    @Test("Changing the clock's style redraws it at once and is saved")
    func clockStyle() {
        let coordinator = start([.clock])
        coordinator.setClockStyle(.digital)
        #expect(presenter.widgetUpdates.last?.snapshot.face
            == .digitalClock(time: "14:32", period: nil))
        #expect(store.stored?.clockStyle == .digital)
    }

    @Test("Moving and removing from the tile's menu rearranges the dock and is saved")
    func arranging() {
        let coordinator = start([.clock, .memory, .storage])
        coordinator.move(.storage, .earlier)
        #expect(rendered == [.clock, .storage, .memory])
        coordinator.remove(.clock)
        #expect(rendered == [.storage, .memory])
        #expect(store.stored?.widgets == [.storage, .memory])
    }

    @Test("A click opens the matching app on the clicked display, or the matching settings")
    func clicks() {
        let coordinator = start(DockWidget.allCases)
        for widget in DockWidget.allCases { coordinator.open(widget, on: Fixture.external.id) }
        #expect(apps.activated.map(\.app.name) == ["Clock", "Activity Monitor", "Activity Monitor"])
        #expect(apps.activated.allSatisfy { $0.display == Fixture.external.id })
        #expect(system.openedPanes == [.battery, .storage])
    }
}
