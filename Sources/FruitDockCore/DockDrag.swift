/// Where a drag is, relative to a dock at rest.
///
/// Measured from the middle of the run because that is the one point that stays
/// put: the run is centred, so opening or closing a gap moves both its ends.
public struct DockDragCursor: Equatable, Sendable {
    /// Points along the run from its middle, towards its last tile.
    public var along: Double
    /// Points from the side of the dock against the screen edge, inwards.
    /// Negative beyond that side, which another display can make reachable.
    public var across: Double

    public init(along: Double, across: Double) {
        self.along = along
        self.across = across
    }
}

/// What releasing an application here would do.
public enum DockDragPlacement: Equatable, Sendable {
    /// Pin it at this position among the pinned applications, Finder aside.
    case insert(Int)
    /// Leave the dock as it was.
    case home
    /// Unpin it.
    case remove
}

/// One position in the run as drawn during a drag.
public enum DockDragSlot: Equatable, Sendable {
    /// An index into the dock's elements.
    case element(Int)
    /// Room for the application being dragged.
    case gap
}

/// Decides what dragging an application over a dock does.
public enum DockDragRules {

    /// How far the pointer must travel before a click becomes a drag. A hand
    /// rarely holds still through a click, and losing one to a pixel of drift
    /// reads as the dock ignoring it.
    public static let clickTolerance: Double = 4

    /// How far outside the dock still counts as on it, in tiles. The bar's
    /// window has at least this much room on the inner side.
    static let reach: Double = 0.5

    /// How far from the dock releasing removes, in tiles, and never less than
    /// `minimumRemovalDistance`. By eye: Apple does not document its own.
    static let removalReach: Double = 2
    static let minimumRemovalDistance: Double = 100

    public static func startsDrag(dx: Double, dy: Double) -> Bool {
        dx * dx + dy * dy > clickTolerance * clickTolerance
    }

    /// Whether an application tile can be picked up. Finder cannot be moved or
    /// removed, and nothing but an application has a place of its own to go to:
    /// folders mirror Apple's Dock, whose settings are never written.
    public static func canLift(_ element: DockElement) -> Bool {
        guard let entry = element.entry else { return false }
        return entry.id != DockContentBuilder.finderBundleIdentifier
    }

    /// - Parameters:
    ///   - identifier: the application dragged, whether or not it is in
    ///     `elements` — it is not when it comes from Finder.
    ///   - hasMoved: whether it has already been somewhere other than home. The
    ///     first unpinned application is already about where "pin it last"
    ///     would put it, so until it has been elsewhere a release there must
    ///     mean nothing happened.
    public static func placement(
        of identifier: String,
        in elements: [DockElement],
        cursor: DockDragCursor,
        iconSize: Double,
        hasMoved: Bool = true,
        metrics: DockMetrics = .default
    ) -> DockDragPlacement {
        guard identifier != DockContentBuilder.finderBundleIdentifier else { return .home }

        let origin = elements.firstIndex { $0.entry?.id == identifier }
        let isPinned = origin.map { elements[$0].entry?.isPinned == true } ?? false

        let distance = distance(
            of: cursor, from: elements, iconSize: iconSize, metrics: metrics)
        if distance > iconSize * reach {
            let isFar = distance >= max(iconSize * removalReach, minimumRemovalDistance)
            return isFar && isPinned ? .remove : .home
        }

        let centres = gapCentres(
            for: identifier, in: elements, iconSize: iconSize, metrics: metrics)
        guard let nearest = centres.indices.min(by: {
            abs(centres[$0] - cursor.along) < abs(centres[$1] - cursor.along)
        }) else { return .home }

        // Something already pinned is only being rearranged, so anywhere along
        // the dock will do. Anything else has to be brought to the pinned part.
        if !isPinned {
            let end = centres[centres.count - 1]
                + (iconSize + metrics.spacing(iconSize: iconSize)) / 2
            guard cursor.along <= end else { return .home }

            if let origin, !hasMoved {
                let home = centre(
                    of: origin, in: elements.map(\.isTile), iconSize: iconSize, metrics: metrics)
                if abs(cursor.along - home) <= iconSize / 2 { return .home }
            }
        }
        return .insert(nearest)
    }

    /// The run to draw for a placement.
    ///
    /// A separator left dividing nothing is dropped, as it is when the dock's
    /// contents are built.
    public static func arrangement(
        of elements: [DockElement], moving identifier: String, placement: DockDragPlacement
    ) -> [DockDragSlot] {
        let origin = elements.firstIndex { $0.entry?.id == identifier }
        var slots = elements.indices.map(DockDragSlot.element)

        switch placement {
        case .home:
            if let origin { slots[origin] = .gap }
        case .remove:
            if let origin { slots.remove(at: origin) }
        case .insert(let index):
            if let origin { slots.remove(at: origin) }
            slots.insert(.gap, at: min(index + firstMovable(in: elements), slots.count))
        }

        func isSeparator(_ slot: DockDragSlot) -> Bool {
            if case .element(let index) = slot { return !elements[index].isTile }
            return false
        }
        return slots.enumerated().filter { offset, slot in
            guard isSeparator(slot) else { return true }
            let hasNeighbour = offset + 1 < slots.count && !isSeparator(slots[offset + 1])
            return offset > 0 && hasNeighbour
        }.map(\.element)
    }

    // MARK: - Geometry

    /// Finder holds the first place, so nothing can go before it.
    private static func firstMovable(in elements: [DockElement]) -> Int {
        elements.first?.entry?.id == DockContentBuilder.finderBundleIdentifier ? 1 : 0
    }

    /// Where the middle of the gap would be for each position it could take.
    ///
    /// Measured with the gap already open, so the gap nearest the cursor stays
    /// nearest once it has opened. Against the closed run it could land away
    /// from the cursor, and the next movement would send it back again.
    private static func gapCentres(
        for identifier: String, in elements: [DockElement], iconSize: Double, metrics: DockMetrics
    ) -> [Double] {
        let first = firstMovable(in: elements)
        let pinned = elements.prefix { $0.entry?.isPinned == true }
            .count { $0.entry?.id != identifier }

        return (0...max(pinned - first, 0)).map { index in
            let slots = arrangement(of: elements, moving: identifier, placement: .insert(index))
            let areTiles = slots.map { slot in
                if case .element(let element) = slot { return elements[element].isTile }
                return true
            }
            return centre(
                of: slots.firstIndex(of: .gap) ?? 0, in: areTiles,
                iconSize: iconSize, metrics: metrics)
        }
    }

    /// The middle of one place in a run, measured from the run's middle.
    private static func centre(
        of index: Int, in areTiles: [Bool], iconSize: Double, metrics: DockMetrics
    ) -> Double {
        let spacing = metrics.spacing(iconSize: iconSize)
        let extents = areTiles.map {
            $0 ? iconSize : metrics.separatorExtent(iconSize: iconSize)
        }
        let length = extents.reduce(0, +) + Double(extents.count - 1) * spacing
        return extents[..<index].reduce(0, +) + Double(index) * spacing
            + extents[index] / 2 - length / 2
    }

    /// How far the cursor is from the dock at rest; 0 anywhere on it.
    private static func distance(
        of cursor: DockDragCursor, from elements: [DockElement],
        iconSize: Double, metrics: DockMetrics
    ) -> Double {
        let separators = elements.count { !$0.isTile }
        let length = metrics.length(
            tileCount: elements.count - separators, separatorCount: separators, iconSize: iconSize)

        let along = max(abs(cursor.along) - length / 2, 0)
        let across = max(cursor.across - metrics.breadth(iconSize: iconSize), -cursor.across, 0)
        return (along * along + across * across).squareRoot()
    }
}

extension DockConfiguration {
    /// Pins an application at a position among the others, moving it there if
    /// it is pinned already.
    ///
    /// Positions leave Finder out, whose place is fixed whether or not the user
    /// happens to have it pinned as well.
    public mutating func pin(_ application: ApplicationInfo, at index: Int) {
        let finder = DockContentBuilder.finderBundleIdentifier
        guard application.bundleIdentifier != finder else { return }

        let anchored = pinnedItems.filter { $0.bundleIdentifier == finder }
        var others = pinnedItems.filter {
            $0.bundleIdentifier != finder && $0.bundleIdentifier != application.bundleIdentifier
        }
        others.insert(DockItem(application), at: min(max(index, 0), others.count))
        pinnedItems = anchored + others
    }
}
