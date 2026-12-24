import Foundation

/// Reads Apple's Dock preferences, which are property lists rather than
/// anything we designed.
///
/// The values arrive in their raw plist shape — nested dictionaries of `Any` —
/// and turning that into applications is a decision, so it lives here as a pure
/// function rather than in the reader that fetches it. That is what lets every
/// malformed shape below be exercised from a literal fixture with no
/// `UserDefaults` in sight.
///
/// Structure confirmed against a real `com.apple.dock` on macOS 26: each entry
/// of `persistent-apps` and `recent-apps` is a dictionary with `tile-type` and
/// a `tile-data` dictionary, whose `file-data` holds a percent-encoded
/// `_CFURLString`. `bundle-identifier` and `file-label` sit alongside it.
public enum SystemDockPreferences {

    /// Apple's Dock's own defaults domain. Read-only: it is another app's
    /// state, and the Dock rewrites it whenever the user rearranges anything.
    public static let defaultsSuiteName = "com.apple.dock"

    public static let persistentAppsKey = "persistent-apps"
    public static let recentAppsKey = "recent-apps"
    public static let showRecentsKey = "show-recents"

    // MARK: - Recents preference

    /// What macOS does when "Show recent applications in Dock" was never
    /// touched: the key is simply absent, and the feature is on.
    public static let showsRecentApplicationsByDefault = true

    /// - Parameter stored: the raw `show-recents` value, nil when unset.
    public static func showsRecentApplications(_ stored: Bool?) -> Bool {
        stored ?? showsRecentApplicationsByDefault
    }

    // MARK: - Icon size

    public static let tileSizeKey = "tilesize"
    public static let largeSizeKey = "largesize"
    public static let magnificationKey = "magnification"

    /// The Dock's own default, used when `tilesize` has never been changed.
    public static let defaultTileSize: Double = 48

    /// The range Apple's own Dock size slider spans. A value outside it did not
    /// come from that slider, and is more likely a stale or corrupt key than an
    /// instruction worth honouring.
    public static let tileSizeRange: ClosedRange<Double> = 16...128

    /// The user's Dock icon size, as a size we can safely draw at.
    ///
    /// Seeding from this rather than a constant is the difference between a
    /// dock that matches the one already on screen and one that merely sits
    /// near it. Someone who enlarged their Dock did so because they wanted
    /// larger icons, and that intent should carry over.
    ///
    /// - Parameter stored: the raw `tilesize` value, nil when never changed.
    public static func tileSize(_ stored: Double?) -> Double {
        guard let stored, stored.isFinite else { return defaultTileSize }
        return min(max(stored, tileSizeRange.lowerBound), tileSizeRange.upperBound)
    }

    // MARK: - Auto-hide

    public static let autoHideKey = "autohide"
    public static let autoHideDelayKey = "autohide-delay"
    public static let autoHideTimeModifierKey = "autohide-time-modifier"

    /// What the Dock uses when `autohide-delay` is unset, in seconds.
    ///
    /// Apple documents neither key. These two values are the fallbacks compiled
    /// into the Dock of macOS 26.5, which were read there, so they are certain
    /// for that version and likely for its neighbours. The figures usually
    /// quoted, 0.2 and 0.5, are not what it does.
    public static let defaultAutoHideDelay: Double = 0.15

    /// What it uses for `autohide-time-modifier`: a multiplier on the length of
    /// the slide, not a duration.
    public static let defaultAutoHideTimeModifier: Double = 1

    /// Longer than anyone waits on purpose. A delay of 1000 is a common way to
    /// be rid of Apple's Dock altogether, and the people who set it are the ones
    /// most likely to want this one, which would then never appear.
    static let plausibleAutoHideRange: ClosedRange<Double> = 0...5

    public static func autoHideDelay(_ stored: Double?) -> Double {
        plausible(stored) ?? defaultAutoHideDelay
    }

    public static func autoHideTimeModifier(_ stored: Double?) -> Double {
        plausible(stored) ?? defaultAutoHideTimeModifier
    }

    private static func plausible(_ stored: Double?) -> Double? {
        stored.flatMap { plausibleAutoHideRange.contains($0) ? $0 : nil }
    }

    // MARK: - Tiles

    /// Applications named by an array of Dock tiles, in Dock order.
    ///
    /// Every failure is a skip rather than a throw. This data belongs to
    /// another process and is written by versions of macOS we have not seen;
    /// one unrecognised tile must cost that tile, not the whole import.
    ///
    /// - Parameter isInstalled: whether a bundle is still present at a path.
    ///   The Dock keeps tiles for applications that have since been deleted,
    ///   and importing one produces an icon that cannot draw and a click that
    ///   cannot launch. Injected rather than read here so the domain layer
    ///   stays free of the filesystem.
    public static func applications(
        fromTiles tiles: [Any],
        isInstalled: (String) -> Bool = { _ in true }
    ) -> [ApplicationInfo] {
        var seen = Set<String>()
        var applications: [ApplicationInfo] = []

        for tile in tiles {
            guard let application = self.application(fromTile: tile),
                  isInstalled(application.path),
                  seen.insert(application.bundleIdentifier).inserted
            else { continue }

            applications.append(application)
        }
        return applications
    }

    /// One tile, or nil when it does not describe an application we can open.
    // MARK: - Folders

    public static let persistentOthersKey = "persistent-others"

    /// Tile type Apple uses for a pinned folder. Anything else in
    /// `persistent-others` — a pinned file, a URL — is not a stack and is
    /// skipped rather than guessed at.
    public static let directoryTileType = "directory-tile"

    /// Folders pinned to the Dock, in Dock order.
    ///
    /// Skips on failure for the same reason as `applications`: this data is
    /// another process's, and one tile we cannot read must cost that tile
    /// rather than the whole import.
    ///
    /// - Parameter exists: whether something is still present at a path. A
    ///   folder can be deleted while its tile remains, and a stack that opens
    ///   onto nothing is worse than no stack.
    public static func folders(
        fromTiles tiles: [Any],
        exists: (String) -> Bool = { _ in true }
    ) -> [DockFolder] {
        var seen = Set<String>()
        var folders: [DockFolder] = []

        for tile in tiles {
            guard let folder = folder(fromTile: tile),
                  exists(folder.path),
                  seen.insert(folder.path).inserted
            else { continue }

            folders.append(folder)
        }
        return folders
    }

    static func folder(fromTile tile: Any) -> DockFolder? {
        guard let tile = tile as? [String: Any],
              // Only directory tiles. `persistent-others` also carries pinned
              // files and URLs, which are not stacks.
              tile["tile-type"] as? String == directoryTileType,
              let tileData = tile["tile-data"] as? [String: Any],
              let fileData = tileData["file-data"] as? [String: Any],
              let urlString = fileData["_CFURLString"] as? String,
              let path = filePath(from: urlString)
        else { return nil }

        return DockFolder(
            name: folderName(fromTileData: tileData, path: path),
            path: path,
            displayAs: DockFolder.DisplayStyle.from(tileData["displayas"] as? Int),
            showAs: DockFolder.ViewStyle.from(tileData["showas"] as? Int),
            arrangement: DockFolder.Arrangement.from(tileData["arrangement"] as? Int)
        )
    }

    /// The Dock's own label, falling back to the folder's name on disk.
    ///
    /// The path is percent-decoded and carries a trailing slash, so the last
    /// component is taken after that slash is removed — otherwise every folder
    /// would be named the empty string.
    private static func folderName(fromTileData tileData: [String: Any], path: String) -> String {
        if let label = tileData["file-label"] as? String, !label.isEmpty {
            return label
        }
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        let last = trimmed.split(separator: "/").last.map(String.init) ?? ""
        return last.isEmpty ? "Folder" : last
    }

    // MARK: - Applications

    static func application(fromTile tile: Any) -> ApplicationInfo? {
        guard let tile = tile as? [String: Any],
              let tileData = tile["tile-data"] as? [String: Any],
              let fileData = tileData["file-data"] as? [String: Any],
              let urlString = fileData["_CFURLString"] as? String,
              let path = filePath(from: urlString)
        else { return nil }

        return ApplicationInfo(
            bundleIdentifier: identifier(fromTileData: tileData, path: path),
            name: name(fromTileData: tileData, path: path),
            path: path
        )
    }

    /// Turns `file:///Applications/Prime%20Video.app/` into
    /// `/Applications/Prime Video.app`.
    ///
    /// `URL` is used for the percent-decoding, which hand-rolled string
    /// surgery gets wrong on exactly the applications with spaces in their
    /// names. It parses far more than file URLs, though — a bare string comes
    /// back as a schemeless URL rather than nil — so the scheme is checked
    /// explicitly.
    static func filePath(from urlString: String) -> String? {
        guard let url = URL(string: urlString), url.scheme == "file" else { return nil }

        let path = url.path
        return path.isEmpty ? nil : path
    }

    /// Prefers the Dock's own record of the bundle identifier, which every
    /// tile on a current macOS carries.
    ///
    /// Falls back to the path when it is missing. Identity has to be unique
    /// and stable — it is what deduplication and pinning key on — and the path
    /// is both, while a guess derived from the app's name could collide with a
    /// real identifier. Launching works from the path regardless.
    static func identifier(fromTileData tileData: [String: Any], path: String) -> String {
        guard let identifier = tileData["bundle-identifier"] as? String,
              !identifier.isEmpty
        else { return path }

        return identifier
    }

    static func name(fromTileData tileData: [String: Any], path: String) -> String {
        if let label = tileData["file-label"] as? String, !label.isEmpty {
            return label
        }

        let component = path.split(separator: "/").last.map(String.init) ?? path
        return component.hasSuffix(".app") ? String(component.dropLast(4)) : component
    }
}
