import Testing
@testable import FruitDockCore

@Suite("Stack layout")
struct StackLayoutTests {

    // Global coordinates, so displays beside and above the primary one count.
    static let displays = [
        ScreenRect(x: 0, y: 0, width: 1440, height: 875),
        ScreenRect(x: -2560, y: 0, width: 2560, height: 1415),
        ScreenRect(x: 200, y: 900, width: 1920, height: 1055),
    ]

    /// A tile in a bottom dock, `fraction` of the way across.
    static func tile(_ fraction: Double, on display: ScreenRect) -> ScreenRect {
        ScreenRect(
            x: display.minX + 20 + (display.size.width - 88) * fraction, y: display.minY + 14,
            width: 48, height: 48)
    }

    private func contains(_ outer: ScreenRect, _ inner: ScreenRect) -> Bool {
        inner.minX >= outer.minX && inner.maxX <= outer.maxX
            && inner.minY >= outer.minY && inner.maxY <= outer.maxY
    }

    @Test("A fan climbs from the tile and stays on the display",
          arguments: displays, [0, 0.1, 0.5, 0.9, 1])
    func fanFits(display: ScreenRect, fraction: Double) {
        let tile = Self.tile(fraction, on: display)
        let capacity = StackLayout.fanCapacity(anchor: tile, in: display, labelWidth: 220)
        #expect(capacity == StackLayout.maximumFanItems)

        let fan = StackLayout.fan(
            itemCount: capacity, anchor: tile, in: display, labelWidth: 220)
        #expect(fan.items.count == capacity + 1)
        #expect(contains(
            // The inset around it is only for shadows.
            ScreenRect(
                x: display.minX - StackLayout.fanInset, y: display.minY,
                width: display.size.width + StackLayout.fanInset * 2,
                height: display.size.height),
            fan.frame))

        #expect(fan.items[0].centre.x == tile.midX)
        #expect(fan.items[0].centre.y > tile.maxY)
        for (lower, upper) in zip(fan.items, fan.items.dropFirst()) {
            #expect(upper.centre.y > lower.centre.y + StackLayout.fanIconSize)
        }
    }

    @Test("Labels are on the outside of the curve")
    func fanDirection() {
        let display = Self.displays[0]
        func fan(_ fraction: Double) -> StackLayout.Fan {
            StackLayout.fan(
                itemCount: 8, anchor: Self.tile(fraction, on: display), in: display,
                labelWidth: 200)
        }
        let middle = fan(0.5)
        #expect(middle.labelsOnLeft)
        #expect(middle.items.last!.centre.x > middle.items[0].centre.x)
        #expect(middle.items.last!.angle > 0)

        let left = fan(0.05)
        #expect(!left.labelsOnLeft)
        #expect(left.items.last!.centre.x < left.items[0].centre.x)
        #expect(left.items.last!.angle < 0)

        // Flatter, rather than off the side.
        #expect(fan(1).items.last!.angle < middle.items.last!.angle)
    }

    @Test("A low display holds a shorter fan, and a very low one none")
    func fanCapacityFollowsHeight() {
        func capacity(_ height: Double) -> Int {
            let display = ScreenRect(x: 0, y: 0, width: 1000, height: height)
            return StackLayout.fanCapacity(
                anchor: Self.tile(0.5, on: display), in: display, labelWidth: 200)
        }
        #expect((3..<10).contains(capacity(500)))
        #expect(capacity(120) == 0)
    }

    @Test("A grid stays on the display and off the dock",
          arguments: displays, DockEdge.allCases)
    func gridFits(display: ScreenRect, edge: DockEdge) {
        for fraction in [0, 0.5, 1] {
            let tile = switch edge {
            case .bottom: Self.tile(fraction, on: display)
            case .top: ScreenRect(
                x: Self.tile(fraction, on: display).minX, y: display.maxY - 62,
                width: 48, height: 48)
            case .left: ScreenRect(
                x: display.minX + 14, y: display.minY + (display.size.height - 48) * fraction,
                width: 48, height: 48)
            case .right: ScreenRect(
                x: display.maxX - 62, y: display.minY + (display.size.height - 48) * fraction,
                width: 48, height: 48)
            }
            for count in [0, 1, 7, 40, 3000] {
                let grid = StackLayout.grid(
                    itemCount: count, anchor: tile, edge: edge, in: display)
                #expect(contains(display, grid.frame))
                let isClear = switch edge {
                case .bottom: grid.frame.minY > tile.maxY
                case .top: grid.frame.maxY < tile.minY
                case .left: grid.frame.minX > tile.maxX
                case .right: grid.frame.maxX < tile.minX
                }
                #expect(isClear)
                #expect(grid.scrolls == (count == 3000))
            }
        }
    }

    @Test("A grid is about as wide as it is tall, with every item in it")
    func gridShape() {
        let display = Self.displays[1]
        let grid = StackLayout.grid(
            itemCount: 7, anchor: Self.tile(0.5, on: display), edge: .bottom, in: display)
        // Seven, and the one that opens Finder.
        #expect(grid.columns == 3)
        #expect(grid.frame.size.height
            == 3 * StackLayout.gridCell.height + StackLayout.gridPadding * 2)
    }
}
