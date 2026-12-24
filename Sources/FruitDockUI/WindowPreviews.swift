import AppKit
import FruitDockCore
import ScreenCaptureKit

/// Pictures of minimised windows, for users who turned them on.
///
/// Kept in memory only, for as long as the window is minimised, and dropped the
/// moment the setting goes off: these are other applications' contents.
///
/// Nothing here can cause a permission dialog. ScreenCaptureKit shows one if
/// called without consent, so it is never called until consent exists.
@MainActor
final class WindowPreviews {
    /// Called when a picture has arrived.
    var onChange: () -> Void = {}

    var isEnabled = false {
        didSet { if !isEnabled { clear() } }
    }

    private var images: [WindowTile: NSImage] = [:]
    /// Tiles already tried, so one that cannot be captured is not retried on
    /// every app switch.
    private var attempted: Set<WindowTile> = []

    static var isPermitted: Bool { CGPreflightScreenCaptureAccess() }

    /// Asks for Screen Recording. Only ever called from the menu.
    static func requestPermission() {
        guard !CGRequestScreenCaptureAccess() else { return }
        // macOS shows its own dialog only the first time.
        SystemSettings.open(.screenRecordingPrivacy)
    }

    func image(for tile: WindowTile) -> NSImage? { images[tile] }

    /// Captures whatever is newly minimised and forgets what no longer is.
    func update(for elements: [DockElement]) {
        guard isEnabled, Self.isPermitted else {
            clear()
            return
        }
        let tiles = Set(elements.compactMap { element -> WindowTile? in
            if case .minimizedWindow(let tile) = element { return tile }
            return nil
        })
        images = images.filter { tiles.contains($0.key) }
        attempted.formIntersection(tiles)

        let wanted = tiles.subtracting(attempted)
        guard !wanted.isEmpty else { return }
        attempted.formUnion(wanted)

        Task { [weak self] in
            let captured = await Self.capture(wanted)
            // The setting or the window may have changed in the meantime.
            guard let self, self.isEnabled else { return }
            for (tile, image) in captured where self.attempted.contains(tile) {
                self.images[tile] = NSImage(cgImage: image, size: .zero)
            }
            if !captured.isEmpty { self.onChange() }
        }
    }

    private func clear() {
        images = [:]
        attempted = []
    }

    /// Longest side in pixels: the largest dock icon on a Retina display.
    private nonisolated static let resolution = 256.0

    private nonisolated static func capture(
        _ tiles: Set<WindowTile>
    ) async -> [WindowTile: CGImage] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(
            true, onScreenWindowsOnly: false)
        else { return [:] }

        let windows = content.windows.map {
            CapturableWindow(
                id: $0.windowID,
                processIdentifier: $0.owningApplication?.processID ?? 0,
                title: $0.title ?? "",
                frame: ScreenRect($0.frame),
                isOnScreen: $0.isOnScreen)
        }

        var images: [WindowTile: CGImage] = [:]
        for tile in tiles {
            guard let match = WindowPreviewRules.window(for: tile, among: windows),
                  let window = content.windows.first(where: { $0.windowID == match.id }),
                  window.frame.width > 0, window.frame.height > 0
            else { continue }

            let scale = resolution / max(window.frame.width, window.frame.height)
            let configuration = SCStreamConfiguration()
            configuration.width = max(Int(window.frame.width * scale), 1)
            configuration.height = max(Int(window.frame.height * scale), 1)
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true

            images[tile] = try? await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window),
                configuration: configuration)
        }
        return images
    }
}
