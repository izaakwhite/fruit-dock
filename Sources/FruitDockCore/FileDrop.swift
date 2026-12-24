import Foundation

/// What a drop does with the files dropped.
public enum FileDropAction: Equatable, Sendable {
    case open(ApplicationInfo)
    case move(into: String)
    case copy(into: String)
    case trash
}

/// What the application the files came from will allow, once the modifier keys
/// have narrowed it: Option leaves only copying, Command only moving.
public struct FileDropPermissions: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let copy = FileDropPermissions(rawValue: 1)
    public static let move = FileDropPermissions(rawValue: 2)
}

/// Where a file is, with symbolic links on the way to it resolved.
public struct FileLocation: Equatable, Sendable {
    public var path: String
    /// Identifies the volume; nil when it could not be read.
    public var volume: String?
    /// Whether this is a whole disk rather than something on one.
    public var isVolume: Bool

    public init(path: String, volume: String?, isVolume: Bool = false) {
        self.path = path
        self.volume = volume
        self.isVolume = isVolume
    }
}

/// Decides what dropping files on a tile does. Nil from any of these refuses
/// the drop, which leaves the files where they were.
public enum FileDropRules {

    /// Finder's choice: moved within a volume, copied across volumes.
    public static func action(
        for files: [FileLocation],
        into folder: FileLocation,
        permitted: FileDropPermissions
    ) -> FileDropAction? {
        guard !files.isEmpty else { return nil }

        let target = components(folder.path)
        for file in files {
            // Into itself or something inside it.
            if target.starts(with: components(file.path)) { return nil }
        }

        // Unknown counts as different: a needless copy loses nothing.
        let isSameVolume = files.allSatisfy { $0.volume != nil && $0.volume == folder.volume }
        // A disk can be copied into a folder but never moved there.
        let canMove = permitted.contains(.move) && !files.contains(where: \.isVolume)

        if canMove, isSameVolume || !permitted.contains(.copy) {
            // Already there. Finder does nothing, and moving would rename them.
            let isInPlace = files.contains { components($0.path).dropLast() == target[...] }
            return isInPlace ? nil : .move(into: folder.path)
        }
        return permitted.contains(.copy) ? .copy(into: folder.path) : nil
    }

    public static func trashAction(
        for files: [FileLocation], permitted: FileDropPermissions
    ) -> FileDropAction? {
        guard !files.isEmpty, permitted.contains(.move) else { return nil }

        let isRefused = files.contains { file in
            // Apple's Dock ejects a disk dropped here. Nothing else could be
            // meant, and trashing one certainly is not.
            file.isVolume || components(file.path).contains { $0 == ".Trash" || $0 == ".Trashes" }
        }
        return isRefused ? nil : .trash
    }

    /// A name nothing has yet, numbered as Finder does to keep both.
    public static func availableName(for name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }

        let url = URL(fileURLWithPath: "/").appendingPathComponent(name)
        let suffix = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
        let stem = String(name.dropLast(suffix.count))

        var number = 2
        while isTaken("\(stem) \(number)\(suffix)") { number += 1 }
        return "\(stem) \(number)\(suffix)"
    }

    /// Component by component, so `/a/bc` is not taken to be inside `/a/b`.
    private static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }
}
