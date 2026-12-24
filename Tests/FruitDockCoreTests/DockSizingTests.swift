import Testing
@testable import FruitDockCore

@Suite("Dock sizing")
struct DockSizingTests {

    @Test("The chosen size is used as it is, in whole points and within range")
    func preferredSize() {
        #expect(DockSizing.iconSize(base: 66) == 66)
        // A fractional size renders blurry where the backing scale does not
        // divide it evenly.
        #expect(DockSizing.iconSize(base: 47.6) == 48)
        #expect(DockSizing.iconSize(base: 0) == DockSizing.minimumIconSize)
        #expect(DockSizing.iconSize(base: 999) == DockSizing.maximumIconSize)
    }

    @Test("Apple's Dock, as measured on a 1440-point display")
    func matchesMeasuredDock() {
        // Set to 66pt, and shrunk to fit: 48pt with 25 tiles, about 45pt with 27.
        let sizes = [25, 27].map {
            DockSizing.iconSize(
                base: 66, tileCount: $0, separatorCount: 2, availableLength: 1440)
        }
        #expect(sizes == [48, 45])

        let metrics = DockMetrics.default
        let length = metrics.length(tileCount: 25, separatorCount: 2, iconSize: 48)
        #expect(abs(length - 1361) < 3)
        let crowded = metrics.length(tileCount: 27, separatorCount: 2, iconSize: 45)
        #expect(abs(crowded - 1366) < 3)
        #expect(abs(metrics.breadth(iconSize: 48) - 67.4) < 1)
        #expect(metrics.spacing(iconSize: 48) == 4)
        #expect(abs(metrics.cornerRadius(iconSize: 48) - 20.7) < 0.5)
    }

    // MARK: - Fitting the display

    let laptopWidth = 1440.0
    let laptopHeight = 900.0
    let externalWidth = 1920.0

    @Test("A dock that fits keeps the size the user asked for")
    func fittingDockIsUnchanged() {
        let preferred = DockSizing.iconSize(base: 66)

        let fitted = DockSizing.iconSize(
            base: 66,
            tileCount: 6, availableLength: externalWidth)

        #expect(fitted == preferred)
    }

    @Test("A dock too long for its display is shrunk to fit")
    func oversizedDockShrinks() {
        // Twenty apps at 66pt need more than a 13-inch laptop has to give.
        // Without this they were clamped to the screen's width by DockLayout,
        // which squeezes the tiles rather than sizing them.
        let fitted = DockSizing.iconSize(
            base: 66,
            tileCount: 20, availableLength: laptopWidth)

        #expect(fitted < 66)

        let length = DockMetrics.default.length(tileCount: 20, iconSize: fitted)
        #expect(length <= laptopWidth * DockSizing.maximumLengthFraction)
    }

    @Test("The same dock is larger on the roomier display")
    func sameDockDiffersByDisplay() {
        let laptop = DockSizing.iconSize(
            base: 66,
            tileCount: 20, availableLength: laptopWidth)
        let external = DockSizing.iconSize(
            base: 66,
            tileCount: 20, availableLength: externalWidth)

        #expect(laptop < external)
    }

    @Test("Adding apps shrinks the icons rather than overflowing")
    func moreAppsMeansSmallerIcons() {
        let sizes = [4, 12, 20, 30, 40].map { count in
            DockSizing.iconSize(
                base: 66,
                tileCount: count, availableLength: laptopWidth)
        }

        #expect(sizes == sizes.sorted(by: >))
    }

    @Test("The dock never exceeds its share of the display, at any count")
    func neverExceedsBudget() {
        let budget = laptopWidth * DockSizing.maximumLengthFraction

        for count in 1...60 {
            let size = DockSizing.iconSize(
                base: 66,
                tileCount: count, availableLength: laptopWidth)
            let length = DockMetrics.default.length(tileCount: count, iconSize: size)

            // Below the minimum icon size the dock cannot shrink further —
            // clipping is preferable to icons too small to hit.
            if size > DockSizing.minimumIconSize {
                #expect(length <= budget)
            }
        }
    }

    @Test("The fitted size is the largest that fits, not merely one that does")
    func fittedSizeIsMaximal() {
        // Every other fitting test here passed while the calculation shrank
        // docks by a whole tile more than necessary, because they all asked
        // whether it fits and none asked whether it could have been bigger.
        let preferred = DockSizing.iconSize(base: 66)

        for count in [8, 20, 35] {
            let size = DockSizing.iconSize(
                base: 66,
                tileCount: count, availableLength: laptopWidth)

            // Only meaningful where fitting actually bit. A dock small enough
            // to keep the size the user asked for is capped by preference,
            // not by the budget, and has no larger size to have missed.
            guard size < preferred, size > DockSizing.minimumIconSize else { continue }

            let budget = laptopWidth * DockSizing.maximumLengthFraction
            let oneLarger = DockMetrics.default.length(
                tileCount: count, iconSize: size + 1)

            #expect(oneLarger > budget)
        }
    }

    @Test("Separators are counted against the budget")
    func separatorsTakeRoom() {
        let without = DockSizing.iconSize(
            base: 66,
            tileCount: 20, separatorCount: 0, availableLength: laptopWidth)
        let with = DockSizing.iconSize(
            base: 66,
            tileCount: 20, separatorCount: 3, availableLength: laptopWidth)

        #expect(with <= without)
    }

    @Test("Icons never shrink below the minimum, however many there are")
    func crowdedDockStopsAtMinimum() {
        // Two hundred apps cannot fit legibly. Tiles too small to click are
        // worse than a dock that overflows.
        let size = DockSizing.iconSize(
            base: 66,
            tileCount: 200, availableLength: laptopWidth)

        #expect(size == DockSizing.minimumIconSize)
    }

    @Test("An empty dock and an unknown display fall back rather than divide")
    func degenerateFittingInputs() {
        let noTiles = DockSizing.iconSize(
            base: 66, tileCount: 0, availableLength: laptopWidth)
        let noSpace = DockSizing.iconSize(
            base: 66, tileCount: 10, availableLength: 0)

        #expect(noTiles == DockSizing.iconSize(base: 66))
        #expect(noSpace == DockSizing.iconSize(base: 66))
    }

    @Test("A vertical dock is fitted against the display's height")
    func verticalDockUsesHeight() {
        // The long axis is the one that has to fit, and for a dock on the left
        // or right edge that is the height.
        let size = DockSizing.iconSize(
            base: 66,
            tileCount: 20, availableLength: laptopHeight)

        let length = DockMetrics.default.length(tileCount: 20, iconSize: size)
        #expect(length <= laptopHeight * DockSizing.maximumLengthFraction)
    }

    // MARK: - Inheriting the system Dock's size

    @Test("The system Dock's icon size is adopted as the base")
    func adoptsSystemTileSize() {
        // Someone who enlarged their Dock wanted larger icons. Starting from a
        // constant instead produces a dock that sits beside theirs at a
        // visibly different size.
        #expect(SystemDockPreferences.tileSize(66) == 66)
    }

    @Test("An untouched Dock size falls back to Apple's default")
    func absentTileSizeUsesDefault() {
        // The key is absent on any Mac where the slider was never moved.
        #expect(
            SystemDockPreferences.tileSize(nil) == SystemDockPreferences.defaultTileSize)
    }

    @Test("A size outside Apple's own slider range is clamped")
    func implausibleTileSizeIsClamped() {
        // Outside that range it did not come from the slider, so it is more
        // likely a stale or corrupt key than an instruction worth honouring.
        #expect(SystemDockPreferences.tileSize(4) == SystemDockPreferences.tileSizeRange.lowerBound)
        #expect(SystemDockPreferences.tileSize(999) == SystemDockPreferences.tileSizeRange.upperBound)
    }

    @Test("A non-finite size falls back rather than propagating")
    func nonFiniteTileSizeFallsBack() {
        // A NaN would survive every comparison below and reach Auto Layout,
        // which reacts to it far less gracefully than a fallback does.
        #expect(
            SystemDockPreferences.tileSize(.nan) == SystemDockPreferences.defaultTileSize)
        #expect(
            SystemDockPreferences.tileSize(.infinity)
                == SystemDockPreferences.defaultTileSize)
    }
}
