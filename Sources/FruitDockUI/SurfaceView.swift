import AppKit

/// The outline of a surface: the usual rounded rectangle, or any path.
enum SurfaceShape {
    case rounded(CGFloat)
    /// In the surface's own coordinates, origin bottom-left. Unlike a radius it
    /// does not follow the view's size, so set it again after a resize.
    case path(CGPath)
}

/// A shaped, optionally filled and bordered backdrop that follows the theme.
///
/// A layer stores a resolved `CGColor`, which stays as it was when the user
/// switches between light and dark. `updateLayer` runs again on that change,
/// with the new appearance current, so the colours are resolved here instead.
@MainActor
final class SurfaceView: NSView {
    var shape: SurfaceShape {
        didSet { needsDisplay = true }
    }
    private let fill: NSColor?
    private let border: NSColor?
    private let outline = CAShapeLayer()

    init(shape: SurfaceShape, fill: NSColor? = nil, border: NSColor? = nil) {
        self.shape = shape
        self.fill = fill
        self.border = border
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(outline)
    }

    convenience init(radius: CGFloat, fill: NSColor? = nil, border: NSColor? = nil) {
        self.init(shape: .rounded(radius), fill: fill, border: border)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Decoration only; whatever it is laid over still gets the click.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        // A bare sublayer animates every change by itself, which would leave
        // the outline trailing behind the window it belongs to.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        switch shape {
        case .rounded(let radius):
            // The layer's own border rather than a path, because it follows a
            // resize without being redrawn, and magnification resizes the dock
            // on every frame.
            layer?.cornerRadius = radius
            layer?.backgroundColor = fill?.cgColor
            layer?.borderColor = border?.cgColor
            layer?.borderWidth = border == nil ? 0 : 1
            outline.path = nil
        case .path(let path):
            layer?.backgroundColor = nil
            layer?.borderWidth = 0
            outline.path = path
            outline.fillColor = fill?.cgColor
            outline.strokeColor = border?.cgColor
            // Doubled and cut back to the shape, because a stroke straddles its
            // path and the outer half would fall outside the window.
            outline.lineWidth = border == nil ? 0 : 2
            let mask = CAShapeLayer()
            mask.path = path
            outline.mask = mask
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
