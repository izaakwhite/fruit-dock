import AppKit
import SwiftUI

/// A Liquid Glass backdrop of any shape, for the dock and what floats near it.
///
/// Put it behind the content rather than around it: glass clips and recolours
/// what it contains, and icons have to stay crisp and be able to grow past the
/// edge.
///
/// Glass on macOS 26, a blurred material before that, and a solid fill under
/// Reduce Transparency on either. The choice is made once, so rebuild the
/// surface when an accessibility setting changes (backlog T8).
@MainActor
final class GlassSurface: NSView {
    enum Style {
        /// The dock itself: lets most of the wallpaper through.
        case dock
        /// Labels and popovers: nearly opaque, so text on it stays readable.
        case bubble
    }

    var shape: SurfaceShape {
        didSet { applyShape() }
    }

    private let material: NSView?
    private let finish: SurfaceView

    init(
        style: Style, shape: SurfaceShape,
        reducesTransparency: Bool = SystemAppearance.reducesTransparency,
        increasesContrast: Bool = SystemAppearance.increasesContrast
    ) {
        self.shape = shape

        // Not `separatorColor`, which is fainter than the ordinary rim.
        let border = increasesContrast ? NSColor.secondaryLabelColor : nil
        if reducesTransparency {
            material = nil
            finish = SurfaceView(
                shape: shape, fill: .windowBackgroundColor, border: border ?? .separatorColor)
        } else if #available(macOS 26, *) {
            material = Self.glass(shape)
            finish = SurfaceView(
                shape: shape, fill: style.fill, border: border ?? style.rim)
        } else {
            material = Self.blur(style)
            finish = SurfaceView(shape: shape, border: border)
        }

        super.init(frame: .zero)
        for view in [material, finish].compactMap({ $0 }) {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        applyShape()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Whether a window showing one of these should have the system's shadow.
    ///
    /// Apple's Dock and its label darken the wallpaper around them by at most
    /// two levels in 255, which is to say they cast none. The window's own
    /// would also be cut from the icons, since glass is not part of the
    /// window's drawn contents. Without glass there is no lit edge to set the
    /// dock apart, so there the shadow stays.
    static var wantsWindowShadow: Bool {
        guard !SystemAppearance.reducesTransparency else { return true }
        if #available(macOS 26, *) { return false }
        return true
    }

    // MARK: - Materials

    @available(macOS 26, *)
    private static func glass(_ shape: SurfaceShape) -> NSView {
        switch shape {
        case .rounded:
            let glass = NSGlassEffectView()
            glass.style = .clear
            return glass
        case .path(let path):
            // `NSGlassEffectView` only draws rounded rectangles. SwiftUI's
            // glass is the same material and takes any shape.
            let host = NSHostingView(rootView: ShapedGlass(path: Path(path)))
            // Or it would push its own size onto the window.
            host.sizingOptions = []
            host.safeAreaRegions = []
            return host
        }
    }

    private static func blur(_ style: Style) -> NSView {
        let blur = NSVisualEffectView()
        blur.material = style == .dock ? .hudWindow : .toolTip
        blur.blendingMode = .behindWindow
        // This app is never frontmost, and the default follows the window.
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.masksToBounds = true
        return blur
    }

    // MARK: - Shape

    private func applyShape() {
        finish.shape = shape

        if #available(macOS 26, *) {
            switch shape {
            case .rounded(let radius):
                (material as? NSGlassEffectView)?.cornerRadius = radius
            case .path(let path):
                (material as? NSHostingView<ShapedGlass>)?.rootView.path = Path(path)
            }
        }
        guard let blur = material as? NSVisualEffectView else { return }
        switch shape {
        case .rounded(let radius):
            blur.maskImage = nil
            blur.layer?.cornerRadius = radius
        case .path(let path):
            blur.layer?.cornerRadius = 0
            guard !bounds.isEmpty else { return }
            blur.maskImage = NSImage(size: bounds.size, flipped: false) { _ in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.addPath(path)
                context.fillPath()
                return true
            }
        }
    }
}

// MARK: - Finish

/// What Apple's own surfaces have over the public material, measured on macOS
/// 26 in dark mode by comparing the same wallpaper with and without the Dock in
/// front of it. There was no light-mode sample, so light uses the material as
/// it comes, with the lit edge and the bubble's colour set by eye.
private extension GlassSurface.Style {
    /// Laid over clear glass to bring it to Apple's colour.
    ///
    /// The dock needs only a little dimming: untouched, the glass came out 12
    /// levels in 255 too bright. This is not done with the glass's `tintColor`
    /// because that makes clear glass brighter even when the tint is black.
    ///
    /// Bubbles need most of the wallpaper hidden. Regular glass comes close in
    /// colour, but decides for itself between light and dark from what is
    /// behind it: in light mode, over a dark wallpaper, it turned black under
    /// black text.
    var fill: NSColor {
        NSColor(name: nil) { [self] appearance in
            switch self {
            case .dock: NSColor(white: 0, alpha: appearance.isDark ? 0.12 : 0)
            case .bubble: NSColor(white: appearance.isDark ? 0.11 : 0.96, alpha: 0.65)
            }
        }
    }

    /// The bright line around the Dock, a point wide and the same on every
    /// side. The public glass draws none here, and Apple's label has none.
    var rim: NSColor? {
        guard self == .dock else { return nil }
        return NSColor(name: nil) { appearance in
            NSColor(white: 1, alpha: appearance.isDark ? 0.17 : 0.4)
        }
    }
}

private extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

// MARK: - SwiftUI glass

@available(macOS 26, *)
private struct ShapedGlass: View {
    var path: Path

    var body: some View {
        Color.clear.glassEffect(.clear, in: Outline(path: path))
    }

    private struct Outline: Shape {
        let path: Path

        /// SwiftUI measures from the top, AppKit from the bottom.
        func path(in rect: CGRect) -> Path {
            path.applying(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.height))
        }
    }
}
