import AppKit
import FruitDockCore
import SwiftUI

/// Something to click in an opened stack.
struct StackEntry: Identifiable {
    var label: String
    /// Nil for the entry that opens the folder itself in Finder.
    var item: StackItem?

    var id: String { item?.path ?? "" }

    static func entries(for items: [StackItem], hiddenCount: Int) -> [StackEntry] {
        items.map { StackEntry(label: $0.name, item: $0) }
            + [StackEntry(label: FolderStack.finderLabel(hiddenCount: hiddenCount))]
    }
}

/// An opened folder: a fan or a grid of what is inside.
///
/// Takes the keyboard while it is open, so that Escape reaches it, without
/// activating fruit-dock: the user's application stays frontmost throughout.
@MainActor
final class FolderStackPanel: NSPanel {
    enum Content {
        case fan(StackLayout.Fan, [StackEntry])
        case grid(StackLayout.Grid, [StackEntry])
    }

    let folder: DockFolder
    let content: Content
    var onOpen: (StackEntry) -> Void = { _ in }
    var onDismiss: () -> Void = {}

    /// The tile this opened from, whose own click decides whether it closes.
    private let anchor: NSRect
    private var monitors: [Any] = []
    private var isDismissed = false

    init(
        folder: DockFolder, content: Content, anchor: NSRect,
        animates: Bool = !SystemAppearance.reducesMotion
    ) {
        self.folder = folder
        self.content = content
        self.anchor = anchor
        let frame = switch content {
        case .fan(let layout, _): NSRect(layout.frame)
        case .grid(let layout, _): NSRect(layout.frame)
        }
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)

        isFloatingPanel = true
        // Above the dock it opens from.
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // Read out when the panel takes the keyboard.
        title = folder.name
        setAccessibilityLabel(folder.name)

        let open: (StackEntry) -> Void = { [weak self] in self?.onOpen($0) }
        switch content {
        case .fan(let layout, let entries):
            // Its icons and labels cast their own shadows.
            hasShadow = false
            contentView = StackHostingView(
                rootView: StackFanView(
                    layout: layout, entries: entries, onOpen: open, isOpen: !animates))
        case .grid(let layout, let entries):
            hasShadow = true
            contentView = Self.background(behind: StackHostingView(
                rootView: StackGridView(layout: layout, entries: entries, onOpen: open)))
        }
        setFrame(frame, display: false)
    }

    /// Borderless windows refuse the keyboard unless told otherwise.
    override var canBecomeKey: Bool { true }

    // MARK: - Opening and closing

    func present() {
        alphaValue = 0
        makeKeyAndOrderFront(nil)
        fade(to: 1)

        // Neither needs a permission: only watching the *keyboard* of other
        // applications does.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: {
            [weak self] _ in self?.dismiss()
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: {
            [weak self] event in
            // Closing on this press would have the tile's own click, which
            // comes with the release, open the stack again.
            if let self, event.window !== self, !self.anchor.contains(NSEvent.mouseLocation) {
                self.dismiss()
            }
            return event
        }) { monitors.append(monitor) }
    }

    func dismiss() {
        guard !isDismissed else { return }
        isDismissed = true
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        onDismiss()

        ignoresMouseEvents = true
        guard isVisible else {
            close()
            return
        }
        fade(to: 0) { [weak self] in self?.close() }
    }

    private func fade(to alpha: CGFloat, then completion: @escaping @MainActor () -> Void = {}) {
        // As quick as the dock's label, rather than the dock itself.
        let duration = SystemAppearance.transitionDuration * 0.5
        guard duration > 0 else {
            alphaValue = alpha
            completion()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated(completion)
        }
    }

    /// Another window took the keyboard, by a click or by switching app.
    override func resignKey() {
        super.resignKey()
        dismiss()
    }

    /// Ahead of the views, which may have uses of their own for Escape.
    override func sendEvent(_ event: NSEvent) {
        let escape: UInt16 = 53
        if event.type == .keyDown, event.keyCode == escape {
            dismiss()
        } else {
            super.sendEvent(event)
        }
    }

    // MARK: - Background

    static let cornerRadius: CGFloat = 20

    /// The same three materials as the dock, for the same reasons: see
    /// `DockPanel.makeBackgroundView`.
    private static func background(behind content: NSView) -> NSView {
        if SystemAppearance.reducesTransparency {
            return SurfaceView(
                radius: cornerRadius, fill: .windowBackgroundColor, border: .separatorColor
            ).filled(with: content)
        }
        let material: NSView
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            material = glass
        } else {
            let blur = NSVisualEffectView()
            blur.material = .hudWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = cornerRadius
            blur.layer?.masksToBounds = true
            material = blur.filled(with: content)
        }
        return SystemAppearance.increasesContrast
            ? SurfaceView(radius: cornerRadius, border: .separatorColor).filled(with: material)
            : material
    }
}

private extension NSView {
    func filled(with content: NSView) -> NSView {
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        return self
    }
}

/// Lets the first click through, as the dock's own icons do: fruit-dock is
/// never the active application.
private final class StackHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) {
        super.init(rootView: rootView)
        // The layout decides the size. Otherwise SwiftUI resizes the window.
        sizingOptions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Views

private struct StackIcon: View {
    let entry: StackEntry
    @State private var picture: NSImage?

    var body: some View {
        Image(nsImage: picture ?? entry.item.map(StackArtwork.icon(for:)) ?? StackArtwork.finder)
            .resizable()
            .scaledToFit()
            .accessibilityHidden(true)
            .task {
                if let item = entry.item { picture = await StackArtwork.thumbnail(for: item) }
            }
    }
}

/// Darkens while held down, like the icons in the dock.
private struct StackButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.brightness(configuration.isPressed ? -0.3 : 0)
    }
}

struct StackFanView: View {
    let layout: StackLayout.Fan
    let entries: [StackEntry]
    let onOpen: (StackEntry) -> Void

    /// Whether the fan has sprung out of its tile yet.
    @State var isOpen: Bool
    @State private var hovered: String?

    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let labelPadding: CGFloat = 9
    private static let maximumLabelWidth: CGFloat = 240

    /// - Parameter items: those a fan could show, out of `itemCount`.
    static func labelWidth(for items: some Sequence<StackItem>, itemCount: Int) -> Double {
        // How many are left out depends on how many fit, which depends on this
        // width, so it allows for the longest it could say.
        let finder = FolderStack.finderLabel(hiddenCount: itemCount)
        return (items.map(\.name) + [finder]).map(width).max() ?? 0
    }

    private static func width(of label: String) -> Double {
        let text = (label as NSString).size(withAttributes: [.font: font]).width
        return min(text.rounded(.up) + 1 + labelPadding * 2, maximumLabelWidth)
    }

    var body: some View {
        ZStack {
            ForEach(Array(zip(entries, layout.items).enumerated()), id: \.element.0.id) {
                index, pair in
                let (entry, place) = pair
                let item = isOpen ? place : layout.items[0]
                Button { onOpen(entry) } label: { label(for: entry) }
                    .buttonStyle(StackButtonStyle())
                    .onHover { hovered = $0 ? entry.id : hovered == entry.id ? nil : hovered }
                    .rotationEffect(.radians(item.angle))
                    .position(
                        x: item.centre.x - layout.frame.minX,
                        y: layout.frame.maxY - item.centre.y)
                    .opacity(isOpen ? 1 : 0)
                    .zIndex(-Double(index))
                    .accessibilitySortPriority(-Double(index))
            }
        }
        .frame(width: layout.frame.size.width, height: layout.frame.size.height)
        .onAppear { withAnimation(.spring(duration: 0.28, bounce: 0.15)) { isOpen = true } }
    }

    private func label(for entry: StackEntry) -> some View {
        let name = name(for: entry)
            // The gap belongs to the label, so that the highlight does not
            // flicker off between the two.
            .padding(layout.labelsOnLeft ? .trailing : .leading, StackLayout.fanLabelGap)
            .contentShape(Rectangle())
        // Room on the other side too, which keeps the icon in the middle: that
        // is what is positioned, and what the item leans around.
        let room = Color.clear
            .frame(width: Self.width(of: entry.label) + StackLayout.fanLabelGap, height: 1)
            .allowsHitTesting(false)

        return HStack(spacing: 0) {
            if layout.labelsOnLeft { name } else { room }
            StackIcon(entry: entry)
                .frame(width: StackLayout.fanIconSize, height: StackLayout.fanIconSize)
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                .contentShape(Rectangle())
            if layout.labelsOnLeft { room } else { name }
        }
    }

    private func name(for entry: StackEntry) -> some View {
        let isHovered = hovered == entry.id
        let opacity = SystemAppearance.reducesTransparency ? 1 : 0.85
        return Text(entry.label)
            .font(Font(Self.font))
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(isHovered ? Color(nsColor: .selectedMenuItemTextColor) : .primary)
            .padding(.horizontal, Self.labelPadding)
            .frame(width: Self.width(of: entry.label), height: 24)
            .background(
                isHovered ? Color(nsColor: .selectedContentBackgroundColor)
                    : Color(nsColor: .windowBackgroundColor).opacity(opacity),
                in: Capsule())
            .overlay {
                if SystemAppearance.increasesContrast {
                    Capsule().strokeBorder(Color(nsColor: .separatorColor))
                }
            }
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
    }
}

struct StackGridView: View {
    let layout: StackLayout.Grid
    let entries: [StackEntry]
    let onOpen: (StackEntry) -> Void

    @State private var hovered: String?

    var body: some View {
        ScrollView(.vertical) {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.fixed(StackLayout.gridCell.width), spacing: 0),
                    count: layout.columns),
                spacing: 0
            ) {
                ForEach(entries) { entry in
                    Button { onOpen(entry) } label: { cell(for: entry) }
                        .buttonStyle(StackButtonStyle())
                        .onHover { hovered = $0 ? entry.id : hovered == entry.id ? nil : hovered }
                }
            }
            .padding(StackLayout.gridPadding)
        }
        .scrollDisabled(!layout.scrolls)
    }

    private func cell(for entry: StackEntry) -> some View {
        VStack(spacing: 4) {
            StackIcon(entry: entry)
                .frame(width: 60, height: 60)
            Text(entry.label)
                .font(.system(size: 12))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(height: 32, alignment: .top)
        }
        .padding(.horizontal, 5)
        .frame(width: StackLayout.gridCell.width, height: StackLayout.gridCell.height)
        .background(
            Color.primary.opacity(hovered == entry.id ? 0.12 : 0),
            in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}
