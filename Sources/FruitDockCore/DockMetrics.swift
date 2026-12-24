/// The proportions of a dock bar, as fractions of its icon size.
///
/// Measured from Apple's Dock on macOS 26 at a 48pt tile and checked against a
/// second sample near 45pt, to about a point. Fractions because the real Dock
/// shrinks its gaps along with its icons; fixed gaps only match at one size.
///
/// In the domain rather than the view because the dock's *length* has to be
/// known before it can be decided whether it fits — and a dock that does not
/// fit its display is the thing that most needs deciding about.
public struct DockMetrics: Equatable, Sendable {
    /// Gap between adjacent tiles.
    public var spacingRatio: Double
    /// Inset from the bar's edge to the tiles, on every side. The running
    /// indicator sits inside it, so it needs no room of its own.
    public var paddingRatio: Double
    /// A separator occupies far less room than a tile.
    public var separatorRatio: Double
    public var cornerRadiusRatio: Double

    public init(
        spacingRatio: Double = 1.0 / 12,
        paddingRatio: Double = 0.2,
        separatorRatio: Double = 0.38,
        cornerRadiusRatio: Double = 0.43
    ) {
        self.spacingRatio = spacingRatio
        self.paddingRatio = paddingRatio
        self.separatorRatio = separatorRatio
        self.cornerRadiusRatio = cornerRadiusRatio
    }

    public static let `default` = DockMetrics()

    public func spacing(iconSize: Double) -> Double { Self.crisp(iconSize * spacingRatio) }
    public func padding(iconSize: Double) -> Double { Self.crisp(iconSize * paddingRatio) }
    public func separatorExtent(iconSize: Double) -> Double {
        Self.crisp(iconSize * separatorRatio)
    }
    public func cornerRadius(iconSize: Double) -> Double {
        Self.crisp(iconSize * cornerRadiusRatio)
    }

    /// Down to the half point, which is a whole pixel on a Retina display.
    /// Down rather than nearest because that is what adds up to the length
    /// Apple's Dock measures at 45pt.
    private static func crisp(_ value: Double) -> Double { (value * 2).rounded(.down) / 2 }

    /// How long a bar holding these elements would be, along its long axis.
    ///
    /// - Parameters:
    ///   - tileCount: elements drawn at full icon size.
    ///   - separatorCount: elements drawn as separators instead.
    public func length(tileCount: Int, separatorCount: Int = 0, iconSize: Double) -> Double {
        let total = tileCount + separatorCount
        guard total > 0 else { return iconSize }

        return padding(iconSize: iconSize) * 2
            + Double(tileCount) * iconSize
            + Double(separatorCount) * separatorExtent(iconSize: iconSize)
            + Double(total - 1) * spacing(iconSize: iconSize)
    }

    /// The bar's other dimension, which depends only on the icon size.
    public func breadth(iconSize: Double) -> Double {
        padding(iconSize: iconSize) * 2 + iconSize
    }
}
