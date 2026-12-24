import AppKit
import FruitDockCore

/// Renders the dock's elements and reports interaction.
///
/// Holds no decisions: it is handed a finished list of elements and draws it.
/// What belongs in the list is `DockContentBuilder`'s job; what a click means
/// is the coordinator's.
@MainActor
final class DockBarView: NSView {
    /// Fallback only. The size actually drawn is `iconSize`, which comes from
    /// the configuration, shrunk if need be to fit — see `DockSizing`.
    static let defaultIconSize: CGFloat = 48
    /// The measurements themselves live in the domain, so that whether a dock
    /// fits its display can be decided there — see `DockSizing`.
    static let metrics = DockMetrics.default

    private var spacing: CGFloat { Self.metrics.spacing(iconSize: iconSize) }
    private var padding: CGFloat { Self.metrics.padding(iconSize: iconSize) }

    weak var actionHandler: (any DockActionHandling)?

    /// The display this bar is drawn on, so a click can open the app here
    /// rather than wherever macOS would otherwise put it.
    var displayID: DisplayID?

    /// Reports the hovered element's name and its bounds in this view's
    /// window, or nil when nothing is hovered.
    var onHover: ((String, NSRect)?) -> Void = { _ in }

    /// What is drawn on tiles but is not part of the dock's contents, because
    /// it arrives or changes on its own.
    struct Artwork {
        var preview: @MainActor (WindowTile) -> NSImage? = { _ in nil }
        var badge: @MainActor (ApplicationInfo) -> String? = { _ in nil }
        var widget: @MainActor (DockWidget) -> WidgetSnapshot? = { _ in nil }
        /// The item on top of a folder, or nil to draw the folder.
        var folder: @MainActor (DockFolder) -> NSImage? = { _ in nil }
    }
    var artwork = Artwork()

    /// Opens a folder beside the tile that was clicked.
    var onOpenFolder: (DockFolder, NSView) -> Void = { _, _ in }

    /// Follows drags out of and over this dock.
    private(set) lazy var dragging = DockDragController(bar: self)
    /// Room opened for the application being dragged.
    private var dragGap: NSView?

    private(set) var elements: [DockElement] = []
    private let stack = NSStackView()
    private let edge: DockEdge
    private var isVertical: Bool { edge.isVertical }

    /// Where the dock's background belongs. Smaller than this view whenever
    /// magnification is on: the view then also covers the empty room that tiles
    /// grow into, and the background must not.
    let backgroundGuide = NSLayoutGuide()
    private var backgroundBreadth: NSLayoutConstraint!
    private var backgroundStart: NSLayoutConstraint!
    private var backgroundEnd: NSLayoutConstraint!
    /// Slides the run along the edge so the point under the cursor stays put.
    private var runOffset: NSLayoutConstraint!

    /// One arranged element, and the constraints that magnification resizes.
    private struct Slot {
        var isTile: Bool
        var length: NSLayoutConstraint
        var breadth: NSLayoutConstraint
        var icon: IconView?
    }
    private var slots: [Slot] = []
    private weak var trashTile: IconView?
    private var trashIsFull = false

    /// The icon whose label is showing, so the label can follow as it grows.
    private var hovered: (icon: IconView, label: String)?

    /// Fitted to this bar's display *and* to how much it currently holds, so a
    /// laptop and a large monitor each get a dock proportionate to what they
    /// are, and neither overflows as apps open. Set through `update`.
    private(set) var iconSize: CGFloat

    init(edge: DockEdge, iconSize: CGFloat = defaultIconSize) {
        self.edge = edge
        self.iconSize = iconSize
        super.init(frame: .zero)

        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("fruit-dock")

        stack.orientation = isVertical ? .vertical : .horizontal
        // Against the screen edge, so a magnified tile grows away from it.
        stack.alignment = switch edge {
        case .bottom: .bottom
        case .top: .top
        case .left: .leading
        case .right: .trailing
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        addLayoutGuide(backgroundGuide)

        let guide = backgroundGuide
        if isVertical {
            runOffset = stack.centerYAnchor.constraint(equalTo: centerYAnchor)
            backgroundBreadth = guide.widthAnchor.constraint(equalToConstant: 0)
            backgroundStart = guide.topAnchor.constraint(equalTo: stack.topAnchor)
            backgroundEnd = guide.bottomAnchor.constraint(equalTo: stack.bottomAnchor)
        } else {
            runOffset = stack.centerXAnchor.constraint(equalTo: centerXAnchor)
            backgroundBreadth = guide.heightAnchor.constraint(equalToConstant: 0)
            backgroundStart = guide.leadingAnchor.constraint(equalTo: stack.leadingAnchor)
            backgroundEnd = guide.trailingAnchor.constraint(equalTo: stack.trailingAnchor)
        }
        NSLayoutConstraint.activate(
            [runOffset, backgroundBreadth, backgroundStart, backgroundEnd])
        applyMetrics()
        registerForDraggedTypes([.fileURL, DockDragController.tileType])

        // Flush with the edge: each tile carries the padding on that side
        // itself, since its running indicator is drawn there.

        let pins: [NSLayoutConstraint] = switch edge {
        case .bottom: [
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            guide.bottomAnchor.constraint(equalTo: bottomAnchor),
        ]
        case .top: [
            stack.topAnchor.constraint(equalTo: topAnchor),
            guide.topAnchor.constraint(equalTo: topAnchor),
        ]
        case .left: [
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            guide.leadingAnchor.constraint(equalTo: leadingAnchor),
        ]
        case .right: [
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            guide.trailingAnchor.constraint(equalTo: trailingAnchor),
        ]
        }
        NSLayoutConstraint.activate(pins)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Applies the measurements that follow from the icon size.
    private func applyMetrics() {
        stack.spacing = spacing
        backgroundStart.constant = -padding
        backgroundEnd.constant = padding
        backgroundBreadth.constant = Self.metrics.breadth(iconSize: iconSize)
    }

    // MARK: - Magnification

    /// How large a magnified tile grows, from the user's own Dock settings.
    /// 1 means magnification is switched off, which is macOS's default.
    var maximumMagnification: CGFloat = 1 {
        didSet { if maximumMagnification != oldValue { applyMagnification() } }
    }

    /// Whether tiles grow under the cursor at all.
    var magnifies: Bool { maximumMagnification > 1 }

    /// Reports that the dock's outline changed, so its shadow can follow.
    var onMagnify: () -> Void = {}

    /// Cursor position in points from the start of the *resting* run. Kept
    /// while the effect eases out, so tiles shrink from where they were.
    private var cursor: Double?

    /// How much of the magnification is applied, eased between 0 and 1 as the
    /// pointer comes and goes. While it stays over the dock the sizes follow it
    /// exactly, so only arriving and leaving need smoothing.
    private var strength: Double = 0
    private var targetStrength: Double = 0
    private var easing: CADisplayLink?
    private static let easingDuration: TimeInterval = 0.12

    /// Room magnified tiles need beyond the resting bar: `along` at each end of
    /// the run, `across` on the side facing away from the screen edge.
    static func headroom(
        tileCount: Int, iconSize: CGFloat, maximum: CGFloat
    ) -> (along: CGFloat, across: CGFloat) {
        let bounce = iconSize * IconView.bounceHeight
        // An application dragged in opens a gap, half of it at each end.
        let gap = (iconSize + metrics.spacing(iconSize: iconSize)) / 2
        guard maximum > 1 else { return (gap.rounded(.up), bounce.rounded(.up)) }
        let along = DockMagnification.maximumGrowth(
            tileCount: tileCount, tileSize: iconSize, maximum: maximum)
        return (max(along, gap).rounded(.up), max(iconSize * (maximum - 1), bounce).rounded(.up))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }

        // The whole bar, not each tile: magnification depends on the cursor's
        // distance from *every* tile, including ones it is nowhere near, so no
        // per-tile tracking area can answer it.
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self
            )
        )
    }

    override func mouseEntered(with event: NSEvent) { trackCursor(event) }
    override func mouseMoved(with event: NSEvent) { trackCursor(event) }

    override func mouseExited(with event: NSEvent) {
        setMagnifying(false)
    }

    private func setMagnifying(_ isOn: Bool) {
        targetStrength = isOn ? 1 : 0
        guard strength != targetStrength else { return }

        // Under Reduce Motion the sizes still change, without the easing.
        if SystemAppearance.reducesMotion || window?.isVisible != true {
            strength = targetStrength
            finishEasing()
        } else if easing == nil {
            let link = displayLink(target: self, selector: #selector(ease(_:)))
            link.add(to: .main, forMode: .common)
            easing = link
        }
    }

    @objc private func ease(_ link: CADisplayLink) {
        let step = (link.targetTimestamp - link.timestamp) / Self.easingDuration
        strength = targetStrength > strength
            ? min(strength + step, targetStrength)
            : max(strength - step, targetStrength)

        if strength == targetStrength { finishEasing() } else { applyMagnification() }
    }

    private func finishEasing() {
        // A display link retains its target, and must not run while idle.
        easing?.invalidate()
        easing = nil
        if targetStrength == 0 { cursor = nil }
        applyMagnification()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else { return }
        easing?.invalidate()
        easing = nil
        strength = 0
        targetStrength = 0
        cursor = nil
        // Before resizing, which would otherwise show the label again for a
        // dock that has just gone.
        hovered = nil
        onHover(nil)
        applyMagnification()
        // A closed dock hears nothing more of a drag, and one left unfinished
        // would hold every other dock's contents for good.
        dragging.cancel()
    }

    private func trackCursor(_ event: NSEvent) {
        guard magnifies, !dragging.isActive else { return }

        let point = convert(event.locationInWindow, from: nil)

        // This view includes empty room around the dock, and passing through
        // that is not hovering the dock. A tile already grown into it is.
        let isOverDock = backgroundGuide.frame.contains(point)
            || (strength > 0 && slots.contains { slot in
                guard let icon = slot.icon else { return false }
                return icon.convert(icon.bounds, to: self).contains(point)
            })

        if isOverDock {
            let along = isVertical ? bounds.maxY - point.y : point.x - bounds.minX
            let middle = (isVertical ? bounds.height : bounds.width) / 2
            cursor = Double(along - (middle - restingRunLength / 2))
            applyMagnification()
        }
        setMagnifying(isOverDock)
    }

    private var restingRunLength: CGFloat {
        let extents = elements.map { Self.extent(of: $0, iconSize: iconSize) }
        return extents.reduce(0, +) + CGFloat(max(extents.count - 1, 0)) * spacing
    }

    /// Resizes the tiles for the current cursor position.
    ///
    /// Tiles are resized rather than drawn scaled, so neighbours make room and
    /// a click or a hover lands on the tile that is visibly there.
    private func applyMagnification() {
        let run = DockMagnification.run(
            extents: elements.map { Double(Self.extent(of: $0, iconSize: iconSize)) },
            magnifies: elements.map(\.isTile),
            cursor: magnifies ? cursor : nil,
            maximum: 1 + (Double(maximumMagnification) - 1) * strength,
            spacing: Double(spacing)
        )

        for (slot, scale) in zip(slots, run.scales) where slot.isTile {
            slot.length.constant = iconSize * scale
            slot.breadth.constant = iconSize * scale + padding
        }
        runOffset.constant = run.shift
        (superview ?? self).layoutSubtreeIfNeeded()

        reportHover()
        onMagnify()
    }

    /// Extent one element occupies along the dock's long axis.
    private static func extent(of element: DockElement, iconSize: CGFloat) -> CGFloat {
        element.isTile ? iconSize : metrics.separatorExtent(iconSize: iconSize)
    }

    /// The size a bar needs for `elements`, in the given orientation.
    ///
    /// Static and fully parameterised so the panel can ask what size it will
    /// need before there is a bar to ask — and so it can be tested without one.
    static func size(
        for elements: [DockElement],
        isVertical: Bool,
        iconSize: CGFloat = defaultIconSize
    ) -> NSSize {
        guard !elements.isEmpty else {
            return NSSize(width: iconSize, height: iconSize)
        }

        // Counted rather than measured element by element, so this and the
        // fitting calculation in `DockSizing` cannot drift apart.
        let separators = elements.count { $0 == .separator }
        let run = metrics.length(
            tileCount: elements.count - separators,
            separatorCount: separators,
            iconSize: iconSize
        )
        let breadth = metrics.breadth(iconSize: iconSize)

        return isVertical
            ? NSSize(width: breadth, height: run)
            : NSSize(width: run, height: breadth)
    }

    func update(elements: [DockElement], iconSize: CGFloat) {
        // Both have to be checked. The icon size is fitted to how many elements
        // there are, so launching an app can change the size without changing
        // the list, and quitting one can change the list without changing the
        // size.
        guard elements != self.elements || iconSize != self.iconSize else {
            // The Trash fills and empties without the list changing.
            refreshTrash()
            return
        }

        self.elements = elements
        self.iconSize = iconSize
        applyMetrics()

        // Any hovered icon is about to be destroyed; its label must go too.
        hovered = nil
        onHover(nil)
        slots = []
        dragGap = nil

        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for element in elements {
            stack.addArrangedSubview(makeView(for: element))
        }
        // The pointer may still be over the dock that was just rebuilt.
        if cursor != nil { applyMagnification() }
    }

    func refreshArtwork() {
        for (element, slot) in zip(elements, slots) {
            guard let tile = slot.icon else { continue }
            switch element {
            case .minimizedWindow(let window):
                tile.setIcon(icon(for: window), label: window.label)
            case .app(let entry):
                tile.badge = artwork.badge(entry.application)
                if entry.id == Self.calendarBundleIdentifier {
                    tile.setIcon(Self.icon(for: entry.application), label: tile.label)
                }
            case .folder(let folder):
                tile.setIcon(icon(for: folder), label: folder.name)
            case .widget, .separator, .trash:
                break
            }
        }
    }

    /// Redraws one widget's tile, or all of them.
    func refreshWidgets(_ changed: DockWidget? = nil) {
        for (element, slot) in zip(elements, slots) {
            guard case .widget(let widget) = element, changed == nil || widget == changed,
                  let tile = slot.icon
            else { continue }

            let label = widgetLabel(widget)
            tile.setIcon(widgetIcon(widget), label: label)
            // Its label may be showing, with the value that has just changed.
            if hovered?.icon === tile {
                hovered = (tile, label)
                reportHover()
            }
        }
    }

    private func widgetLabel(_ widget: DockWidget) -> String {
        artwork.widget(widget)?.label ?? widget.title
    }

    private func widgetIcon(_ widget: DockWidget) -> NSImage {
        guard let snapshot = artwork.widget(widget) else { return NSImage() }
        return WidgetArtwork.image(for: snapshot.face, isDark: usesDarkIcons)
    }

    /// As the application icons around it are drawn, which is not the same as
    /// dark mode — see `TrashState.usesDarkArtwork`.
    private var usesDarkIcons: Bool {
        TrashState.usesDarkArtwork(
            iconStyle: UserDefaults.standard.string(forKey: "AppleIconAppearanceTheme"),
            isDarkMode: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
    }

    private static let calendarBundleIdentifier = "com.apple.iCal"

    private static func icon(for application: ApplicationInfo) -> NSImage {
        application.bundleIdentifier == calendarBundleIdentifier
            ? DockArtwork.calendar(showing: .now)
            : NSWorkspace.shared.icon(forFile: application.path)
    }

    private func refreshTrash(force: Bool = false) {
        guard let trashTile else { return }
        let isFull = Self.trashHasContents
        guard force || isFull != trashIsFull else { return }

        trashIsFull = isFull
        trashTile.setIcon(trashIcon(isFull: isFull), label: Self.trashLabel(isFull: isFull))
    }

    private static func trashLabel(isFull: Bool) -> String {
        isFull ? "Trash — Full" : "Trash"
    }

    /// The Trash artwork can differ in dark mode, and is chosen when drawn.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTrash(force: true)
        refreshWidgets()
    }

    private func makeView(for element: DockElement) -> NSView {
        let view: NSView
        let extent = Self.extent(of: element, iconSize: iconSize)

        switch element {
        case .separator:
            view = SeparatorView(isVertical: isVertical)

        case .trash:
            let isFull = Self.trashHasContents
            let trash = IconView(
                icon: trashIcon(isFull: isFull),
                label: Self.trashLabel(isFull: isFull),
                isRunning: false,
                edge: edge
            )
            trash.onActivate = { [weak self] in self?.actionHandler?.openTrash() }
            attachHoverReporting(to: trash)
            trashTile = trash
            trashIsFull = isFull
            view = trash

        case .folder(let folder):
            let icon = IconView(
                icon: self.icon(for: folder),
                label: folder.name,
                isRunning: false,
                edge: edge
            )
            icon.onActivate = { [weak self, weak icon] in
                if let icon { self?.onOpenFolder(folder, icon) }
            }
            icon.onOpen = { [weak self] in self?.actionHandler?.open(folder) }
            attachHoverReporting(to: icon)
            view = icon

        case .minimizedWindow(let window):
            let icon = IconView(
                icon: self.icon(for: window),
                label: window.label,
                isRunning: false,
                edge: edge
            )
            icon.onActivate = { [weak self] in self?.actionHandler?.restore(window) }
            attachHoverReporting(to: icon)
            view = icon

        case .widget(let widget):
            let icon = IconView(
                icon: widgetIcon(widget),
                label: widgetLabel(widget),
                isRunning: false,
                edge: edge
            )
            icon.onActivate = { [weak self] in
                self?.actionHandler?.open(widget, on: self?.displayID)
            }
            icon.commands = [
                (isVertical ? "Move Up" : "Move Left", { [weak self] in
                    self?.actionHandler?.move(widget, .earlier)
                }),
                (isVertical ? "Move Down" : "Move Right", { [weak self] in
                    self?.actionHandler?.move(widget, .later)
                }),
                ("Remove from Dock", { [weak self] in self?.actionHandler?.remove(widget) }),
            ]
            attachHoverReporting(to: icon)
            view = icon

        case .app(let entry):
            let application = entry.application
            let icon = IconView(
                icon: Self.icon(for: application),
                label: application.name,
                isRunning: entry.isRunning,
                edge: edge
            )
            icon.badge = artwork.badge(application)
            icon.onActivate = { [weak self, weak icon] in
                if !entry.isRunning { icon?.bounce() }
                self?.actionHandler?.activate(application, on: self?.displayID)
            }
            icon.onReveal = { [weak self] in self?.actionHandler?.revealInFinder(application) }
            if entry.isRunning {
                icon.windows = { [weak self] in
                    self?.actionHandler?.openWindows(of: application) ?? []
                }
                icon.onRaise = { [weak self] in
                    self?.actionHandler?.raise($0, of: application)
                }
                icon.onHide = { [weak self] in self?.actionHandler?.hide(application) }
            }
            // Finder is always on the dock and always running, so Apple's Dock
            // offers neither for it.
            if application.bundleIdentifier != DockContentBuilder.finderBundleIdentifier {
                if entry.isRunning {
                    icon.onQuit = { [weak self] in self?.actionHandler?.quit(application) }
                }
                icon.onTogglePin = { [weak self] in self?.actionHandler?.togglePin(application) }
            }
            icon.isCurrentlyPinned = actionHandler?.isPinned(application) ?? entry.isPinned
            attachHoverReporting(to: icon)
            view = icon
        }

        view.translatesAutoresizingMaskIntoConstraints = false
        // A separator spans the whole bar, so its line is centred on it.
        let breadth = element.isTile
            ? iconSize + padding : Self.metrics.breadth(iconSize: iconSize)
        let slot = Slot(
            isTile: element.isTile,
            length: (isVertical ? view.heightAnchor : view.widthAnchor)
                .constraint(equalToConstant: extent),
            breadth: (isVertical ? view.widthAnchor : view.heightAnchor)
                .constraint(equalToConstant: breadth),
            icon: view as? IconView
        )
        NSLayoutConstraint.activate([slot.length, slot.breadth])
        if DockDragRules.canLift(element) {
            let index = slots.count
            slot.icon?.onDrag = { [weak self] in self?.dragging.begin(at: index, with: $0) }
        }
        slots.append(slot)
        return view
    }

    private func attachHoverReporting(to icon: IconView) {
        icon.onHoverChange = { [weak self, weak icon] isHovered in
            guard let self, let icon, !self.dragging.isActive else { return }
            if isHovered {
                self.hovered = (icon, icon.label)
                self.reportHover()
            } else if self.hovered?.icon === icon {
                // Only the current icon may clear the label. Between two tiles,
                // the exit can arrive after the next one's enter.
                self.hovered = nil
                self.onHover(nil)
            }
        }
    }

    /// Ends hovering without waiting for the pointer to be seen leaving.
    func endHover() {
        for slot in slots { slot.icon?.endHover() }
        setMagnifying(false)
    }

    /// Reported in window coordinates; the panel converts to screen, since
    /// only it knows which window it belongs to.
    private func reportHover() {
        guard let hovered else { return }
        onHover((hovered.label, hovered.icon.convert(hovered.icon.bounds, to: nil)))
    }

    // MARK: - Dragging

    /// The picture on a tile, and where it is in this view.
    func picture(at index: Int) -> (image: NSImage, frame: NSRect)? {
        guard slots.indices.contains(index), let icon = slots[index].icon else { return nil }
        return (icon.icon, icon.convert(icon.pictureFrame, to: self))
    }

    func dragCursor(at point: NSPoint) -> DockDragCursor {
        let across = switch edge {
        case .bottom: point.y
        case .top: bounds.height - point.y
        case .left: point.x
        case .right: bounds.width - point.x
        }
        return DockDragCursor(
            along: isVertical ? bounds.midY - point.y : point.x - bounds.midX, across: across)
    }

    func tileIndex(at point: NSPoint) -> Int? {
        slots.firstIndex { slot in
            guard let icon = slot.icon, !icon.isHidden else { return false }
            return icon.convert(icon.bounds, to: self).contains(point)
        }
    }

    /// Clears what a pointer merely passing over would have been shown.
    func dragDidBegin() {
        hovered = nil
        onHover(nil)
        setMagnifying(false)
    }

    /// Darkens and names the tile a drop would land on.
    func highlight(_ index: Int?) {
        for (offset, slot) in slots.enumerated() { slot.icon?.isDropTarget = offset == index }

        let icon = index.flatMap { slots[$0].icon }
        guard hovered?.icon !== icon else { return }
        hovered = icon.map { ($0, $0.label) }
        if icon == nil { onHover(nil) } else { reportHover() }
    }

    func didOpenByDrop(on element: DockElement) {
        guard let entry = element.entry, !entry.isRunning,
              let index = elements.firstIndex(of: element) else { return }
        slots[index].icon?.bounce()
    }

    /// Rearranges the tiles for a drag, or puts them back when `slots` is nil.
    ///
    /// The tiles are moved rather than rebuilt, so that they slide aside.
    func show(_ arrangement: [DockDragSlot]?, animated: Bool) {
        guard arrangement != nil || dragGap != nil || stack.arrangedSubviews.contains(where: \.isHidden)
        else { return }

        let tiles = stack.arrangedSubviews.filter { $0 !== dragGap }
        let changes = { [self] in
            let arrangement = arrangement ?? tiles.indices.map(DockDragSlot.element)
            for (index, tile) in tiles.enumerated() {
                tile.isHidden = !arrangement.contains(.element(index))
            }
            placeGap(in: arrangement, among: tiles)
            (superview ?? self).layoutSubtreeIfNeeded()
        }

        let duration = animated && window?.isVisible == true ? SystemAppearance.transitionDuration : 0
        guard duration > 0 else {
            changes()
            onMagnify()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.allowsImplicitAnimation = true
            changes()
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.onMagnify() }
        }
    }

    private func placeGap(in arrangement: [DockDragSlot], among tiles: [NSView]) {
        guard let position = arrangement.firstIndex(of: .gap) else {
            dragGap?.removeFromSuperview()
            dragGap = nil
            return
        }

        let gap = dragGap ?? {
            let gap = NSView()
            gap.translatesAutoresizingMaskIntoConstraints = false
            let length = isVertical ? gap.heightAnchor : gap.widthAnchor
            let breadth = isVertical ? gap.widthAnchor : gap.heightAnchor
            NSLayoutConstraint.activate([
                length.constraint(equalToConstant: iconSize),
                breadth.constraint(equalToConstant: iconSize + padding),
            ])
            return gap
        }()
        dragGap = gap
        // Throws for a view it does not already arrange.
        if gap.superview === stack { stack.removeArrangedSubview(gap) }

        let next = arrangement.dropFirst(position + 1).first
        if case .element(let index) = next {
            stack.insertArrangedSubview(gap, at: index)
        } else {
            stack.addArrangedSubview(gap)
        }
    }

    // MARK: - Trash

    private static var trashPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".Trash")
    }

    /// Whether anything is in the Trash, which decides which icon to draw.
    ///
    /// From metadata rather than a listing, which needs Full Disk Access and
    /// reads as empty when refused — see `TrashState`.
    private static var trashHasContents: Bool {
        var directory = stat()
        var metadata = stat()
        let isReadable = lstat(trashPath, &directory) == 0
        return TrashState.isFull(
            linkCount: isReadable ? Int(directory.st_nlink) : nil,
            hasFinderMetadata: lstat(trashPath + "/.DS_Store", &metadata) == 0
        )
    }

    /// The Dock's own Trash artwork, matching state and appearance.
    ///
    /// Loaded from `Dock.app`'s resources because that is literally the image
    /// the real Dock draws, and the point here is to be indistinguishable from
    /// it. `icon(forFile:)` on `~/.Trash` answers with the icon for a *folder
    /// at that path* — a plain folder, not a bin, and unchanged as the Trash
    /// fills. `NSImage.trashEmptyName` is closer but is the generic system
    /// symbol rather than the Dock's.
    ///
    /// The `2` suffix is the bin for dark *icons*, which is a separate setting
    /// from dark mode — see `TrashState.usesDarkArtwork`.
    ///
    /// Undocumented paths, so every step degrades: a missing file falls back to
    /// the system symbol, and a missing symbol to the folder icon. A renamed
    /// resource costs fidelity, never a crash or a blank tile.
    private func trashIcon(isFull: Bool) -> NSImage {
        let name = "s-trash\(isFull ? "full" : "empty")\(usesDarkIcons ? "2" : "")"
        let path = "\(Self.dockResources)/\(name)@2x.png"

        if let art = NSImage(contentsOfFile: path) {
            // Tagged as a template so AppKit will not re-tint artwork that is
            // already the right colour for this appearance.
            art.isTemplate = false
            return art
        }

        let symbol = isFull ? NSImage.trashFullName : NSImage.trashEmptyName
        return NSImage(named: symbol) ?? NSWorkspace.shared.icon(forFile: Self.trashPath)
    }

    private static let dockResources =
        "/System/Library/CoreServices/Dock.app/Contents/Resources"

    private func icon(for folder: DockFolder) -> NSImage {
        artwork.folder(folder) ?? NSWorkspace.shared.icon(forFile: folder.path)
    }

    /// The window's picture when the user has asked for them and one could be
    /// taken, and otherwise the dimmed icon.
    private func icon(for window: WindowTile) -> NSImage {
        guard let preview = artwork.preview(window) else { return Self.minimizedIcon(for: window) }
        return DockArtwork.minimizedWindow(
            preview, icon: NSWorkspace.shared.icon(forFile: window.application.path))
    }

    /// A minimised window's tile without a picture: the app's icon, dimmed.
    ///
    /// Dimmed rather than badged, because at dock size a badge on an icon that
    /// is already small is unreadable. What it has to convey is "this one is
    /// put away", and reduced contrast says that without needing to be legible.
    private static func minimizedIcon(for window: WindowTile) -> NSImage {
        let source = NSWorkspace.shared.icon(forFile: window.application.path)
        let dimmed = NSImage(size: source.size, flipped: false) { rect in
            source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.55)
            return true
        }
        dimmed.accessibilityDescription = window.label
        return dimmed
    }
}

/// The hairline dividing applications from Trash, as in Apple's Dock.
@MainActor
private final class SeparatorView: NSView {
    private let isVertical: Bool

    init(isVertical: Bool) {
        self.isVertical = isVertical
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = SystemAppearance.increasesContrast ? 0.5 : 0.22
        NSColor.labelColor.withAlphaComponent(alpha).setFill()

        let line: NSRect = isVertical
            ? NSRect(x: bounds.width / 8, y: bounds.midY, width: bounds.width * 0.75, height: 1)
            : NSRect(x: bounds.midX, y: bounds.height / 8, width: 1, height: bounds.height * 0.75)
        line.fill()
    }
}

/// A single dock icon, its running indicator, and its context menu.
@MainActor
private final class IconView: NSView {
    private let isRunning: Bool
    private let edge: DockEdge
    private(set) var label: String

    var onActivate: (() -> Void)?
    /// The menu's "Open", where that is not the same as a click.
    var onOpen: (() -> Void)?
    var onQuit: (() -> Void)?
    var onHide: (() -> Void)?
    var onReveal: (() -> Void)?
    /// Asked for only when the menu opens: it interrogates the application.
    var windows: () -> [OpenWindow] = { [] }
    var onRaise: ((OpenWindow) -> Void)?
    var onTogglePin: (() -> Void)?
    /// Menu items particular to this kind of tile.
    var commands: [(title: String, run: () -> Void)] = []
    var onHoverChange: ((Bool) -> Void)?
    var isCurrentlyPinned = false
    /// Takes over once a press turns into a drag. Nil for tiles that stay put.
    var onDrag: ((NSEvent) -> Void)?
    private var pressLocation: NSPoint?

    private let badgeView = BadgeView()
    var badge: String? {
        get { badgeView.label }
        set {
            badgeView.label = newValue
            updateAccessibilityValue()
        }
    }

    /// How far a launching icon bounces, relative to its size. By eye.
    static let bounceHeight: CGFloat = 0.6

    private let imageView = NSImageView()
    private var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            onHoverChange?(isHovered)
        }
    }

    private(set) var icon: NSImage
    var pictureFrame: NSRect { imageView.frame }

    /// Darkened while held down, which is Apple's only press feedback.
    private var isPressed = false {
        didSet { if isPressed != oldValue { showIcon() } }
    }
    /// Darkened in the same way while a drop would land here.
    var isDropTarget = false {
        didSet { if isDropTarget != oldValue { showIcon() } }
    }

    private func showIcon() {
        imageView.image = isPressed || isDropTarget ? Self.darkened(icon) : icon
    }

    init(icon: NSImage, label: String, isRunning: Bool, edge: DockEdge) {
        self.isRunning = isRunning
        self.edge = edge
        self.label = label
        self.icon = icon
        super.init(frame: .zero)
        wantsLayer = true

        imageView.image = icon
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        // A square filling the tile except for the indicator's lane, which is
        // always on the side facing the screen edge.
        imageView.heightAnchor.constraint(equalTo: imageView.widthAnchor).isActive = true
        let pins: [NSLayoutConstraint] = switch edge {
        case .bottom: [
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ]
        case .top: [
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ]
        case .left: [
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ]
        case .right: [
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
        ]
        }
        NSLayoutConstraint.activate(pins)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        updateAccessibilityValue()

        badgeView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badgeView)
        NSLayoutConstraint.activate([
            badgeView.leadingAnchor.constraint(equalTo: imageView.leadingAnchor),
            badgeView.trailingAnchor.constraint(equalTo: imageView.trailingAnchor),
            badgeView.topAnchor.constraint(equalTo: imageView.topAnchor),
            badgeView.bottomAnchor.constraint(equalTo: imageView.bottomAnchor),
        ])
    }

    private func updateAccessibilityValue() {
        let parts = [isRunning ? "Running" : nil, badge].compactMap { $0 }
        setAccessibilityValue(parts.isEmpty ? nil : parts.joined(separator: ", "))
    }

    /// Bounces until the app is running, which replaces this tile, or until it
    /// has clearly not started.
    func bounce() {
        let dock = UserDefaults(suiteName: SystemDockPreferences.defaultsSuiteName)
        // "Animate opening applications" in System Settings; on unless set.
        guard !SystemAppearance.reducesMotion,
              dock?.object(forKey: "launchanim") as? Bool ?? true, let layer
        else { return }

        let height = imageView.frame.height * Self.bounceHeight
        let animation = CABasicAnimation(
            keyPath: edge.isVertical ? "transform.translation.x" : "transform.translation.y")
        animation.fromValue = 0
        // Away from the screen edge.
        animation.toValue = switch edge {
        case .bottom, .left: height
        case .top, .right: -height
        }
        animation.duration = 0.35
        animation.autoreverses = true
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.repeatCount = 15
        layer.add(animation, forKey: "bounce")
    }

    func setIcon(_ icon: NSImage, label: String) {
        self.icon = icon
        showIcon()
        self.label = label
        setAccessibilityLabel(label)
    }

    private static func darkened(_ icon: NSImage) -> NSImage {
        NSImage(size: icon.size, flipped: false) { rect in
            icon.draw(in: rect)
            NSColor.black.withAlphaComponent(0.4).setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    // MARK: - Accessibility

    /// The image is part of the button, not a second thing to land on.
    override func accessibilityChildren() -> [Any]? { [] }

    override func accessibilityPerformPress() -> Bool {
        guard let onActivate else { return false }
        onActivate()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = makeMenu() else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.midX, y: bounds.midY), in: self)
        return true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways],
                owner: self
            )
        )
    }

    func endHover() { isHovered = false }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    /// Accept clicks even though the app is never frontmost.
    ///
    /// fruit-dock is an accessory app in a non-activating panel, so it never
    /// becomes active — which makes *every* click a first-mouse click. Without
    /// this, AppKit spends each one activating the window and the dock appears
    /// to ignore being clicked entirely.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Claims the click so the matching `mouseUp` is routed back here.
    ///
    /// A view that leaves `mouseDown` to `super` does not own the drag
    /// session, and its `mouseUp` never arrives.
    override func mouseDown(with event: NSEvent) {
        isPressed = true
        pressLocation = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        if let onDrag {
            guard let start = pressLocation, DockDragRules.startsDrag(
                dx: event.locationInWindow.x - start.x, dy: event.locationInWindow.y - start.y)
            else { return }
            pressLocation = nil
            isPressed = false
            isHovered = false
            onDrag(event)
            return
        }
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        isPressed = false
        // The dragging session normally swallows the release that ends it.
        if onDrag != nil, pressLocation == nil { return }
        pressLocation = nil
        // Only count a release that lands on the icon it started on.
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }

        // The icon is about to be replaced or the app about to come forward;
        // either way the label should not linger.
        isHovered = false
        onActivate?()
    }

    /// Right-click context menu. FR-3.5.
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

    private func makeMenu() -> NSMenu? {
        let menu = NSMenu()

        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }

        // Apple's order: the app's windows, options, then the app itself.
        let windows = windows()
        for window in windows {
            let entry = item(window.title, #selector(raiseWindow(_:)))
            entry.representedObject = window
            if window.isMinimized {
                entry.state = .mixed
                entry.mixedStateImage = NSImage(
                    systemSymbolName: "diamond.fill", accessibilityDescription: "minimised")
            } else {
                entry.state = window.isMain ? .on : .off
            }
            menu.addItem(entry)
        }
        if !windows.isEmpty { menu.addItem(.separator()) }
        if onReveal != nil {
            let options = NSMenu()
            if onTogglePin != nil {
                options.addItem(item(
                    isCurrentlyPinned ? "Remove from Dock" : "Keep in Dock", #selector(togglePin)))
            }
            options.addItem(item("Show in Finder", #selector(reveal)))
            let parent = NSMenuItem(title: "Options", action: nil, keyEquivalent: "")
            parent.submenu = options
            menu.addItem(parent)
            menu.addItem(.separator())
        }
        for (index, command) in commands.enumerated() {
            let entry = item(command.title, #selector(runCommand(_:)))
            entry.tag = index
            menu.addItem(entry)
        }
        if !commands.isEmpty { menu.addItem(.separator()) }
        if onHide != nil { menu.addItem(item("Hide", #selector(hideApp))) }
        if onQuit != nil { menu.addItem(item("Quit", #selector(quitApp))) }
        if !isRunning, onActivate != nil { menu.addItem(item("Open", #selector(open))) }
        return menu.items.isEmpty ? nil : menu
    }

    @objc private func raiseWindow(_ sender: NSMenuItem) {
        (sender.representedObject as? OpenWindow).map { onRaise?($0) }
    }
    @objc private func runCommand(_ sender: NSMenuItem) { commands[sender.tag].run() }
    @objc private func open() { (onOpen ?? onActivate)?() }
    @objc private func reveal() { onReveal?() }
    @objc private func hideApp() { onHide?() }
    @objc private func quitApp() { onQuit?() }
    @objc private func togglePin() { onTogglePin?() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        guard isRunning else { return }
        let diameter: CGFloat = 4
        let inset: CGFloat = 3
        // On the screen-edge side of the icon, as Apple's Dock draws it.
        let origin = switch edge {
        case .bottom: NSPoint(x: bounds.midX - diameter / 2, y: inset)
        case .top: NSPoint(x: bounds.midX - diameter / 2, y: bounds.maxY - diameter - inset)
        case .left: NSPoint(x: inset, y: bounds.midY - diameter / 2)
        case .right: NSPoint(x: bounds.maxX - diameter - inset, y: bounds.midY - diameter / 2)
        }
        let dot = NSRect(origin: origin, size: NSSize(width: diameter, height: diameter))
        // Full-strength label colour, so the indicator reads without relying
        // on hue — Differentiate Without Color safe.
        NSColor.labelColor.withAlphaComponent(0.85).setFill()
        NSBezierPath(ovalIn: dot).fill()
    }
}
