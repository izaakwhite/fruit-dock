import Foundation

/// One thing inside a pinned folder, as its stack shows it.
public struct StackItem: Equatable, Sendable, Identifiable {
    /// As Finder shows it, which may leave the extension out.
    public var name: String
    public var path: String
    /// A folder to look inside, which an application or other package is not.
    public var isFolder: Bool
    public var kind: String
    public var dateAdded: Date?
    public var dateModified: Date?
    public var dateCreated: Date?

    public var id: String { path }

    public init(
        name: String,
        path: String,
        isFolder: Bool = false,
        kind: String = "",
        dateAdded: Date? = nil,
        dateModified: Date? = nil,
        dateCreated: Date? = nil
    ) {
        self.name = name
        self.path = path
        self.isFolder = isFolder
        self.kind = kind
        self.dateAdded = dateAdded
        self.dateModified = dateModified
        self.dateCreated = dateCreated
    }
}

/// What opening a pinned folder shows, and in what order.
public enum FolderStack {

    /// How an opened stack is actually drawn, once "automatic" is settled.
    public enum Style: Equatable, Sendable {
        case fan, grid, list
    }

    /// - Parameter fanCapacity: how many items a fan has room for here.
    public static func style(
        for requested: DockFolder.ViewStyle,
        itemCount: Int,
        fanCapacity: Int,
        edge: DockEdge
    ) -> Style {
        // A fan climbs away from a dock beneath it. Apple's Dock does not offer
        // one from the side of the screen either.
        let canFan = edge == .bottom && fanCapacity > 0
        return switch requested {
        case .list: .list
        case .grid: .grid
        case .fan: canFan ? .fan : .grid
        case .automatic: canFan && itemCount <= fanCapacity ? .fan : .grid
        }
    }

    /// Dates run newest first, so that the newest item is the one nearest the
    /// dock, and on top of the pile the tile draws.
    public static func ordered(
        _ items: [StackItem], by arrangement: DockFolder.Arrangement
    ) -> [StackItem] {
        // Ties fall back to the name, and names alike to the path: directory
        // listings come in no particular order, and a stack must not reshuffle.
        func byName(_ a: StackItem, _ b: StackItem) -> Bool {
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.path < b.path : order == .orderedAscending
        }
        func newestFirst(_ date: KeyPath<StackItem, Date?>) -> [StackItem] {
            items.sorted { a, b in
                let first = a[keyPath: date] ?? .distantPast
                let second = b[keyPath: date] ?? .distantPast
                return first == second ? byName(a, b) : first > second
            }
        }

        return switch arrangement {
        case .name: items.sorted(by: byName)
        case .dateAdded: newestFirst(\.dateAdded)
        case .dateModified: newestFirst(\.dateModified)
        case .dateCreated: newestFirst(\.dateCreated)
        case .kind:
            items.sorted { a, b in
                let order = a.kind.localizedStandardCompare(b.kind)
                return order == .orderedSame ? byName(a, b) : order == .orderedAscending
            }
        }
    }

    /// What the item leading to Finder says, in Apple's words.
    public static func finderLabel(hiddenCount: Int) -> String {
        hiddenCount > 0 ? "\(hiddenCount) More in Finder" : "Open in Finder"
    }

    /// Whether a list may look inside `path` when its submenu opens.
    ///
    /// A submenu opens on hovering, and macOS asks permission the first time
    /// certain folders are read. A pointer passing over "Documents" must not
    /// be what raises that question, so those are left for Finder to open.
    ///
    /// - Parameter stackPath: the folder the user did click. Once it has been
    ///   read, everything inside it is covered by the same answer.
    public static func canListOnHover(
        _ path: String, inStackAt stackPath: String, home: String
    ) -> Bool {
        let guarded = [
            "Desktop", "Documents", "Downloads", "Library", "Pictures", "Music", "Movies",
        ].map { home + "/" + $0 } + ["/Volumes"]

        func contains(_ folder: String, _ path: String) -> Bool {
            path == folder || path.hasPrefix(folder + "/")
        }
        return !guarded.contains { contains($0, path) && !contains($0, stackPath) }
    }
}
