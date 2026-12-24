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
        hasShadow = true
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

    /// Rebuilds the background, which depends on Reduce Transparency.
    func refreshAppearance() {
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
///
/// Not glass, unlike the dock: `NSGlassEffectView` only draws rounded
/// rectangles, and the pointer is what makes this read as Apple's label.
@MainActor
final class HoverBubbleView: NSView {
    static let pointerLength: CGFloat = 6
    private static let pointerWidth: CGFloat = 14
    private static let cornerRadius: CGFloat = 10

    private let material: NSVisualEffectView?
    private var edge: DockEdge = .bottom
    private var tip: CGFloat = 0

    init() {
        material = SystemAppearance.reducesTransparency ? nil : NSVisualEffectView()
        super.init(frame: .zero)
        guard let material else { return }
        material.material = .toolTip
        material.blendingMode = .behindWindow
        material.state = .active
        material.autoresizingMask = [.width, .height]
        addSubview(material)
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
        self.tip = min(max(tip, inset), along - inset)

        needsDisplay = true
        guard let material else { return }
        material.frame = bounds
        let paths = shape
        material.maskImage = NSImage(size: bounds.size, flipped: false) { _ in
            NSColor.black.setFill()
            paths.forEach { $0.fill() }
            return true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard material == nil else { return }
        NSColor.windowBackgroundColor.setFill()
        shape.forEach { $0.fill() }
    }

    /// Two paths filled in turn: as one, their overlap could cancel out.
    private var shape: [NSBezierPath] {
        let body = body
        let half = Self.pointerWidth / 2
        let points: [NSPoint] = switch edge {
        case .bottom: [
            NSPoint(x: tip - half, y: body.minY), NSPoint(x: tip, y: 0),
            NSPoint(x: tip + half, y: body.minY),
        ]
        case .top: [
            NSPoint(x: tip - half, y: body.maxY), NSPoint(x: tip, y: bounds.maxY),
            NSPoint(x: tip + half, y: body.maxY),
        ]
        case .left: [
            NSPoint(x: body.minX, y: tip - half), NSPoint(x: 0, y: tip),
            NSPoint(x: body.minX, y: tip + half),
        ]
        case .right: [
            NSPoint(x: body.maxX, y: tip - half), NSPoint(x: bounds.maxX, y: tip),
            NSPoint(x: body.maxX, y: tip + half),
        ]
        }
        let pointer = NSBezierPath()
        pointer.move(to: points[0])
        pointer.line(to: points[1])
        pointer.line(to: points[2])
        pointer.close()

        return [
            NSBezierPath(
                roundedRect: body, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius),
            pointer,
        ]
    }
}
