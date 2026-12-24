import Foundation

/// Where an opened stack goes, in global coordinates with the origin at the
/// bottom left.
///
/// Sizes are by eye rather than measured: Apple's stacks have not been put
/// under a ruler the way its dock has.
public enum StackLayout {

    /// Distance from a tile to the stack it opens. Tiles sit inside the dock,
    /// so most of this is the dock's own padding.
    public static let gap: Double = 18

    /// Kept clear between a stack and the edge of the display.
    public static let margin: Double = 8

    // MARK: - Fan

    public struct Fan: Equatable, Sendable {
        /// One icon of the fan, leaning with the curve.
        public struct Item: Equatable, Sendable {
            public var centre: ScreenPoint
            /// Clockwise, in radians.
            public var angle: Double
        }

        /// Encloses every icon and label, so nothing is cut off.
        public var frame: ScreenRect
        /// From the dock outwards. The last one leads to Finder.
        public var items: [Item]
        /// Labels go on the outside of the curve, where the lean spreads them.
        public var labelsOnLeft: Bool
    }

    public static let fanIconSize: Double = 48
    /// Between one icon's centre and the next, along the curve.
    static let fanSpacing: Double = 58
    /// The tightest curve. Flattened when the display's edge is close.
    static let fanRadius: Double = 2400
    /// More than this is a column to read rather than a fan to glance at.
    public static let maximumFanItems = 10
    /// Between an icon and its label.
    public static let fanLabelGap: Double = 8
    /// Around everything, for shadows and the highlight.
    static let fanInset: Double = 16

    /// How many items fit in a fan, besides the one that leads to Finder.
    public static func fanCapacity(
        anchor: ScreenRect, in visible: ScreenRect, labelWidth: Double
    ) -> Int {
        (1...maximumFanItems).last {
            let frame = fan(
                itemCount: $0, anchor: anchor, in: visible, labelWidth: labelWidth).frame
            return frame.maxY <= visible.maxY
        } ?? 0
    }

    /// - Parameters:
    ///   - itemCount: not counting the one that leads to Finder.
    ///   - anchor: the folder's tile.
    ///   - labelWidth: of the widest label.
    public static func fan(
        itemCount: Int, anchor: ScreenRect, in visible: ScreenRect, labelWidth: Double
    ) -> Fan {
        let half = fanIconSize / 2
        let reach = half + fanLabelGap + labelWidth + margin

        // Labels on the left and a curve to the right, as Apple's Dock has it,
        // unless the labels would leave the display.
        let labelsOnLeft = anchor.midX - reach >= visible.minX
            || visible.maxX - anchor.midX < reach
        let direction: Double = labelsOnLeft ? 1 : -1

        let length = Double(itemCount) * fanSpacing
        let room = (labelsOnLeft ? visible.maxX - anchor.midX : anchor.midX - visible.minX)
            - half - margin
        // An arc of this length drifts sideways by length² / 2r.
        let radius = room > 0
            ? max(fanRadius, length * length / (2 * room)) : Double.infinity

        let start = ScreenPoint(x: anchor.midX, y: anchor.maxY + gap + half)
        let items = (0...max(itemCount, 0)).map { index in
            let along = Double(index) * fanSpacing
            guard radius.isFinite else {
                return Fan.Item(centre: ScreenPoint(x: start.x, y: start.y + along), angle: 0)
            }
            let angle = along / radius
            return Fan.Item(
                centre: ScreenPoint(
                    x: start.x + direction * radius * (1 - cos(angle)),
                    y: start.y + radius * sin(angle)),
                angle: direction * angle)
        }

        // Labels lean with their icons, which lifts their far ends.
        var corners: [ScreenPoint] = []
        for item in items {
            let far = half + fanLabelGap + labelWidth
            for x in labelsOnLeft ? [-far, half] : [-half, far] {
                for y in [-half, half] {
                    corners.append(ScreenPoint(
                        x: item.centre.x + x * cos(item.angle) + y * sin(item.angle),
                        y: item.centre.y - x * sin(item.angle) + y * cos(item.angle)))
                }
            }
        }
        let minX = corners.map(\.x).min()! - fanInset
        let maxX = corners.map(\.x).max()! + fanInset
        let minY = corners.map(\.y).min()! - fanInset
        let maxY = corners.map(\.y).max()! + fanInset
        return Fan(
            frame: ScreenRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY),
            items: items, labelsOnLeft: labelsOnLeft)
    }

    // MARK: - Grid

    public struct Grid: Equatable, Sendable {
        public var frame: ScreenRect
        public var columns: Int
        /// Fewer rows are visible than there are.
        public var scrolls: Bool
    }

    public static let gridCell = ScreenSize(width: 112, height: 112)
    public static let gridPadding: Double = 14
    static let maximumGridColumns = 8
    static let maximumGridRows = 6

    /// - Parameter itemCount: not counting the one that leads to Finder.
    public static func grid(
        itemCount: Int, anchor: ScreenRect, edge: DockEdge, in visible: ScreenRect
    ) -> Grid {
        let count = max(itemCount, 0) + 1
        let across = (visible.size.width - margin * 2 - gridPadding * 2)
            - (edge.isVertical ? anchor.size.width + gap : 0)
        let down = (visible.size.height - margin * 2 - gridPadding * 2)
            - (edge.isVertical ? 0 : anchor.size.height + gap)

        let square = Int(Double(count).squareRoot().rounded(.up))
        let columns = max(
            min(square, maximumGridColumns, Int(across / gridCell.width)), 1)
        let rows = (count + columns - 1) / columns
        let shown = max(min(rows, maximumGridRows, Int(down / gridCell.height)), 1)

        // A partial row says there is more below, which nothing else does while
        // scroll bars are hidden.
        let scrolls = rows > shown
        let height = scrolls
            ? min((Double(shown) + 0.4) * gridCell.height, max(down, gridCell.height))
            : Double(shown) * gridCell.height

        return Grid(
            frame: place(
                ScreenSize(
                    width: Double(columns) * gridCell.width + gridPadding * 2,
                    height: height + gridPadding * 2),
                beside: anchor, edge: edge, in: visible),
            columns: columns, scrolls: scrolls)
    }

    // MARK: - Placement

    /// Centres something of `size` on a tile, on the side facing away from the
    /// dock's edge, and keeps it on the display.
    public static func place(
        _ size: ScreenSize, beside anchor: ScreenRect, edge: DockEdge, in visible: ScreenRect
    ) -> ScreenRect {
        var origin = switch edge {
        case .bottom:
            ScreenPoint(x: anchor.midX - size.width / 2, y: anchor.maxY + gap)
        case .top:
            ScreenPoint(x: anchor.midX - size.width / 2, y: anchor.minY - gap - size.height)
        case .left:
            ScreenPoint(x: anchor.maxX + gap, y: anchor.midY - size.height / 2)
        case .right:
            ScreenPoint(x: anchor.minX - gap - size.width, y: anchor.midY - size.height / 2)
        }
        // The near edge wins if it cannot fit at all.
        origin.x = max(
            min(origin.x, visible.maxX - margin - size.width), visible.minX + margin)
        origin.y = max(
            min(origin.y, visible.maxY - margin - size.height), visible.minY + margin)
        return ScreenRect(origin: origin, size: size)
    }
}
