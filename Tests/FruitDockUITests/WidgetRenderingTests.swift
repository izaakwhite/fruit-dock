import AppKit
import Testing
@testable import FruitDockUI
import FruitDockCore

extension DockRenderingTests.Handler {
    func open(_ widget: DockWidget, on displayID: DisplayID?) {
        activated.append("open \(widget.rawValue)")
    }
    func remove(_ widget: DockWidget) { activated.append("remove \(widget.rawValue)") }
    func move(_ widget: DockWidget, _ direction: WidgetMove) {
        activated.append("move \(widget.rawValue) \(direction)")
    }
}

@MainActor
@Suite("Widget rendering")
struct WidgetRenderingTests {
    static let faces: [(name: String, face: WidgetFace)] = [
        ("clock", .analogueClock(hourHand: 304.5, minuteHand: 54)),
        ("digital24", .digitalClock(time: "14:32", period: nil)),
        ("digital12", .digitalClock(time: "10:09", period: "PM")),
        ("battery", .battery(percent: 82, symbol: nil)),
        ("battery-charging", .battery(percent: 47, symbol: .charging)),
        ("battery-plugged", .battery(percent: 100, symbol: .pluggedIn)),
        ("battery-low", .battery(percent: 9, symbol: .low)),
        ("cpu", .gauge(.processor, percent: 37, isHigh: false)),
        ("cpu-high", .gauge(.processor, percent: 100, isHigh: true)),
        ("cpu-unknown", .gauge(.processor, percent: nil, isHigh: false)),
        ("memory", .gauge(.memory, percent: 71, isHigh: false)),
        ("storage", .storage(free: "212", unit: "GB", usedPercent: 57, isLow: false)),
        ("storage-low", .storage(free: "8.5", unit: "GB", usedPercent: 98, isLow: true)),
    ]

    private func bitmap(_ image: NSImage, side: Int) throws -> NSBitmapImageRep {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    @Test("Every face fills the icon plate and nothing outside it", arguments: [false, true])
    func facesStayOnThePlate(isDark: Bool) throws {
        for (name, face) in Self.faces {
            let bitmap = try bitmap(WidgetArtwork.image(for: face, isDark: isDark), side: 256)
            func alpha(_ x: Int, _ y: Int) -> CGFloat {
                bitmap.colorAt(x: x, y: y)?.alphaComponent ?? -1
            }
            #expect(alpha(128, 30) > 0.99, "\(name)")
            for edge in 0..<256 {
                #expect(alpha(edge, 20) == 0 && alpha(20, edge) == 0, "\(name)")
                #expect(alpha(edge, 235) == 0 && alpha(235, edge) == 0, "\(name)")
            }
        }
    }

    /// For looking at: set `WIDGET_RENDER_DIR` to a folder to be given a sheet.
    @Test("Contact sheet", .enabled(
        if: ProcessInfo.processInfo.environment["WIDGET_RENDER_DIR"] != nil))
    func contactSheet() throws {
        let folder = try #require(ProcessInfo.processInfo.environment["WIDGET_RENDER_DIR"])
        for side in [45, 128] {
            for isDark in [false, true] {
                let scale = 2, columns = 7
                let rows = (Self.faces.count + columns - 1) / columns
                let cell = side + 8
                let sheet = NSImage(
                    size: NSSize(width: cell * columns, height: cell * rows), flipped: false
                ) { rect in
                    (isDark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.85, alpha: 1)).setFill()
                    rect.fill()
                    for (i, item) in Self.faces.enumerated() {
                        MainActor.assumeIsolated {
                            WidgetArtwork.image(for: item.face, isDark: isDark).draw(in: NSRect(
                                x: (i % columns) * cell + 4,
                                y: (rows - 1 - i / columns) * cell + 4, width: side, height: side))
                        }
                    }
                    return true
                }
                let bitmap = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: cell * columns * scale,
                    pixelsHigh: cell * rows * scale, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0))
                bitmap.size = sheet.size
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                sheet.draw(in: NSRect(origin: .zero, size: sheet.size))
                NSGraphicsContext.restoreGraphicsState()
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(
                    fileURLWithPath: "\(folder)/\(side)-\(isDark ? "dark" : "light").png"))
            }
        }
    }

    private func makeBar(
        _ values: @escaping @MainActor (DockWidget) -> WidgetSnapshot?, edge: DockEdge = .bottom
    ) -> (bar: DockBarView, tiles: [NSView]) {
        let bar = DockBarView(edge: edge)
        bar.artwork.widget = values
        bar.update(elements: [.widget(.battery), .widget(.memory)], iconSize: 48)
        let stack = bar.subviews.compactMap { $0 as? NSStackView }.first
        return (bar, stack?.arrangedSubviews ?? [])
    }

    @Test("A new value redraws its own tile, in place, and corrects the label being shown")
    func onlyTheChangedTileIsRedrawn() throws {
        final class Values { var battery = 50 }
        let values = Values()
        let (bar, tiles) = makeBar { widget in
            widget == .battery
                ? WidgetSnapshot(
                    face: .battery(percent: values.battery, symbol: nil),
                    label: "Battery: \(values.battery)%")
                : WidgetSnapshot(
                    face: .gauge(.memory, percent: 71, isHigh: false), label: "Memory: 71%")
        }
        var shown: String?
        bar.onHover = { shown = $0?.0 }
        let images = tiles.compactMap { $0.subviews.compactMap { $0 as? NSImageView }.first }
        try #require(images.count == 2)
        let before = images.map(\.image)
        let enter = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        tiles[0].mouseEntered(with: enter)
        #expect(shown == "Battery: 50%")

        values.battery = 49
        bar.refreshWidgets(.battery)

        #expect(shown == "Battery: 49%")
        #expect(tiles[0].accessibilityLabel() == "Battery: 49%")
        #expect(images[0].image !== before[0])
        #expect(images[1].image === before[1])
        #expect(images[0].window == nil && images[0].superview === tiles[0])
    }

    @Test("A widget is a button that opens, moves and removes itself", arguments: DockEdge.allCases)
    func tileActions(edge: DockEdge) throws {
        let (bar, tiles) = makeBar({ _ in nil }, edge: edge)
        let handler = DockRenderingTests.Handler()
        bar.actionHandler = handler
        let tile = try #require(tiles.first)
        #expect(tile.accessibilityRole() == .button)
        #expect(tile.accessibilityLabel() == "Battery")
        #expect(tile.accessibilityPerformPress())

        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(tile.menu(for: event))
        #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title)
            == (edge.isVertical ? ["Move Up", "Move Down"] : ["Move Left", "Move Right"])
                + ["Remove from Dock", "Open"])
        for index in 0..<3 { menu.performActionForItem(at: index) }
        #expect(handler.activated == [
            "open battery", "move battery earlier", "move battery later", "remove battery",
        ])
    }

    @Test("The real readings are plausible, and stop when asked")
    func realReadings() throws {
        let system = WidgetSystem()
        let memory = try #require(system.memory)
        #expect(memory.usedBytes > 0 && memory.usedBytes < memory.totalBytes)
        let storage = try #require(system.storage)
        #expect(storage.freeBytes > 0 && storage.freeBytes < storage.totalBytes)
        let processor = try #require(system.processor)
        #expect(processor.busyTicks > 0 && processor.idleTicks > 0)
        if let battery = system.battery { #expect((0...1).contains(battery.level)) }

        // Replacing and removing a live subscription must not leave one behind.
        for _ in 0..<3 { system.onBatteryChange {} }
        system.onBatteryChange(nil)
        system.onClockChange {}
        system.onClockChange(nil)
        system.wake(after: 60, tolerance: 1) {}
        system.cancelWake()
    }

    @Test("Every widget leads somewhere that exists on this Mac")
    func destinationsExist() {
        for widget in DockWidget.allCases {
            if case .application(let application) = widget.destination {
                let bundle = Bundle(path: application.path)
                #expect(bundle?.bundleIdentifier == application.bundleIdentifier)
            }
        }
    }

    private final class MemoryStore: ConfigurationStoring {
        var stored: DockConfiguration? = .default
        func load() -> DockConfiguration? { stored }
        func save(_ configuration: DockConfiguration) { stored = configuration }
    }

    @Test("The Widgets menu switches each one on and off, and offers a digital clock with the clock")
    func menu() throws {
        // Never started, so it presents nothing and observes nothing.
        let store = MemoryStore()
        let coordinator = DockCoordinator(
            displayProvider: SystemDisplayProvider(),
            applicationProvider: SystemApplicationProvider(accessibility: AccessibilityPermission()),
            systemDock: SystemDockDefaultsReader(),
            applicationCatalog: InstalledApplicationScanner(),
            fileOperations: FileOperations(),
            store: store, presenter: PanelPresenter(), widgetSystem: WidgetSystem())

        func choose(_ title: String) throws {
            let parent = WidgetsMenu.item(for: coordinator)
            let menu = try #require(parent.submenu)
            menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == title }))
        }
        func titles(_ state: NSControl.StateValue) -> [String] {
            WidgetsMenu.item(for: coordinator).submenu?.items
                .filter { $0.state == state }.map(\.title) ?? []
        }
        #expect(titles(.on).isEmpty)
        #expect(!titles(.off).contains("Digital"))

        try choose("Memory")
        try choose("Clock")
        #expect(store.stored?.widgets == [.memory, .clock])
        try choose("Digital")
        #expect(store.stored?.clockStyle == .digital)
        #expect(titles(.on) == ["Clock", "Digital", "Memory"])
        try choose("Memory")
        #expect(store.stored?.widgets == [.clock])
    }
}
