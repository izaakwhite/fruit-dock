import AppKit
import FruitDockCore
import QuickLookThumbnailing

/// Lists folders with `FileManager`, off the main thread.
@MainActor
final class SystemFolderReader: FolderReading {
    func contents(ofFolderAtPath path: String) async -> [StackItem]? {
        await withCheckedContinuation { continuation in
            // A queue of its own rather than a task: this blocks for as long as
            // macOS shows its permission dialog, and Swift's threads are few.
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.list(path))
            }
        }
    }

    private nonisolated static func list(_ path: String) -> [StackItem]? {
        let keys: Set<URLResourceKey> = [
            .localizedNameKey, .isDirectoryKey, .isPackageKey, .localizedTypeDescriptionKey,
            .addedToDirectoryDateKey, .contentModificationDateKey, .creationDateKey,
        ]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: path, isDirectory: true),
            includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        else { return nil }

        return urls.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return StackItem(
                name: values?.localizedName ?? url.lastPathComponent,
                path: url.path,
                isFolder: values?.isDirectory == true && values?.isPackage != true,
                kind: values?.localizedTypeDescription ?? "",
                dateAdded: values?.addedToDirectoryDate,
                dateModified: values?.contentModificationDate,
                dateCreated: values?.creationDate)
        }
    }
}

/// Pictures of the things in a stack.
@MainActor
enum StackArtwork {
    static func icon(for item: StackItem) -> NSImage {
        NSWorkspace.shared.icon(forFile: item.path)
    }

    /// The largest a dock icon gets on a Retina display.
    private nonisolated static let resolution = 128.0

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    /// The file's own contents, or nil when its icon says as much.
    static func thumbnail(for item: StackItem) async -> NSImage? {
        // Quick Look opens what it is given. For a folder that would be reading
        // one nobody clicked.
        guard !item.isFolder else { return nil }

        let key = "\(item.path)|\(item.dateModified?.timeIntervalSince1970 ?? 0)" as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let picture = await generate(item.path) else { return nil }

        let image = NSImage(cgImage: picture, size: .zero)
        cache.setObject(image, forKey: key)
        return image
    }

    private nonisolated static func generate(_ path: String) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: path),
            size: CGSize(width: resolution, height: resolution), scale: 2,
            representationTypes: .thumbnail)
        // Framed like a document, as Finder and the Dock draw them.
        request.iconMode = true
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            .cgImage
    }

    /// The item that leads to Finder: an arrow on a dark disc.
    ///
    /// The arrow is the Dock's own, read from where it is installed, with a
    /// system symbol should it ever move.
    static let finder = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
        let path = "/System/Library/CoreServices/Dock.app/Contents/Resources/openinfinder64@2x.png"
        guard let arrow = NSImage(contentsOfFile: path)
            ?? NSImage(
                systemSymbolName: "arrowshape.turn.up.right.fill", accessibilityDescription: nil)
        else { return true }

        let disc = rect.insetBy(dx: rect.width * 0.08, dy: rect.height * 0.08)
        NSColor(white: 0.25, alpha: 0.85).setFill()
        NSBezierPath(ovalIn: disc).fill()

        // The artwork is black on clear, and is white in the Dock.
        let white = NSImage(size: arrow.size, flipped: false) { bounds in
            arrow.draw(in: bounds)
            NSColor.white.setFill()
            bounds.fill(using: .sourceAtop)
            return true
        }
        white.draw(in: disc)
        return true
    }
}

/// Reports when something is added to or removed from a folder.
///
/// Opening a folder can raise the same permission question as reading it, so
/// this is only for folders that have just been read.
@MainActor
final class FolderWatch {
    private let source: any DispatchSourceFileSystemObject

    init?(path: String, onChange: @escaping @MainActor () -> Void) {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }

        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { MainActor.assumeIsolated(onChange) }
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }

    deinit { source.cancel() }
}
