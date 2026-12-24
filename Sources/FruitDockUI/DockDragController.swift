import AppKit
import FruitDockCore

/// Tracks drags that start on, or pass over, one dock.
///
/// A real dragging session rather than following the mouse by hand: the panel
/// never has keyboard focus, so Escape would not reach it, while the system
/// ends a session on Escape whoever has focus. It also carries the icon beyond
/// the dock's own window.
@MainActor
final class DockDragController: NSObject {
    weak var handler: (any DockDragHandling)?
    private weak var bar: DockBarView?

    /// An application picked up from this dock.
    private struct Lift {
        var application: ApplicationInfo
        var placement: DockDragPlacement = .home
        var hasMoved = false
        /// From the pointer to the middle of the icon it is holding.
        var grabOffset: NSSize = .zero
        /// The dock it is over, when that is not the one it came from.
        weak var host: DockDragController?
        var wasTakenByHost = false
    }
    private var lift: Lift? { didSet { reportActivity() } }

    /// Something over this dock that came from elsewhere.
    private struct Visit {
        var application: ApplicationInfo?
        var files: [String]
        var placement: DockDragPlacement = .home
        var target: (element: DockElement, action: FileDropAction)?
        /// `draggingUpdated` repeats many times a second even while still, and
        /// asking whether an app can open a file goes to Launch Services.
        var actions: [ActionKey: FileDropAction?] = [:]
        struct ActionKey: Hashable { var element: String; var permitted: FileDropPermissions }
    }
    private var visit: Visit? { didSet { reportActivity() } }

    /// Reports where the held icon is on screen while releasing it would remove
    /// it, and nil once it no longer would.
    var onRemovable: (NSRect?) -> Void = { _ in }
    private var isLabelled = false

    /// Replaced in tests, where a real session would take over the pointer.
    lazy var startSession: (NSDraggingItem, NSEvent) -> Void = { [weak self] item, event in
        guard let self, let bar = self.bar else { return }
        let session = bar.beginDraggingSession(with: [item], event: event, source: self)
        session.draggingFormation = .none
    }

    init(bar: DockBarView) {
        self.bar = bar
    }

    /// Whether the dock is showing a drag, and so should not also magnify or
    /// name the tile beneath the pointer.
    var isActive: Bool { lift != nil || visit != nil }

    /// Called when `isActive` changes.
    var onActiveChange: (Bool) -> Void = { _ in }
    private var wasActive = false

    private func reportActivity() {
        guard isActive != wasActive else { return }
        wasActive = isActive
        onActiveChange(isActive)
    }

    // MARK: - Dragging a tile out of this dock

    /// Starts dragging the element at `index`.
    func begin(at index: Int, with event: NSEvent) {
        guard lift == nil, let bar, let picture = bar.picture(at: index),
              pickUp(at: index, from: event.locationInWindow)
        else { return }

        let item = NSDraggingItem(pasteboardWriter: Self.pasteboardItem())
        item.setDraggingFrame(picture.frame, contents: picture.image)
        startSession(item, event)
    }

    /// - Parameter point: where the pointer is, in the bar's window.
    @discardableResult
    func pickUp(at index: Int, from point: NSPoint) -> Bool {
        guard let bar, bar.elements.indices.contains(index),
              DockDragRules.canLift(bar.elements[index]),
              let application = bar.elements[index].entry?.application,
              let picture = bar.picture(at: index)
        else { return false }

        let grab = bar.convert(point, from: nil)
        lift = Lift(
            application: application,
            grabOffset: NSSize(
                width: picture.frame.midX - grab.x, height: picture.frame.midY - grab.y))
        handler?.beginDrag()
        bar.dragDidBegin()
        show(.home)
        return true
    }

    /// Follows the pointer, which may be anywhere on any screen.
    func move(to screenPoint: NSPoint) {
        guard var lift, let bar, let window = bar.window else { return }

        lift.placement = lift.host == nil
            ? placement(
                of: lift.application, at: window.convertPoint(fromScreen: screenPoint),
                hasMoved: lift.hasMoved)
            : .home
        if case .insert = lift.placement { lift.hasMoved = true }

        if self.lift?.placement != lift.placement { show(lift.placement) }
        self.lift = lift
        showRemoveLabel(lift.placement == .remove, at: screenPoint)
    }

    /// Ends the drag, doing what the last placement promised.
    ///
    /// - Parameter isCancelled: true for Escape, which must change nothing.
    func finish(isCancelled: Bool) {
        guard let lift else { return }
        self.lift = nil
        showRemoveLabel(false, at: .zero)
        bar?.show(nil, animated: false)

        if !isCancelled, !lift.wasTakenByHost {
            switch lift.placement {
            case .insert(let index): handler?.pin(lift.application, at: index)
            case .remove: handler?.unpin(lift.application)
            case .home: break
            }
        }
        // Last, so that the held changes and this one are drawn together.
        handler?.endDrag()
    }

    /// Abandons whatever is going on, for a dock being taken off the screen.
    /// The session itself may outlive it and has to find nothing left to do.
    func cancel() {
        finish(isCancelled: true)
        endVisit()
    }

    private func showRemoveLabel(_ isShown: Bool, at point: NSPoint) {
        guard isShown, let lift, let bar else {
            if isLabelled { onRemovable(nil) }
            isLabelled = false
            return
        }
        isLabelled = true
        let size = bar.iconSize
        onRemovable(NSRect(
            x: point.x + lift.grabOffset.width - size / 2,
            y: point.y + lift.grabOffset.height - size / 2,
            width: size, height: size))
    }

    // MARK: - Dragging something over this dock

    func enter(_ info: any NSDraggingInfo) -> NSDragOperation {
        endVisit()
        let source = info.draggingSource as? DockDragController
        if source !== self {
            let application = source?.lift?.application
            let files = source == nil ? Self.files(on: info.draggingPasteboard) : []
            guard application != nil || !files.isEmpty else { return [] }

            source?.lift?.host = self
            visit = Visit(
                application: application ?? Self.application(from: files), files: files)
            handler?.beginDrag()
            bar?.dragDidBegin()
        }
        return update(info)
    }

    func update(_ info: any NSDraggingInfo) -> NSDragOperation {
        let offered = info.draggingSourceOperationMask

        // This dock's own tile is followed by `move`, which also hears about it
        // outside the window. Accepting only stops the icon flying home.
        if info.draggingSource as? DockDragController === self {
            if case .insert = lift?.placement { return .move.intersection(offered) }
            return []
        }

        updateVisit(at: info.draggingLocation, permitted: Self.permissions(for: offered))
        guard let visit else { return [] }

        // Refusing here is what makes the pointer say so.
        if case .insert = visit.placement { return Self.harmless(offered) }
        return switch visit.target?.action {
        case nil: []
        case .open: Self.harmless(offered)
        case .copy: .copy
        case .move, .trash: offered.contains(.move) ? .move : .generic
        }
    }

    /// - Parameter point: in the bar's window.
    func updateVisit(at point: NSPoint, permitted: FileDropPermissions) {
        guard var visit, let bar else { return }
        let previous = visit.placement

        visit.placement = visit.application
            .map { placement(of: $0, at: point, hasMoved: true) } ?? .home
        // Only its own dock can remove something.
        if visit.placement == .remove { visit.placement = .home }

        visit.target = nil
        var highlighted: Int?
        if visit.placement == .home, !visit.files.isEmpty,
           let index = bar.tileIndex(at: bar.convert(point, from: nil)) {
            let element = bar.elements[index]
            let key = Visit.ActionKey(element: element.id, permitted: permitted)
            let action = visit.actions[key]
                ?? handler?.action(for: visit.files, on: element, permitted: permitted)
            visit.actions[key] = .some(action)
            if let action {
                visit.target = (element, action)
                highlighted = index
            }
        }

        self.visit = visit
        if visit.placement != previous {
            if visit.placement == .home {
                bar.show(nil, animated: true)
            } else if let application = visit.application {
                show(visit.placement, moving: application)
            }
        }
        bar.highlight(highlighted)
    }

    /// Begins a visit without a system drag behind it, for tests.
    func beginVisit(files: [String], application: ApplicationInfo?) {
        visit = Visit(application: application, files: files)
        handler?.beginDrag()
        bar?.dragDidBegin()
    }

    /// Carries out the drop. False refuses it, and the icon flies back.
    func drop(from source: DockDragController? = nil) -> Bool {
        if source === self { return true }
        guard let visit, let bar else { return false }
        defer { endVisit() }

        if case .insert(let index) = visit.placement, let application = visit.application {
            source?.lift?.wasTakenByHost = true
            handler?.pin(application, at: index)
            return true
        }
        guard let target = visit.target else { return false }
        bar.didOpenByDrop(on: target.element)
        handler?.perform(target.action, with: visit.files, on: bar.displayID)
        return true
    }

    func exit(_ source: DockDragController? = nil) {
        if source?.lift?.host === self { source?.lift?.host = nil }
        endVisit()
    }

    /// Reached by more than one route, since AppKit reports a drop, a departure
    /// and the drag's end separately and not always all three.
    private func endVisit() {
        guard visit != nil else { return }
        visit = nil
        bar?.highlight(nil)
        bar?.show(nil, animated: true)
        handler?.endDrag()
    }

    // MARK: - Shared

    private func placement(
        of application: ApplicationInfo, at point: NSPoint, hasMoved: Bool
    ) -> DockDragPlacement {
        guard let bar else { return .home }
        return DockDragRules.placement(
            of: application.bundleIdentifier, in: bar.elements,
            cursor: bar.dragCursor(at: bar.convert(point, from: nil)),
            iconSize: bar.iconSize, hasMoved: hasMoved, metrics: DockBarView.metrics)
    }

    private func show(_ placement: DockDragPlacement, moving application: ApplicationInfo? = nil) {
        guard let bar, let application = application ?? lift?.application else { return }
        bar.show(
            DockDragRules.arrangement(
                of: bar.elements, moving: application.bundleIdentifier, placement: placement),
            animated: true)
    }

    // MARK: - Pasteboards

    /// Carries nothing: the drag is recognised by its source, and a type of our
    /// own means no other app offers to take it.
    static let tileType = NSPasteboard.PasteboardType("com.izaakwhite.fruit-dock.tile")

    private static func pasteboardItem() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setData(Data(), forType: tileType)
        return item
    }

    private static func files(on pasteboard: NSPasteboard) -> [String] {
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return (urls ?? []).map(\.path)
    }

    /// A single application is offered a place; several are only files.
    static func application(from files: [String]) -> ApplicationInfo? {
        guard files.count == 1, let path = files.first else { return nil }
        return InstalledApplicationScanner.application(at: URL(fileURLWithPath: path))
    }

    /// `.generic` is what is left while Command is held, which asks to move.
    private static func permissions(for offered: NSDragOperation) -> FileDropPermissions {
        var permitted: FileDropPermissions = []
        if offered.contains(.copy) { permitted.insert(.copy) }
        if !offered.isDisjoint(with: [.move, .generic]) { permitted.insert(.move) }
        return permitted
    }

    /// For drops that leave the files alone. Never `.move` if avoidable, which
    /// tells some sources that their file is gone.
    private static func harmless(_ offered: NSDragOperation) -> NSDragOperation {
        for operation in [NSDragOperation.generic, .link, .copy, .move]
        where offered.contains(operation) { return operation }
        return []
    }
}

// MARK: - NSDraggingSource

extension DockDragController: NSDraggingSource {
    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    /// Option and Command mean nothing here, but would otherwise narrow what is
    /// offered to nothing.
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        move(to: screenPoint)
        // Flies back only when it is going back.
        session.animatesToStartingPositionsOnCancelOrFail =
            lift?.placement == .home && !SystemAppearance.reducesMotion
    }

    func draggingSession(
        _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
        // AppKit reports Escape and a release over nothing alike. Escape leaves
        // the button down.
        let isButtonDown = NSEvent.pressedMouseButtons & 1 != 0
        finish(isCancelled: operation.isEmpty && isButtonDown)
    }
}

// MARK: - NSDraggingDestination

extension DockBarView {
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragging.enter(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragging.update(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dragging.exit(sender?.draggingSource as? DockDragController)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        dragging.exit(sender.draggingSource as? DockDragController)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dragging.drop(from: sender.draggingSource as? DockDragController)
    }
}
