import Testing
@testable import FruitDockCore

@Suite("Window preview matching")
@MainActor
struct WindowPreviewRulesTests {
    let home = ScreenRect(x: 100, y: 80, width: 600, height: 400)
    let elsewhere = ScreenRect(x: 300, y: 200, width: 600, height: 400)

    func tile(_ title: String, frame: ScreenRect? = nil) -> WindowTile {
        WindowTile(
            title: title, application: Fixture.safari, processIdentifier: 7,
            windowIndex: 0, frame: frame)
    }
    func window(
        _ id: UInt32, _ title: String, pid: Int32 = 7, frame: ScreenRect? = nil,
        onScreen: Bool = false
    ) -> CapturableWindow {
        CapturableWindow(
            id: id, processIdentifier: pid, title: title, frame: frame ?? home, isOnScreen: onScreen)
    }

    @Test("A window is found by its title")
    func byTitle() {
        let windows = [window(1, "Other"), window(2, "Report")]
        #expect(WindowPreviewRules.window(for: tile("Report"), among: windows)?.id == 2)
    }

    @Test("Another app's window, or one still on screen, is never the match")
    func wrongWindowsAreExcluded() {
        let windows = [window(1, "Report", pid: 8), window(2, "Report", onScreen: true)]
        #expect(WindowPreviewRules.window(for: tile("Report"), among: windows) == nil)
    }

    @Test("Two windows with one title are told apart by position, or not at all")
    func duplicateTitles() {
        let windows = [window(1, "Report"), window(2, "Report", frame: elsewhere)]
        #expect(WindowPreviewRules.window(
            for: tile("Report", frame: elsewhere), among: windows)?.id == 2)
        // The wrong window's contents would be worse than the app's icon.
        #expect(WindowPreviewRules.window(for: tile("Report"), among: windows) == nil)
    }

    @Test("An untitled window needs its position to match")
    func untitled() {
        let windows = [window(1, "")]
        #expect(WindowPreviewRules.window(for: tile(""), among: windows) == nil)
        #expect(WindowPreviewRules.window(for: tile("", frame: home), among: windows)?.id == 1)
    }
}
