import AppKit
import FruitDockCore

/// One dock window, pinned to one display.
///
/// Non-activating on purpose: clicking the dock must not steal focus from the
/// app the user is working in, which a normal window would.
@MainActor
final class DockPanel: NSPanel {
    let displayID: DisplayID
    private let edge: DockEdge
    private let bar: DockBarView
    /// The size currently being drawn at. Starts as the display's preference
    /// and is re-fitted whenever the contents change, so the corner radius
    /// derived from it stays in proportion to the icons rather than to
    /// whatever they measured when the panel was built.
    private var iconSize: CGFloat

    /// The configured base size, kept so the panel can tell whether a display
    /// change has invalidated the size it was built at.
    private let baseIconSize: Double
    /// The size this display would get with room to spare, before crowding
    /// shrinks it. Kept apart from `iconSize` because only a change in *this*
    /// means the display itself changed.
    private let preferredIconSize: CGFloat
    /// The visible dock's size. The window is larger when magnification is on.
    private var restingSize: NSSize = .zero
    private var headroom: (along: CGFloat, across: CGFloat) = (0, 0)
    private var background: NSView?
    private let hoverLabel = HoverLabelPanel()

    /// Forwarded to the bar so clicks reach the coordinator.
    weak var actionHandler: (any DockActionHandling)? {
        didSet { bar.actionHandler = actionHandler }
    }

    /// Gap between the dock and the screen edge it sits against.
    private static let margin: CGFloat = 8

    init(display: DisplayInfo, screen: NSScreen, configuration: DockConfiguration) {
        self.displayID = display.id
        self.edge = configuration.edge

        // Sized to this display, not to a constant. The same dock that suits a
        // laptop looks lost on a large external monitor, and vice versa. Fixed
        // at construction because a panel already belongs to one display for
        // its lifetime — a display that changes resolution is torn down and
        // rebuilt rather than resized.
        self.baseIconSize = configuration.iconSize
        self.preferredIconSize = DockSizing.iconSize(
            base: configuration.iconSize,
            displayHeight: screen.frame.height
        )
        self.iconSize = preferredIconSize
        self.bar = DockBarView(edge: configuration.edge, iconSize: preferredIconSize)
        bar.displayID = display.id

        // A ratio, so it survives the fitting that shrinks tiles on a crowded
        // display: the tiles get smaller, the growth stays proportional.
        bar.maximumMagnification = CGFloat(
            DockMagnification.maximumScale(
                largeSize: configuration.largeIconSize,
                tileSize: configuration.iconSize,
                isEnabled: configuration.magnifies
            )
        )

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
        hasShadow = true
        // Stay put across Spaces rather than following the user around.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false

        contentView = makeContentView()

        // The bar reports hover in window coordinates; only the panel knows
        // which window and screen those belong to.
        bar.onHover = { [weak self] hovered in
            guard let self else { return }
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
        guard bar.magnifies else {
            let container = makeBackgroundView(embedding: bar)
            background = container
            return container
        }

        // Magnified tiles rise out of the dock, and every material clips what
        // it contains. So here the bar sits in front of its background rather
        // than inside it, in a window with room to grow into.
        let root = NSView()
        let backdrop = makeBackgroundView(embedding: NSView())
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

    /// Liquid Glass on macOS 26+, the pre-Glass blurred material below that,
    /// and a solid fill under Reduce Transparency regardless of OS version.
    ///
    /// Rendering translucency at all under Reduce Transparency would produce
    /// exactly the effect the user asked the system not to produce, so that
    /// check comes first and short-circuits both material paths — see
    /// backlog T8 Tier 1 and issue #4.
    private func makeBackgroundView(embedding content: NSView) -> NSView {
        // Proportional to the icons rather than fixed. A radius tuned for 48pt
        // icons reads as a hard rectangle once the dock scales up on a large
        // display, and as an over-rounded lozenge when it scales down.
        let radius = Self.cornerRadius(forIconSize: iconSize)

        if SystemAppearance.reducesTransparency {
            return Self.solidBackground(radius: radius, embedding: content)
        }
        if #available(macOS 26, *) {
            return Self.glassBackground(radius: radius, embedding: content)
        }
        return Self.visualEffectBackground(radius: radius, embedding: content)
    }

    private static func solidBackground(radius: CGFloat, embedding content: NSView) -> NSView {
        let solid = SurfaceView(
            radius: radius, fill: .windowBackgroundColor, border: .separatorColor)
        embed(content, edgeToEdgeIn: solid)
        return solid
    }

    private static func visualEffectBackground(radius: CGFloat, embedding content: NSView) -> NSView {
        let material = NSVisualEffectView()
        material.material = .hudWindow
        material.blendingMode = .behindWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = radius
        material.layer?.masksToBounds = true

        embed(content, edgeToEdgeIn: material)
        return SystemAppearance.increasesContrast
            ? bordered(material, radius: radius) : material
    }

    /// `NSGlassEffectView` is new in macOS 26 (Tahoe) — confirmed against
    /// live Apple documentation (see PR description for sources), not
    /// assumed. Content is attached through its documented `contentView`
    /// property, which AppKit ties to the glass's bounds via Auto Layout and
    /// uses to keep the content legible as the glass adapts to what's behind
    /// it — an ordinary `addSubview` would skip that treatment.
    ///
    /// Increase Contrast's border is drawn on a plain wrapping layer instead
    /// of the glass view's own layer: `cornerRadius` is the only shape control
    /// AppKit documents for `NSGlassEffectView`, and poking at `.layer`
    /// directly on a type whose rendering AppKit otherwise manages privately
    /// is exactly the kind of assumption this issue was not supposed to ship
    /// unverified.
    @available(macOS 26, *)
    private static func glassBackground(radius: CGFloat, embedding content: NSView) -> NSView {
        let glass = NSGlassEffectView()
        // The whole documented surface of this type is `contentView`,
        // `cornerRadius`, `tintColor` and `style` — checked against
        // NSGlassEffectView.h in the macOS 26.5 SDK, after an `effectIsInteractive`
        // that #4 reported as confirmed turned out not to exist. `tintColor` is
        // deliberately left unset: the dock should take its colour from what is
        // behind it, which is the entire point of the material.
        glass.style = .regular
        glass.cornerRadius = radius

        content.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView = content

        return SystemAppearance.increasesContrast ? bordered(glass, radius: radius) : glass
    }

    private static func bordered(_ material: NSView, radius: CGFloat) -> NSView {
        let wrapper = SurfaceView(radius: radius, border: .separatorColor)
        embed(material, edgeToEdgeIn: wrapper)
        return wrapper
    }

    /// The dock's corner radius for a given icon size.
    ///
    /// Kept as a ratio of the tile rather than a constant so the shape holds at
    /// every scale. The figure comes from matching Apple's Dock at its default
    /// size by eye, which is the only reference available — issue #3 tracks
    /// measuring it properly.
    static func cornerRadius(forIconSize iconSize: CGFloat) -> CGFloat {
        (iconSize * 0.375).rounded()
    }

    /// Re-rounds the existing background rather than rebuilding it.
    ///
    /// A rebuild would restart the glass, which reads as a flash every time an
    /// app launches. Both shapes are settable in place — `NSGlassEffectView`
    /// exposes `cornerRadius` directly, everything else is layer-backed — and
    /// the Increase Contrast path wraps its glass one level down, so the search
    /// has to look inside as well as at the top.
    private func applyCornerRadius(_ radius: CGFloat) {
        guard let background else { return }

        for view in [background] + background.subviews {
            if #available(macOS 26, *), let glass = view as? NSGlassEffectView {
                glass.cornerRadius = radius
            } else if view.layer?.cornerRadius != nil, view.layer?.cornerRadius != 0 {
                view.layer?.cornerRadius = radius
            }
        }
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
        contentView = makeContentView()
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
            displayHeight: screen.frame.height,
            tileCount: elements.count - separators,
            separatorCount: separators,
            availableLength: available
        )
    }

    func updatePosition() {
        resizeAndReposition(elements: nil)
    }

    /// Whether this panel is still the right size for its display.
    ///
    /// Icon size is fixed at construction, so a display that changes resolution
    /// — or one whose configured base size changed — leaves the panel drawn at
    /// a scale that no longer suits it. Repositioning alone would move a
    /// wrongly sized dock to the right place. The presenter rebuilds instead of
    /// resizing in place, since orientation and glass are also fixed at
    /// construction and a rebuild is already the established way to change them.
    func isStale(for configuration: DockConfiguration) -> Bool {
        guard let screen = SystemDisplayProvider.screen(for: displayID) else {
            // No screen means the panel is about to be dismissed anyway.
            return false
        }

        let wanted = DockSizing.iconSize(
            base: configuration.iconSize, displayHeight: screen.frame.height)

        // Against the preference, not the size being drawn: a crowded dock is
        // drawn smaller than it prefers and is not out of date for it.
        return wanted != preferredIconSize || configuration.iconSize != baseIconSize
    }

    // MARK: - Geometry

    /// Sizes the panel to its contents, then pins it to the configured edge.
    ///
    /// Size and position are computed together on purpose: the position
    /// depends on the size, so resizing without repositioning leaves the panel
    /// misaligned against its edge.
    private func resizeAndReposition(elements: [DockElement]?) {
        guard let screen = SystemDisplayProvider.screen(for: displayID) else { return }

        if let elements {
            // Fitted here rather than at construction, because it depends on
            // how many elements there are and that changes every time an app
            // launches or quits.
            let fitted = Self.iconSize(
                for: elements, base: baseIconSize, edge: edge, on: screen)
            bar.update(elements: elements, iconSize: fitted)

            if fitted != iconSize {
                iconSize = fitted
                applyCornerRadius(Self.cornerRadius(forIconSize: fitted))
            }

            restingSize = DockBarView.size(
                for: elements, isVertical: edge.isVertical, iconSize: fitted)
            headroom = DockBarView.headroom(
                tileCount: elements.count(where: \.isTile),
                iconSize: fitted,
                maximum: bar.maximumMagnification
            )
        }

        let resting = Self.frame(for: restingSize, edge: edge, on: screen)
        let target = Self.expand(resting, by: headroom, edge: edge)

        // Only animate a move once the panel is actually visible; animating
        // from the zero rect at construction produces a slide from the corner.
        let shouldAnimate = alphaValue > 0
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
    static func frame(for size: NSSize, edge: DockEdge, on screen: NSScreen) -> NSRect {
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
                in: ScreenRect(screen.visibleFrame),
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
