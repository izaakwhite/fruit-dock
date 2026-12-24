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

    private var elements: [DockElement] = []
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
        guard maximum > 1 else { return (0, 0) }
        let along = DockMagnification.maximumGrowth(
            tileCount: tileCount, tileSize: iconSize, maximum: maximum)
        return (along.rounded(.up), (iconSize * (maximum - 1)).rounded(.up))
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
    }

    private func trackCursor(_ event: NSEvent) {
        guard magnifies else { return }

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
            // `displayas` decides whether the tile shows the folder or the item
            // on top of the pile. Only the folder is drawn for now — the pile's
            // top item needs the folder's contents, which needs the popover
            // that opening a stack has yet to grow.
            let icon = IconView(
                icon: NSWorkspace.shared.icon(forFile: folder.path),
                label: folder.name,
                isRunning: false,
                edge: edge
            )
            icon.onActivate = { [weak self] in self?.actionHandler?.open(folder) }
            attachHoverReporting(to: icon)
            view = icon

        case .minimizedWindow(let window):
            // The application's icon rather than a thumbnail of the window.
            // Apple draws a live preview, which needs either the private SPI
            // this project rules out (B8) or Screen Recording consent — a
            // second permission, for decoration. Badged so the tile does not
            // read as a duplicate of the app's own.
            let icon = IconView(
                icon: Self.minimizedIcon(for: window),
                label: window.label,
                isRunning: false,
                edge: edge
            )
            icon.onActivate = { [weak self] in self?.actionHandler?.restore(window) }
            attachHoverReporting(to: icon)
            view = icon

        case .app(let entry):
            let application = entry.application
            let icon = IconView(
                icon: NSWorkspace.shared.icon(forFile: application.path),
                label: application.name,
                isRunning: entry.isRunning,
                edge: edge
            )
            icon.onActivate = { [weak self] in
                self?.actionHandler?.activate(application, on: self?.displayID)
            }
            icon.onReveal = { [weak self] in self?.actionHandler?.revealInFinder(application) }
            if entry.isRunning {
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
        slots.append(slot)
        return view
    }

    private func attachHoverReporting(to icon: IconView) {
        icon.onHoverChange = { [weak self, weak icon] isHovered in
            guard let self, let icon else { return }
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

    /// Reported in window coordinates; the panel converts to screen, since
    /// only it knows which window it belongs to.
    private func reportHover() {
        guard let hovered else { return }
        onHover((hovered.label, hovered.icon.convert(hovered.icon.bounds, to: nil)))
    }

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
        let isDark = TrashState.usesDarkArtwork(
            iconStyle: UserDefaults.standard.string(forKey: "AppleIconAppearanceTheme"),
            isDarkMode: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)

        let name = "s-trash\(isFull ? "full" : "empty")\(isDark ? "2" : "")"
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

    /// A minimised window's tile: the application's icon, dimmed.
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
    var onQuit: (() -> Void)?
    var onHide: (() -> Void)?
    var onReveal: (() -> Void)?
    var onTogglePin: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    var isCurrentlyPinned = false

    private let imageView = NSImageView()
    private var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            onHoverChange?(isHovered)
        }
    }

    private var icon: NSImage
    /// Darkened while held down, which is Apple's only press feedback.
    private var isPressed = false {
        didSet {
            guard isPressed != oldValue else { return }
            imageView.image = isPressed ? Self.darkened(icon) : icon
        }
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
        if isRunning { setAccessibilityValue("Running") }
    }

    func setIcon(_ icon: NSImage, label: String) {
        self.icon = icon
        imageView.image = isPressed ? Self.darkened(icon) : icon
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
    override func mouseDown(with event: NSEvent) { isPressed = true }

    override func mouseDragged(with event: NSEvent) {
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        isPressed = false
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

        // Apple's order: options first, then what acts on the app itself.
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
        if onHide != nil { menu.addItem(item("Hide", #selector(hideApp))) }
        if onQuit != nil { menu.addItem(item("Quit", #selector(quitApp))) }
        if !isRunning, onActivate != nil { menu.addItem(item("Open", #selector(open))) }
        return menu.items.isEmpty ? nil : menu
    }

    @objc private func open() { onActivate?() }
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
