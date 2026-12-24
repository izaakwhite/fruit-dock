/// Decides how large a dock's icons are.
///
/// The rule is Apple's: the size the user chose, on every display, shrunk only
/// when the dock would otherwise not fit. This used to scale the size by the
/// display's height as well, which made the dock on an external monitor visibly
/// larger than Apple's own would be there.
public enum DockSizing {
    public static let minimumIconSize: Double = 24
    public static let maximumIconSize: Double = 128

    /// The largest share of a display's length the dock may occupy.
    ///
    /// Bracketed by measurement on a 1440pt display: Apple's Dock settled at
    /// 1366pt, and one point more per icon, about 1390pt, was refused.
    public static let maximumLengthFraction: Double = 0.95

    /// The size asked for, before considering whether the dock fits.
    public static func iconSize(base: Double) -> Double {
        // Whole points, because a fractional icon renders blurry on a display
        // whose backing scale does not divide it evenly.
        base.rounded().clamped(to: minimumIconSize...maximumIconSize)
    }

    /// The largest size up to `base` at which the dock fits.
    ///
    /// - Parameters:
    ///   - availableLength: the display's extent along the dock's long axis —
    ///     width for a horizontal dock, height for a vertical one.
    public static func iconSize(
        base: Double,
        tileCount: Int,
        separatorCount: Int = 0,
        availableLength: Double,
        metrics: DockMetrics = .default
    ) -> Double {
        let preferred = iconSize(base: base)
        // A display can report no size at all while it is being reconfigured.
        guard tileCount > 0, availableLength > 0 else { return preferred }

        let budget = availableLength * maximumLengthFraction

        // Stepped rather than solved: every gap is rounded to a whole pixel, so
        // the length has no exact inverse, and there are at most 104 steps.
        var size = preferred
        while size > minimumIconSize,
              metrics.length(
                tileCount: tileCount, separatorCount: separatorCount, iconSize: size) > budget {
            size -= 1
        }
        return size
    }
}

extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
