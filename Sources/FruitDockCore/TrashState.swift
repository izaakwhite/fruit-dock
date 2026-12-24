/// Works out whether the Trash holds anything without listing it.
///
/// Listing `~/.Trash` needs Full Disk Access, and being refused looks exactly
/// like being empty. Its *metadata* is readable without any permission, and on
/// APFS a directory's link count is its number of entries plus two.
public enum TrashState {
    /// - Parameters:
    ///   - linkCount: the Trash directory's link count, nil when unreadable.
    ///   - hasFinderMetadata: whether it contains `.DS_Store`, which Finder
    ///     writes there itself and does not show as an item.
    public static func isFull(linkCount: Int?, hasFinderMetadata: Bool) -> Bool {
        guard let linkCount else { return false }
        return linkCount - 2 - (hasFinderMetadata ? 1 : 0) > 0
    }

    /// Whether to draw the dark bin.
    ///
    /// Follows the system's *icon* style, not dark mode: a Mac in dark mode
    /// with default icons keeps the light bin, as seen on a real Dock.
    ///
    /// - Parameter iconStyle: `AppleIconAppearanceTheme`, nil when never
    ///   changed. Only that case has been observed; the others go by name.
    public static func usesDarkArtwork(iconStyle: String?, isDarkMode: Bool) -> Bool {
        guard let iconStyle else { return false }
        return iconStyle.hasSuffix("Dark")
            || (iconStyle.hasSuffix("Automatic") && isDarkMode)
    }
}
