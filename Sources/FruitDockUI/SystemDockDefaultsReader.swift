import Foundation
import FruitDockCore

/// Read-only view of Apple's Dock's preferences.
///
/// The only file that opens `com.apple.dock`, and it never writes: that domain
/// belongs to the Dock, which rewrites it on every rearrangement, and a second
/// writer would be racing it.
///
/// Reading through `UserDefaults(suiteName:)` rather than parsing the plist
/// file directly is deliberate. The OSS ExtraDock reads and watches the file,
/// which is why it cannot be sandboxed; going through defaults costs a
/// container-relative read that a future sandbox entitlement can grant.
///
/// Values are handed on in their raw plist shape. Interpreting them is
/// `SystemDockPreferences`' job, in the domain layer, where it can be tested.
@MainActor
final class SystemDockDefaultsReader: SystemDockReading {
    /// Nil only if the suite name is unopenable, which for a well-formed
    /// domain name it is not — but the API is optional, so absence is treated
    /// the same as an empty Dock.
    private let defaults = UserDefaults(suiteName: SystemDockPreferences.defaultsSuiteName)

    var persistentApplicationTiles: [Any] {
        defaults?.array(forKey: SystemDockPreferences.persistentAppsKey) ?? []
    }

    var recentApplicationTiles: [Any] {
        defaults?.array(forKey: SystemDockPreferences.recentAppsKey) ?? []
    }

    var persistentOtherTiles: [Any] {
        defaults?.array(forKey: SystemDockPreferences.persistentOthersKey) ?? []
    }

    var largeTileSize: Double? {
        guard let defaults,
              defaults.object(forKey: SystemDockPreferences.largeSizeKey) != nil
        else { return nil }

        return defaults.double(forKey: SystemDockPreferences.largeSizeKey)
    }

    var magnificationEnabled: Bool {
        // Absent means off here, unlike `show-recents`: magnification is
        // off by default in System Settings, so a missing key agrees with
        // `bool(forKey:)` returning false.
        defaults?.bool(forKey: SystemDockPreferences.magnificationKey) ?? false
    }

    var autoHides: Bool {
        // Off by default in System Settings, so absent agrees with false.
        defaults?.bool(forKey: SystemDockPreferences.autoHideKey) ?? false
    }

    var autoHideDelay: Double? { number(forKey: SystemDockPreferences.autoHideDelayKey) }
    var autoHideTimeModifier: Double? {
        number(forKey: SystemDockPreferences.autoHideTimeModifierKey)
    }

    /// Nil when unset, which `double(forKey:)` alone would report as zero: a
    /// delay of none at all, and a meaningful setting in its own right.
    private func number(forKey key: String) -> Double? {
        guard let defaults, defaults.object(forKey: key) != nil else { return nil }
        return defaults.double(forKey: key)
    }

    var tileSize: Double? {
        // Absent on a Mac whose Dock size was never changed, and nil must mean
        // that rather than zero — a zero here would produce icons of no size.
        guard let defaults,
              defaults.object(forKey: SystemDockPreferences.tileSizeKey) != nil
        else { return nil }

        return defaults.double(forKey: SystemDockPreferences.tileSizeKey)
    }

    var showsRecentApplications: Bool? {
        // `bool(forKey:)` cannot distinguish "off" from "never set", and the
        // key is absent on a Mac where the user never touched the setting —
        // which is most of them, and where the answer is on, not off.
        guard let defaults,
              defaults.object(forKey: SystemDockPreferences.showRecentsKey) != nil
        else { return nil }

        return defaults.bool(forKey: SystemDockPreferences.showRecentsKey)
    }
}
