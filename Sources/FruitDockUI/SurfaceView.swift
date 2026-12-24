import AppKit

/// A rounded, optionally filled and bordered backdrop that follows the theme.
///
/// A layer stores a resolved `CGColor`, which stays as it was when the user
/// switches between light and dark. `updateLayer` runs again on that change,
/// with the new appearance current, so the colours are resolved here instead.
@MainActor
final class SurfaceView: NSView {
    private let fill: NSColor?
    private let border: NSColor?

    init(radius: CGFloat, fill: NSColor? = nil, border: NSColor? = nil) {
        self.fill = fill
        self.border = border
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.masksToBounds = true
        layer?.borderWidth = border == nil ? 0 : 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fill?.cgColor
        layer?.borderColor = border?.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
