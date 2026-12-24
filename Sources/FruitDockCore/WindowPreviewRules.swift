/// A window as the screen-capture API lists it.
public struct CapturableWindow: Hashable, Sendable {
    public var id: UInt32
    public var processIdentifier: Int32
    public var title: String
    public var frame: ScreenRect
    public var isOnScreen: Bool

    public init(
        id: UInt32, processIdentifier: Int32, title: String, frame: ScreenRect, isOnScreen: Bool
    ) {
        self.id = id
        self.processIdentifier = processIdentifier
        self.title = title
        self.frame = frame
        self.isOnScreen = isOnScreen
    }
}

/// Finds which capturable window a tile stands for.
///
/// The tile comes from Accessibility and the picture from ScreenCaptureKit, and
/// nothing public ties a window in one to the same window in the other. So it
/// is matched on what both report, and an ambiguous match is no match: showing
/// the contents of the wrong window is worse than showing the app's icon.
public enum WindowPreviewRules {
    public static func window(
        for tile: WindowTile, among windows: [CapturableWindow]
    ) -> CapturableWindow? {
        // Minimised windows are never on screen. Windows on other Spaces are
        // not either, which is why title alone may still not settle it.
        let candidates = windows.filter {
            $0.processIdentifier == tile.processIdentifier && !$0.isOnScreen
        }
        let titled = candidates.filter { $0.title == tile.title }
        if !tile.title.isEmpty, titled.count == 1 { return titled[0] }

        let framed = titled.filter { $0.frame == tile.frame }
        return framed.count == 1 ? framed[0] : nil
    }
}
