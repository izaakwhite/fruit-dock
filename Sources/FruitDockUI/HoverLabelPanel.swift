import AppKit
import FruitDockCore

/// The floating name that appears beside a hovered icon, as in Apple's Dock.
///
/// A separate window rather than a subview: the name sits *outside* the dock's
/// bounds, and a subview would be clipped by the panel's rounded corners.
@MainActor
final class HoverLabelPanel: NSPanel {
    private let label = NSTextField(labelWithString: "")
    private var bubble = HoverBubbleView()

    // Measured from Apple's Dock on macOS 26, to about a point (issue #3).
    private static let horizontalPadding: CGFloat = 12.5
    private static let verticalPadding: CGFloat = 4
    /// Distance between the pointer's tip and the icon it describes.
    private static let gap: CGFloat = 8

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        // Above the dock itself, or the dock would occlude its own label.
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true  // never steal a click meant for the icon

        label.font = .systemFont(ofSize: 14)
        label.textColor = .labelColor
        label.alignment = .center

        refreshAppearance()
        alphaValue = 0
    }

    /// Rebuilds the background, which depends on the accessibility settings.
    func refreshAppearance() {
        hasShadow = GlassSurface.wantsWindowShadow
        bubble = HoverBubbleView()
        label.removeFromSuperview()
        bubble.addSubview(label)
        contentView = bubble
    }

    /// Shows `text` adjacent to `iconFrame`, which must be in screen
    /// coordinates, placed on the side away from the dock's edge.
    func show(text: String, near iconFrame: NSRect, edge: DockEdge, on screen: NSScreen) {
        label.stringValue = text

        let text = label.intrinsicContentSize
        let pointer = HoverBubbleView.pointerLength
        let body = NSSize(
            width: (text.width + Self.horizontalPadding * 2).rounded(.up),
            height: (text.height + Self.verticalPadding * 2).rounded(.up))
        // The window holds the bubble and its pointer, which is on the side
        // facing the dock.
        let size = edge.isVertical
            ? NSSize(width: body.width + pointer, height: body.height)
            : NSSize(width: body.width, height: body.height + pointer)

        var origin = switch edge {
        case .bottom: NSPoint(x: iconFrame.midX - size.width / 2, y: iconFrame.maxY + Self.gap)
        case .top:
            NSPoint(x: iconFrame.midX - size.width / 2, y: iconFrame.minY - size.height - Self.gap)
        case .left: NSPoint(x: iconFrame.maxX + Self.gap, y: iconFrame.midY - size.height / 2)
        case .right:
            NSPoint(x: iconFrame.minX - size.width - Self.gap, y: iconFrame.midY - size.height / 2)
        }

        // Keep the label on screen: a long app name beside the first or last
        // icon would otherwise run off the edge.
        let bounds = screen.visibleFrame
        origin.x = min(max(origin.x, bounds.minX + 4), bounds.maxX - size.width - 4)
        origin.y = min(max(origin.y, bounds.minY + 4), bounds.maxY - size.height - 4)

        setFrame(NSRect(origin: origin, size: size), display: true)

        // At the icon rather than the bubble's middle, which differ once the
        // bubble has been nudged back on screen.
        let tip = edge.isVertical ? iconFrame.midY - origin.y : iconFrame.midX - origin.x
        bubble.setShape(edge: edge, tip: tip)
        label.frame = NSRect(
            x: bubble.body.midX - text.width / 2, y: bubble.body.midY - text.height / 2,
            width: text.width, height: text.height)
        invalidateShadow()
        orderFrontRegardless()

        fade(to: 1)
    }

    func hide() {
        fade(to: 0)
    }

    private func fade(to alpha: CGFloat) {
        let duration = SystemAppearance.transitionDuration
        guard duration > 0 else {
            alphaValue = alpha
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            // Faster than the dock's own transitions; a label that lags the
            // cursor feels broken.
            context.duration = duration * 0.5
            animator().alphaValue = alpha
        }
    }
}

/// The label's rounded bubble, with a pointer towards the icon it names.
@MainActor
final class HoverBubbleView: NSView {
    static let pointerLength: CGFloat = 6
    private static let pointerWidth: CGFloat = 16
    private static let cornerRadius: CGFloat = 10

    private let surface = GlassSurface(
        style: .bubble, shape: .path(CGPath(rect: .zero, transform: nil)))
    private var edge: DockEdge = .bottom

    init() {
        super.init(frame: .zero)
        surface.autoresizingMask = [.width, .height]
        addSubview(surface)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The bubble without its pointer.
    var body: NSRect {
        let length = Self.pointerLength
        return switch edge {
        case .bottom: NSRect(x: 0, y: length, width: bounds.width, height: bounds.height - length)
        case .top: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - length)
        case .left: NSRect(x: length, y: 0, width: bounds.width - length, height: bounds.height)
        case .right: NSRect(x: 0, y: 0, width: bounds.width - length, height: bounds.height)
        }
    }

    /// - Parameter tip: where the pointer sits along the side facing the dock.
    func setShape(edge: DockEdge, tip: CGFloat) {
        self.edge = edge
        let along = edge.isVertical ? bounds.height : bounds.width
        // Clear of the rounded corners, where it would float free of the bubble.
        let inset = min(Self.cornerRadius + Self.pointerWidth / 2, along / 2)
        surface.frame = bounds
        surface.shape = .path(outline(tip: min(max(tip, inset), along - inset)))
    }

    /// The bubble and its pointer as one outline, since glass lights the edge
    /// of each shape it is given and would show the seam between two.
    private func outline(tip: CGFloat) -> CGPath {
        let body = body
        let bubble = CGPath(
            roundedRect: body, cornerWidth: min(Self.cornerRadius, body.width / 2),
            cornerHeight: min(Self.cornerRadius, body.height / 2), transform: nil)

        // Drawn pointing down from the origin, then turned to face the dock.
        // Narrower on a short side, which is nearly all corner: a full-width
        // pointer would overhang the curve and leave a spike at each end.
        let half = edge.isVertical ? 5 : Self.pointerWidth / 2
        let length = Self.pointerLength
        let pointer = CGMutablePath()
        // Starts inside the bubble so that the two overlap when joined.
        pointer.move(to: CGPoint(x: -half, y: 1))
        pointer.addLine(to: CGPoint(x: -half, y: 0.5))
        // Flares into the bubble and ends in a rounded tip, as Apple's does.
        pointer.addCurve(
            to: CGPoint(x: -1.8, y: 1 - length),
            control1: CGPoint(x: -half / 2, y: 0), control2: CGPoint(x: -3.6, y: -length / 2))
        pointer.addQuadCurve(
            to: CGPoint(x: 1.8, y: 1 - length), control: CGPoint(x: 0, y: -1 - length))
        pointer.addCurve(
            to: CGPoint(x: half, y: 0.5),
            control1: CGPoint(x: 3.6, y: -length / 2), control2: CGPoint(x: half / 2, y: 0))
        pointer.addLine(to: CGPoint(x: half, y: 1))
        pointer.closeSubpath()

        let (origin, angle): (CGPoint, CGFloat) = switch edge {
        case .bottom: (CGPoint(x: tip, y: body.minY), 0)
        case .top: (CGPoint(x: tip, y: body.maxY), .pi)
        case .left: (CGPoint(x: body.minX, y: tip), -.pi / 2)
        case .right: (CGPoint(x: body.maxX, y: tip), .pi / 2)
        }
        var place = CGAffineTransform(translationX: origin.x, y: origin.y).rotated(by: angle)
        guard let placed = pointer.copy(using: &place) else { return bubble }
        return bubble.union(placed)
    }
}
