import Foundation
import Testing
@testable import FruitDockCore

/// Settings written by an older build are missing any key added since.
/// Synthesized `Codable` treats a missing key as an error, which would throw
/// away everything the user had configured. These tests pin down the
/// tolerant-decoding behaviour that prevents that.
@Suite("Configuration migration")
struct ConfigurationMigrationTests {

    private func decode(_ json: String) throws -> DockConfiguration {
        try JSONDecoder().decode(DockConfiguration.self, from: Data(json.utf8))
    }

    @Test("Settings from a build without pinned items still decode")
    func decodesConfigurationMissingNewerKeys() throws {
        // Exactly what the first released schema wrote.
        let config = try decode(#"""
        {
          "schemaVersion": 1,
          "disabledDisplays": [],
          "edge": "left",
          "iconSize": 64
        }
        """#)

        // Pre-existing settings survive.
        #expect(config.edge == .left)
        #expect(config.iconSize == 64)
        // Newer fields fall back to their defaults rather than throwing.
        #expect(config.pinnedItems.isEmpty)
        #expect(config.showsRunningApps)
        // Recents stay off for an existing install: a section nobody asked for
        // appearing after an upgrade reads as a bug.
        #expect(!config.showsRecentApps)
    }

    @Test("A stored recents setting survives a later schema addition")
    func recentsSettingRoundTrips() {
        var original = DockConfiguration.default
        original.showsRecentApps = true

        let decoded = try? JSONDecoder().decode(
            DockConfiguration.self, from: JSONEncoder().encode(original))

        #expect(decoded?.showsRecentApps == true)
    }

    @Test("An empty object decodes to defaults")
    func decodesEmptyObject() throws {
        #expect(try decode("{}") == DockConfiguration.default)
    }

    @Test("Unrecognised keys from a newer build are ignored")
    func ignoresUnknownKeys() throws {
        // Downgrading, or syncing settings from a future version, must not
        // wipe the user's configuration.
        let config = try decode(#"""
        {
          "schemaVersion": 1,
          "edge": "top",
          "someFutureSetting": {"nested": true}
        }
        """#)

        #expect(config.edge == .top)
    }

    @Test("Pinned items round-trip through persistence")
    func pinnedItemsRoundTrip() throws {
        var original = DockConfiguration.default
        original.pin(ApplicationInfo(
            bundleIdentifier: "com.apple.Safari",
            name: "Safari",
            path: "/Applications/Safari.app"
        ))

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(DockConfiguration.self, from: data)

        #expect(decoded == original)
        #expect(decoded.isPinned("com.apple.Safari"))
    }

    @Test("Pinning is idempotent")
    func pinningTwiceAddsOneEntry() {
        var config = DockConfiguration.default
        let safari = ApplicationInfo(
            bundleIdentifier: "com.apple.Safari",
            name: "Safari",
            path: "/Applications/Safari.app"
        )

        config.pin(safari)
        config.pin(safari)

        #expect(config.pinnedItems.count == 1)
    }

    @Test("Unpinning removes the entry")
    func unpinRemovesEntry() {
        var config = DockConfiguration.default
        config.pin(ApplicationInfo(
            bundleIdentifier: "com.apple.Safari", name: "Safari", path: "/Applications/Safari.app"))

        config.unpin("com.apple.Safari")

        #expect(config.pinnedItems.isEmpty)
        #expect(!config.isPinned("com.apple.Safari"))
    }

    @Test("A value this build does not understand costs only itself")
    func invalidValuesFallBackIndividually() throws {
        let config = try decode(#"""
        {
          "edge": "diagonal",
          "iconSize": 64,
          "showsRunningApps": "yes",
          "pinnedItems": [
            {"bundleIdentifier": "a", "name": "A", "path": "/A.app"},
            {"name": "no identifier"},
            {"bundleIdentifier": "b", "name": "B", "path": "/B.app"}
          ]
        }
        """#)

        #expect(config.edge == .bottom)
        #expect(config.showsRunningApps)
        #expect(config.iconSize == 64)
        #expect(config.pinnedItems.map(\.bundleIdentifier) == ["a", "b"])
    }

    @Test("Settings saved before auto-hide existed leave the dock on show")
    func autoHideDefaultsOff() throws {
        #expect(try !decode(#"{"iconSize": 64}"#).autoHides)
        #expect(try !decode(#"{"autoHides": "yes"}"#).autoHides)

        let saved = try JSONEncoder().encode(DockConfiguration(autoHides: true))
        #expect(try JSONDecoder().decode(DockConfiguration.self, from: saved).autoHides)
    }

    @Test("Settings saved before previews existed leave them off")
    func previewsDefaultOff() throws {
        #expect(try !decode(#"{"iconSize": 64}"#).showsWindowPreviews)
        #expect(try decode(#"{"showsWindowPreviews": true}"#).showsWindowPreviews)
    }

    @Test("Settings saved before widgets existed show none")
    func widgetsDefaultOff() throws {
        let config = try decode(#"{"iconSize": 64}"#)
        #expect(config.widgets.isEmpty)
        #expect(config.clockStyle == .analogue)
    }

    @Test("Widgets keep their order through persistence")
    func widgetsRoundTrip() throws {
        let original = DockConfiguration(
            widgets: [.storage, .clock, .battery], clockStyle: .digital)
        let decoded = try JSONDecoder().decode(
            DockConfiguration.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
    }

    @Test("A widget this build does not know costs only itself, and a repeat is dropped")
    func unknownWidgetIsSkipped() throws {
        let config = try decode(#"""
        {
          "iconSize": 64,
          "widgets": ["memory", "weather", 7, "clock", "memory"],
          "clockStyle": "sundial"
        }
        """#)
        #expect(config.widgets == [.memory, .clock])
        #expect(config.clockStyle == .analogue)
        #expect(config.iconSize == 64)
    }

    @Test("Settings saved before stacks existed remember no readable folders")
    func readableFoldersDefaultEmpty() throws {
        // Anything else would read a folder at launch that macOS then asks about.
        #expect(try decode(#"{"iconSize": 64}"#).readableFolders.isEmpty)
        #expect(try decode(#"{"readableFolders": ["/a"]}"#).readableFolders == ["/a"])
        #expect(try decode(#"{"readableFolders": 3, "edge": "left"}"#).edge == .left)
    }
}
