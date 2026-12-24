import AppKit
import Testing
@testable import FruitDockUI
import FruitDockCore

/// The dock laid out for real, in a window that is never shown.
@MainActor
@Suite("Dock rendering")
struct DockRenderingTests {

    final class Handler: DockActionHandling {
        var activated: [String] = []
        func activate(_ application: ApplicationInfo, on displayID: DisplayID?) {
            activated.append(application.name)
        }
        func quit(_ application: ApplicationInfo) {}
        func hide(_ application: ApplicationInfo) {}
        func revealInFinder(_ application: ApplicationInfo) {}
        func togglePin(_ application: ApplicationInfo) {}
        func isPinned(_ application: ApplicationInfo) -> Bool { true }
        func openTrash() {}
        var openedInFinder: [String] = []
        var readable: Set<String> = []
        func open(_ folder: DockFolder) { openedInFinder.append(folder.path) }
        func canReadWithoutAsking(_ folder: DockFolder) -> Bool { readable.contains(folder.path) }
        func didRead(_ folder: DockFolder, succeeded: Bool) {
            if succeeded { readable.insert(folder.path) } else { readable.remove(folder.path) }
        }
        func restore(_ window: WindowTile) {}
        func openWindows(of application: ApplicationInfo) -> [OpenWindow] { [] }
        func raise(_ window: OpenWindow, of application: ApplicationInfo) {}
    }

    struct Dock {
        let window: NSWindow
        let bar: DockBarView

        @MainActor var tiles: [NSView] {
            bar.subviews.compactMap { $0 as? NSStackView }.first?.arrangedSubviews ?? []
        }
        @MainActor func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

        @MainActor func move(to point: NSPoint) {
            let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0)!
            bar.mouseMoved(with: event)
        }
    }

    nonisolated static func app(_ i: Int) -> DockElement {
        .app(DockEntry(
            application: ApplicationInfo(
                bundleIdentifier: "app.\(i)", name: "App \(i)",
                path: "/System/Library/CoreServices/Finder.app"),
            isPinned: true, isRunning: true))
    }

    static let elements: [DockElement] =
        (0..<6).map(app) + [.separator] + (6..<9).map(app) + [.separator, .trash]

    func dock(_ edge: DockEdge, maximum: CGFloat = 1) -> Dock {
        let bar = DockBarView(edge: edge, iconSize: 48)
        bar.maximumMagnification = maximum
        bar.update(elements: Self.elements, iconSize: 48)

        let resting = DockBarView.size(
            for: Self.elements, isVertical: edge.isVertical, iconSize: 48)
        let room = DockBarView.headroom(
            tileCount: Self.elements.count(where: \.isTile), iconSize: 48, maximum: maximum)
        let frame = DockPanel.expand(
            NSRect(origin: .zero, size: resting), by: room, edge: edge)

        let window = NSWindow(
            contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = bar
        window.layoutIfNeeded()
        return Dock(window: window, bar: bar)
    }

    @Test("At rest the background is exactly the dock's size", arguments: DockEdge.allCases)
    func restingBackground(edge: DockEdge) {
        for maximum in [1, 2.5] as [CGFloat] {
            let size = dock(edge, maximum: maximum).bar.backgroundGuide.frame.size
            #expect(size == DockBarView.size(
                for: Self.elements, isVertical: edge.isVertical, iconSize: 48))
        }
    }

    @Test("Magnified tiles stay inside the window and under the cursor", arguments: DockEdge.allCases)
    func magnifiedTilesFit(edge: DockEdge) throws {
        let dock = dock(edge, maximum: 128.0 / 48)
        let resting = dock.tiles.map(dock.frame)
        let window = dock.bar.bounds.insetBy(dx: -0.5, dy: -0.5)

        for (index, element) in Self.elements.enumerated() where element.isTile {
            let target = NSPoint(x: resting[index].midX, y: resting[index].midY)
            dock.move(to: target)

            let frames = dock.tiles.map(dock.frame)
            for frame in frames { #expect(window.contains(frame)) }
            // The tile grown the most is the one a click here would land on.
            #expect(frames[index].contains(target))
            #expect(frames.map(\.width).max() == frames[index].width)
            #expect(frames[index].width > resting[index].width * 2)
        }

        // Neighbours make room rather than overlapping.
        let frames = dock.tiles.map(dock.frame)
        for (a, b) in zip(frames, frames.dropFirst()) {
            #expect(!a.insetBy(dx: 0.5, dy: 0.5).intersects(b))
        }
    }

    @Test("Passing over the empty room around the dock magnifies nothing")
    func headroomIsNotTheDock() {
        let dock = dock(.bottom, maximum: 2)
        let resting = dock.tiles.map(dock.frame)

        dock.move(to: NSPoint(x: dock.bar.bounds.midX, y: dock.bar.bounds.maxY - 1))
        #expect(dock.tiles.map(dock.frame) == resting)

        dock.move(to: NSPoint(x: dock.bar.bounds.midX, y: 20))
        #expect(dock.tiles.map(dock.frame) != resting)

        dock.move(to: NSPoint(x: 1, y: 20))
        #expect(dock.tiles.map(dock.frame) == resting)
    }

    @Test("Icons are centred across the bar, clear of the running indicator",
          arguments: DockEdge.allCases, [1, 2] as [CGFloat])
    func iconsAreCentred(edge: DockEdge, maximum: CGFloat) throws {
        let dock = dock(edge, maximum: maximum)
        let tile = try #require(dock.tiles.first)
        let icon = try #require(tile.subviews.first)
        let frame = icon.convert(icon.bounds, to: dock.bar)
        let background = dock.bar.backgroundGuide.frame

        #expect(frame.width == 48 && frame.height == 48)
        if edge.isVertical {
            #expect(frame.midX == background.midX)
        } else {
            #expect(frame.midY == background.midY)
        }
    }

    @Test("Hovering without magnification leaves the icon exactly as it was")
    func plainHoverChangesNothing() throws {
        let dock = dock(.bottom)
        let tile = try #require(dock.tiles.first)
        let icon = try #require(tile.subviews.first)
        let resting = icon.frame

        dock.move(to: NSPoint(x: dock.frame(tile).midX, y: dock.frame(tile).midY))

        #expect(icon.frame == resting)
        #expect(icon.layer.map { CATransform3DIsIdentity($0.transform) } ?? true)
    }

    @Test("A minimised window shows its picture, and the dimmed icon without one")
    func previewFallsBackToIcon() throws {
        let window = WindowTile(
            title: "Report", application: ApplicationInfo(
                bundleIdentifier: "app", name: "App",
                path: "/System/Library/CoreServices/Finder.app"),
            processIdentifier: 1, windowIndex: 0)
        let bar = DockBarView(edge: .bottom)
        bar.update(elements: [.minimizedWindow(window)], iconSize: 48)
        let tile = try #require(
            bar.subviews.compactMap { $0 as? NSStackView }.first?.arrangedSubviews.first)
        let image = try #require(tile.subviews.compactMap { $0 as? NSImageView }.first)

        /// Whether the middle of the tile is the picture's solid green.
        func showsPicture() throws -> Bool {
            let icon = try #require(image.image)
            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            icon.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
            NSGraphicsContext.restoreGraphicsState()
            let pixel = try #require(bitmap.colorAt(x: 32, y: 32))
            return pixel.greenComponent > 0.9 && pixel.redComponent < 0.1
        }
        #expect(try !showsPicture())

        let picture = NSImage(size: NSSize(width: 160, height: 100), flipped: false) { rect in
            NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).setFill()
            rect.fill()
            return true
        }
        bar.artwork.preview = { $0 == window ? picture : nil }
        bar.refreshArtwork()
        #expect(try showsPicture())

        bar.artwork.preview = { _ in nil }
        bar.refreshArtwork()
        #expect(try !showsPicture())
    }

    @Test("A badge is read out with the app it belongs to")
    func badgesAreAccessible() throws {
        let dock = dock(.bottom)
        dock.bar.artwork.badge = { $0.name == "App 0" ? "31" : nil }
        dock.bar.refreshArtwork()
        #expect(dock.tiles[0].accessibilityValue() as? String == "Running, 31")
        #expect(dock.tiles[1].accessibilityValue() as? String == "Running")
    }

    @Test("Finder offers neither Quit nor Remove, as in Apple's Dock")
    func menusFollowApple() throws {
        func titles(_ id: String, running: Bool) throws -> [String] {
            let bar = DockBarView(edge: .bottom)
            bar.update(elements: [.app(DockEntry(
                application: ApplicationInfo(
                    bundleIdentifier: id, name: "App",
                    path: "/System/Library/CoreServices/Finder.app"),
                isPinned: true, isRunning: running))], iconSize: 48)
            let tile = try #require(
                bar.subviews.compactMap { $0 as? NSStackView }.first?.arrangedSubviews.first)
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let menu = try #require(tile.menu(for: event))
            return menu.items.flatMap { [$0] + ($0.submenu?.items ?? []) }
                .filter { !$0.isSeparatorItem }.map(\.title)
        }

        #expect(try titles("com.apple.finder", running: true)
            == ["Options", "Show in Finder", "Hide"])
        #expect(try titles("app", running: true)
            == ["Options", "Remove from Dock", "Show in Finder", "Hide", "Quit"])
        #expect(try titles("app", running: false)
            == ["Options", "Remove from Dock", "Show in Finder", "Open"])
    }

    @Test("The label's pointer stays on the bubble when it is pushed back on screen",
          arguments: DockEdge.allCases)
    func labelShape(edge: DockEdge) {
        let view = HoverBubbleView()
        view.frame = NSRect(x: 0, y: 0, width: 90, height: 31)
        for tip in [-50, 0, 45, 500] as [CGFloat] {
            view.setShape(edge: edge, tip: tip)
            #expect(view.bounds.contains(view.body))
        }
    }

    @Test("Reduce Transparency leaves no material of any kind — T8", arguments: [true, false])
    func reducedTransparencyIsSolid(rounded: Bool) {
        let shape = rounded
            ? SurfaceShape.rounded(20)
            : .path(CGPath(rect: CGRect(x: 0, y: 0, width: 80, height: 30), transform: nil))
        func layers(_ reduced: Bool) -> [NSView] {
            GlassSurface(style: .bubble, shape: shape, reducesTransparency: reduced).subviews
        }

        #expect(layers(true).allSatisfy { $0 is SurfaceView })
        #expect(layers(false).contains { !($0 is SurfaceView) })
    }

    @Test("Glass is rounded again in place when the icons change size")
    func glassFollowsRadius() throws {
        guard #available(macOS 26, *) else { return }
        let surface = GlassSurface(
            style: .dock, shape: .rounded(20), reducesTransparency: false)
        let glass = try #require(surface.subviews.first as? NSGlassEffectView)
        #expect(glass.cornerRadius == 20)

        surface.shape = .rounded(12)
        #expect(surface.subviews.first === glass)
        #expect(glass.cornerRadius == 12)
    }

    @Test("VoiceOver sees each icon as a labelled button it can press")
    func iconsAreAccessible() throws {
        let dock = dock(.bottom)
        let handler = Handler()
        dock.bar.actionHandler = handler
        let tile = try #require(dock.tiles.first)

        #expect(tile.isAccessibilityElement())
        #expect(tile.accessibilityRole() == .button)
        #expect(tile.accessibilityLabel() == "App 0")
        #expect(tile.accessibilityValue() as? String == "Running")
        #expect(tile.accessibilityPerformPress())
        #expect(handler.activated == ["App 0"])
    }

    @Test("A solid background follows a switch between light and dark")
    func surfaceFollowsTheme() throws {
        let surface = SurfaceView(radius: 8, fill: .windowBackgroundColor, border: .separatorColor)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 50, height: 50),
            styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = surface

        window.appearance = NSAppearance(named: .aqua)
        surface.displayIfNeeded()
        let light = try #require(surface.layer?.backgroundColor)

        window.appearance = NSAppearance(named: .darkAqua)
        surface.displayIfNeeded()
        #expect(surface.layer?.backgroundColor != light)
    }

    @Test("A crowded dock is not mistaken for one whose display changed",
          .enabled(if: !NSScreen.screens.isEmpty))
    func crowdedDockIsNotStale() throws {
        let screen = try #require(NSScreen.screens.first)
        let id = try #require(SystemDisplayProvider.displayID(for: screen))
        let configuration = DockConfiguration(iconSize: 64)
        let panel = DockPanel(
            display: DisplayInfo(id: id, name: "Test"), screen: screen, configuration: configuration)
        defer { panel.close() }

        panel.update(elements: (0..<60).map(Self.app))

        #expect(!panel.isStale(for: configuration))
        #expect(panel.isStale(for: DockConfiguration(iconSize: 32)))
    }

    @Test("Closing a dock mid-hover hides its label and leaves it at rest")
    func removalEndsHover() throws {
        let dock = dock(.bottom, maximum: 2)
        let resting = dock.tiles.map(\.frame.width)
        var label: String?
        dock.bar.onHover = { label = $0?.0 }

        let tile = try #require(dock.tiles.first)
        let centre = NSPoint(x: dock.frame(tile).midX, y: dock.frame(tile).midY)
        dock.move(to: centre)
        let enter = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: centre, modifierFlags: [], timestamp: 0,
            windowNumber: dock.window.windowNumber, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil))
        tile.mouseEntered(with: enter)
        #expect(label == "App 0")

        dock.bar.removeFromSuperview()

        #expect(label == nil)
        #expect(dock.tiles.map(\.frame.width) == resting)
    }
}
