import AppKit
import FruitDockCore

/// One dock window, pinned to one display.
///
/// Non-activating on purpose: clicking the dock must not steal focus from the
/// app the user is working in, which a normal window would.
@MainActor
final class DockPanel: NSPanel, AutoHidingDock {
    let displayID: DisplayID
    private let edge: DockEdge
    private let bar: DockBarView
    /// The size currently being drawn at. Starts as the display's preference
    /// and is re-fitted whenever the contents change, so the corner radius
    /// derived from it stays in proportion to the icons rather than to
    /// whatever they measured when the panel was built.
    private var iconSize: CGFloat

    /// The configured size, before crowding shrinks it. Kept apart from
    /// `iconSize` because only a change in *this* makes the panel out of date.
    private let baseIconSize: Double
    private let magnifies: Bool
    private let largeIconSize: Double
    /// The visible dock's size. The window is larger when magnification is on.
    private var restingSize: NSSize = .zero
    private var headroom: (along: CGFloat, across: CGFloat) = (0, 0)
    private var background: GlassSurface?
    private let hoverLabel = HoverLabelPanel()

    private let slider: SlidingContentView
    private var autoHides = false
    private var holds: Set<DockRevealHold> = []
    var onRevealHoldsChange: () -> Void = {}
    /// Read once per layout: asking for every screen on every movement of the
    /// mouse is not free.
    private var surroundings: (display: ScreenRect, neighbours: [ScreenRect])?
    private var restingFrame: NSRect = .zero

    /// Forwarded to the bar so clicks reach the coordinator.
    weak var actionHandler: (any DockActionHandling)? {
        didSet { bar.actionHandler = actionHandler }
    }

    weak var dragHandler: (any DockDragHandling)? {
        didSet { bar.dragging.handler = dragHandler }
    }

    var artwork: DockBarView.Artwork {
        get { bar.artwork }
        set { bar.artwork = newValue }
    }

    func refreshArtwork() { bar.refreshArtwork() }
    func refreshWidgets(_ changed: DockWidget? = nil) { bar.refreshWidgets(changed) }

    /// Opens a folder beside its tile, on the side away from this edge.
    var onOpenFolder: (DockFolder, NSView, DockEdge) -> Void = { _, _, _ in }

    /// Gap between the dock and the screen edge it sits against.
    private static let margin = CGFloat(DockLayout.defaultMargin)

    init(display: DisplayInfo, screen: NSScreen, configuration: DockConfiguration) {
        self.displayID = display.id
        self.edge = configuration.edge

        self.baseIconSize = configuration.iconSize
        self.magnifies = configuration.magnifies
        self.largeIconSize = configuration.largeIconSize
        self.iconSize = DockSizing.iconSize(base: configuration.iconSize)
        self.bar = DockBarView(edge: configuration.edge, iconSize: iconSize)
        self.slider = SlidingContentView(edge: configuration.edge)
        bar.displayID = display.id

        super.init(
            contentRect: .zero,
            // `.nonactivatingPanel` is what keeps focus with the user's app.
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = GlassSurface.wantsWindowShadow
        // Stay put across Spaces rather than following the user around.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false

        contentView = slider
        slider.content = makeContentView()
        slider.onSlide = { [weak self] in self?.invalidateShadow() }
        // A window taken off screen may never hear that the pointer left it. A
        // tile left thinking it was hovered would hold the dock open next time.
        slider.onGone = { [weak self] in self?.bar.endHover() }

        // The bar reports hover in window coordinates; only the panel knows
        // which window and screen those belong to.
        bar.onHover = { [weak self] hovered in
            guard let self else { return }
            // Tiles pass under a still pointer while the dock is leaving.
            let hovered = self.slider.isRevealed ? hovered : nil
            self.keepRevealed(hovered != nil, for: .label)
            guard let (name, rectInWindow) = hovered, let screen = self.screen else {
                self.hoverLabel.hide()
                return
            }
            self.hoverLabel.show(
                text: name,
                near: self.convertToScreen(rectInWindow),
                edge: self.edge,
                on: screen
            )
        }

        bar.onOpenFolder = { [weak self] folder, tile in
            guard let self else { return }
            self.onOpenFolder(folder, tile, self.edge)
        }

        // Where a drag goes is not reported as mouse movement, so an
        // auto-hiding dock could not otherwise tell it was still in use.
        bar.dragging.onActiveChange = { [weak self] in self?.keepRevealed($0, for: .drag) }

        // Above the icon whichever edge the dock is on, and on whichever screen
        // it has been carried to.
        bar.dragging.onRemovable = { [weak self] icon in
            guard let self else { return }
            guard let icon, let screen = NSScreen.screens.first(where: {
                $0.frame.contains(NSPoint(x: icon.midX, y: icon.midY))
            }) else {
                self.hoverLabel.hide()
                return
            }
            self.hoverLabel.show(text: "Remove", near: icon, edge: .bottom, on: screen)
        }

        // The window's shadow is cut from its contents, which just moved.
        bar.onMagnify = { [weak self] in self?.invalidateShadow() }

        // Start invisible; `fadeIn()` reveals once contents and size are set,
        // so the panel never flashes at the wrong size or on the wrong screen.
        alphaValue = 0
        orderFrontRegardless()
    }

    override func close() {
        // Ends any easing. A closed window's display link is paused, not
        // stopped, and would keep the bar alive for good.
        bar.removeFromSuperview()
        // The label is a separate window and would outlive its dock otherwise.
        hoverLabel.orderOut(nil)
        super.close()
    }

    // MARK: - Appearance

    private func makeContentView() -> NSView {
        // Magnified and bouncing tiles rise out of the dock, and every material clips what
        // it contains. So here the bar sits in front of its background rather
        // than inside it, in a window with room to grow into.
        let root = NSView()
        // Proportional to the icons rather than fixed. A radius tuned for 48pt
        // icons reads as a hard rectangle once the dock scales up on a large
        // display, and as an over-rounded lozenge when it scales down.
        let backdrop = GlassSurface(
            style: .dock, shape: .rounded(Self.cornerRadius(forIconSize: iconSize)))
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(backdrop)
        Self.embed(bar, edgeToEdgeIn: root)

        let guide = bar.backgroundGuide
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: guide.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
        ])
        background = backdrop
        return root
    }

    /// The dock's corner radius for a given icon size.
    ///
    /// A ratio of the tile, so the shape holds at every scale.
    static func cornerRadius(forIconSize iconSize: CGFloat) -> CGFloat {
        DockMetrics.default.cornerRadius(iconSize: iconSize)
    }

    private static func embed(_ content: NSView, edgeToEdgeIn container: NSView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    /// Rebuilds the background after an accessibility setting changes.
    func refreshAppearance() {
        slider.content = makeContentView()
        hasShadow = GlassSurface.wantsWindowShadow
        // The label is a separate window with its own background; it must be
        // rebuilt too, or it keeps rendering translucent after Reduce
        // Transparency is turned on until the next hover recreates it.
        hoverLabel.refreshAppearance()
    }

    // MARK: - Transitions

    func fadeIn() {
        let duration = SystemAppearance.transitionDuration
        guard duration > 0 else {
            alphaValue = 1
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    /// Fades out, then closes.
    ///
    /// The panel must not be closed until the animation finishes, or it
    /// vanishes instantly and the fade is never seen.
    func fadeOutAndClose() {
        let duration = SystemAppearance.transitionDuration
        guard duration > 0 else {
            close()
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.close()
            }
        }
    }

    // MARK: - Contents

    func update(elements: [DockElement]) {
        // The bar is updated inside, once the size it should draw at is known.
        resizeAndReposition(elements: elements)
    }

    /// The icon size this dock should draw at, for these contents on this
    /// screen.
    ///
    /// The long axis is the one that has to fit, and which axis that is depends
    /// on the edge: a dock on the left or right is bounded by the display's
    /// height, not its width.
    private static func iconSize(
        for elements: [DockElement],
        base: Double,
        edge: DockEdge,
        on screen: NSScreen
    ) -> CGFloat {
        let separators = elements.count { $0 == .separator }
        let available = edge.isVertical
            ? screen.visibleFrame.height
            : screen.visibleFrame.width

        return DockSizing.iconSize(
            base: base,
            tileCount: elements.count - separators,
            separatorCount: separators,
            availableLength: available
        )
    }

    func updatePosition() {
        resizeAndReposition(elements: nil)
    }

    /// Whether the settings this panel was built from have since changed.
    ///
    /// They are fixed at construction, so the presenter rebuilds rather than
    /// repositions. A display that merely changes resolution does not count:
    /// the size is re-fitted to it on the next render.
    func isStale(for configuration: DockConfiguration) -> Bool {
        // Against the setting, not the size being drawn: a crowded dock is
        // drawn smaller than it prefers and is not out of date for it.
        configuration.iconSize != baseIconSize
            || configuration.magnifies != magnifies
            || configuration.largeIconSize != largeIconSize
    }

    // MARK: - Auto-hide

    var isHeldRevealed: Bool { !holds.isEmpty }

    func keepRevealed(_ keeps: Bool, for hold: DockRevealHold) {
        let changed = keeps ? holds.insert(hold).inserted : holds.remove(hold) != nil
        if changed { onRevealHoldsChange() }
    }

    func setAutoHides(_ hides: Bool) {
        guard hides != autoHides else { return }
        autoHides = hides
        // Or leaving the dock is noticed only once the pointer reaches another
        // app's window.
        acceptsMouseMovedEvents = hides
        // Not animated: the window changes shape around a dock that stays put.
        resizeAndReposition(elements: nil, animated: false)
    }

    func setRevealed(_ revealed: Bool, duration: TimeInterval) {
        slider.setRevealed(revealed, duration: duration)
    }

    var autoHideGeometry: AutoHideGeometry {
        let area = surroundings ?? (ScreenRect(restingFrame), [])
        return AutoHideGeometry(
            display: area.display, neighbours: area.neighbours, edge: edge,
            dock: ScreenRect(shownFrame))
    }

    /// The dock as drawn, wherever it has slid to: the background, which widens
    /// under magnification, and the height a tile under the pointer grows to.
    private var shownFrame: NSRect {
        let background = bar.backgroundGuide.frame
        guard slider.isRevealed, !background.isEmpty else { return restingFrame }

        let resting = slider.restingContentFrame.origin
        return Self.expand(
            background.offsetBy(dx: frame.minX + resting.x, dy: frame.minY + resting.y),
            by: (along: 0, across: iconSize * (bar.maximumMagnification - 1)), edge: edge)
    }

    // MARK: - Geometry

    /// Sizes the panel to its contents, then pins it to the configured edge.
    ///
    /// Size and position are computed together on purpose: the position
    /// depends on the size, so resizing without repositioning leaves the panel
    /// misaligned against its edge.
    private func resizeAndReposition(elements: [DockElement]?, animated: Bool = true) {
        guard let screen = SystemDisplayProvider.screen(for: displayID) else { return }

        if let elements {
            // Fitted here rather than at construction, because it depends on
            // how many elements there are and that changes every time an app
            // launches or quits.
            let fitted = Self.iconSize(
                for: elements, base: baseIconSize, edge: edge, on: screen)
            bar.update(elements: elements, iconSize: fitted)
            bar.maximumMagnification = CGFloat(
                DockMagnification.maximumScale(
                    largeSize: largeIconSize, tileSize: fitted, isEnabled: magnifies))

            if fitted != iconSize {
                iconSize = fitted
                // Re-rounded in place: rebuilding restarts the glass, which
                // reads as a flash every time an app launches.
                background?.shape = .rounded(Self.cornerRadius(forIconSize: fitted))
            }

            restingSize = DockBarView.size(
                for: elements, isVertical: edge.isVertical, iconSize: fitted)
            headroom = DockBarView.headroom(
                tileCount: elements.count(where: \.isTile),
                iconSize: fitted,
                maximum: bar.maximumMagnification
            )
        }

        let resting = Self.frame(
            for: restingSize, edge: edge, on: screen, autoHides: autoHides)
        var target = Self.expand(resting, by: headroom, edge: edge)
        restingFrame = resting
        surroundings = (
            ScreenRect(screen.frame),
            NSScreen.screens.filter { $0 != screen }.map { ScreenRect($0.frame) })
        if autoHides {
            target = NSRect(DockLayout.outset(
                ScreenRect(target), by: Double(Self.margin), towards: edge))
        }
        slider.edgeInset = autoHides ? Self.margin : 0
        slider.travel = (edge.isVertical ? resting.width : resting.height) + slider.edgeInset

        // Only animate a move once the panel is actually visible; animating
        // from the zero rect at construction produces a slide from the corner.
        let shouldAnimate = animated && alphaValue > 0
            && isVisible
            && !frame.equalTo(.zero)
            && SystemAppearance.transitionDuration > 0

        guard shouldAnimate else {
            setFrame(target, display: true)
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = SystemAppearance.transitionDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().setFrame(target, display: true)
        }
    }

    /// Places a panel of `size` against `edge` of `screen`.
    ///
    /// `visibleFrame` rather than `frame`, so the dock clears the menu bar and
    /// the system Dock instead of hiding underneath them.
    ///
    /// Coordinates are global and origin is bottom-left, so `minY` is the
    /// bottom edge and `maxY` the top. Each screen has its own offset within
    /// that global space, which is why every edge is expressed relative to
    /// `area` and never to zero.
    static func frame(
        for size: NSSize, edge: DockEdge, on screen: NSScreen, autoHides: Bool = false
    ) -> NSRect {
        // The arithmetic itself lives in `DockLayout`, where it is tested
        // against literal coordinates — including displays whose origin is
        // negative or stacked above the primary, which no single-monitor test
        // would ever reach. This is only the conversion.
        NSRect(
            DockLayout.frame(
                for: ScreenSize(size),
                edge: edge,
                // `visibleFrame`, so the dock clears the menu bar and Apple's
                // Dock rather than hiding underneath them.
                in: autoHides
                    ? DockLayout.autoHideArea(
                        frame: ScreenRect(screen.frame),
                        visibleFrame: ScreenRect(screen.visibleFrame), edge: edge)
                    : ScreenRect(screen.visibleFrame),
                margin: margin
            )
        )
    }

    /// The window needed around a dock at `frame` for its tiles to grow into.
    static func expand(
        _ frame: NSRect, by headroom: (along: CGFloat, across: CGFloat), edge: DockEdge
    ) -> NSRect {
        var frame = edge.isVertical
            ? frame.insetBy(dx: 0, dy: -headroom.along)
            : frame.insetBy(dx: -headroom.along, dy: 0)

        switch edge {
        case .bottom:
            frame.size.height += headroom.across
        case .top:
            frame.origin.y -= headroom.across
            frame.size.height += headroom.across
        case .left:
            frame.size.width += headroom.across
        case .right:
            frame.origin.x -= headroom.across
            frame.size.width += headroom.across
        }
        return frame
    }
}
