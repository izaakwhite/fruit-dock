import AppKit
import FruitDockCore

/// Moves, copies and trashes files off the main thread: a copy between volumes
/// can take minutes, and the dock must go on working meanwhile.
@MainActor
final class FileOperations: FileOperating {
    private let queue = DispatchQueue(label: "fruit-dock.files", qos: .userInitiated)
    private let moveToTrash: @Sendable (URL) throws -> Void
    private let reportFailure: @MainActor (_ summary: String, _ detail: String) -> Void

    /// - Parameter moveToTrash: replaced in tests, which must not touch the
    ///   user's Trash.
    init(
        moveToTrash: @escaping @Sendable (URL) throws -> Void = {
            // Recoverable by definition: it throws, rather than deleting, where
            // a volume has no Trash.
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        },
        reportFailure: @escaping @MainActor (String, String) -> Void = FileOperations.showAlert
    ) {
        self.moveToTrash = moveToTrash
        self.reportFailure = reportFailure
    }

    func location(of path: String) -> FileLocation {
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.volumeURLKey, .isVolumeKey])
        // Only the folders on the way are resolved: moving a link moves the
        // link, not what it points to.
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let isLink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink
        let resolved = isLink == true
            ? parent.appendingPathComponent(url.lastPathComponent) : url.resolvingSymlinksInPath()
        return FileLocation(
            path: resolved.path, volume: values?.volume?.path, isVolume: values?.isVolume ?? false)
    }

    func transfer(
        _ files: [String], into folder: String, copying: Bool, completion: @escaping () -> Void
    ) {
        run(files, failure: copying ? "copied" : "moved", completion: completion) { source in
            try Self.transfer(source, into: URL(fileURLWithPath: folder), copying: copying)
        }
    }

    func trash(_ files: [String], completion: @escaping () -> Void) {
        run(files, failure: "moved to the Trash", completion: completion, operation: moveToTrash)
    }

    private func run(
        _ files: [String], failure: String, completion: @escaping () -> Void,
        operation: @escaping @Sendable (URL) throws -> Void
    ) {
        // Runs back on the main actor, where it came from.
        nonisolated(unsafe) let completion = completion

        // Held on its own: a failure must be reported even if this has gone.
        let reportFailure = reportFailure

        queue.async {
            var problems: [String] = []
            for file in files {
                let url = URL(fileURLWithPath: file)
                do { try operation(url) } catch {
                    problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async { [problems] in
                MainActor.assumeIsolated {
                    completion()
                    guard !problems.isEmpty else { return }
                    reportFailure(
                        "Some items could not be \(failure).", problems.joined(separator: "\n"))
                }
            }
        }
    }

    /// Both `moveItem` and `copyItem` refuse an existing destination, so a name
    /// taken between choosing it and using it is retried rather than replaced.
    private nonisolated static func transfer(
        _ source: URL, into folder: URL, copying: Bool
    ) throws {
        for attempt in 1... {
            let name = FileDropRules.availableName(for: source.lastPathComponent) { name in
                // Unlike `fileExists`, this sees a link whose target has gone.
                let path = folder.appendingPathComponent(name).path
                return (try? FileManager.default.attributesOfItem(atPath: path)) != nil
            }
            let destination = folder.appendingPathComponent(name)
            do {
                if copying {
                    try FileManager.default.copyItem(at: source, to: destination)
                } else {
                    try FileManager.default.moveItem(at: source, to: destination)
                }
                return
            } catch CocoaError.fileWriteFileExists where attempt < 5 {
                continue
            }
        }
    }

    private static func showAlert(_ summary: String, _ detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = summary
        alert.informativeText = detail
        // An accessory app is never in front, and its alert would open behind.
        NSApp.activate()
        alert.runModal()
    }
}
