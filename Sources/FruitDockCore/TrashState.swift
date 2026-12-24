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
}
