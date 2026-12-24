import AppKit
import FruitDockCore

/// Holds a dock's contents and slides them out of its window.
///
/// The window stays where it is and clips what leaves it. Moving the window off
/// the display instead would carry the dock onto whichever display is beyond.
@MainActor
final class SlidingContentView: NSView {
    private let edge: DockEdge

    var content = NSView() {
        didSet {
            oldValue.removeFromSuperview()
            addSubview(content)
            place()
        }
    }

    /// The part of the window between the contents and the display's edge. The
    /// window has to reach the edge, or the dock would be cut off short of it.
    var edgeInset: CGFloat = 0 { didSet { place() } }

    /// How far the contents move to be fully out of the window.
    var travel: CGFloat = 0 { didSet { place() } }

    /// The window's shadow is cut from what is visible in it.
    var onSlide: () -> Void = {}

    /// Reports that the window has been taken off screen.
    var onGone: () -> Void = {}

    private(set) var isRevealed = true

    /// 0 when shown, 1 when gone. Animatable through `animator()`.
    @objc dynamic var hiddenFraction: CGFloat = 0 {
        didSet {
            guard hiddenFraction != oldValue else { return }
            place()
            onSlide()
        }
    }

    init(edge: DockEdge) {
        self.edge = edge
        super.init(frame: .zero)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override class func defaultAnimation(
        forKey key: NSAnimatablePropertyKey
    ) -> Any? {
        key == "hiddenFraction" ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }

    /// Shows or hides the dock, taking its window off screen once it has gone.
    ///
    /// Taken off screen rather than told to ignore the mouse. Setting
    /// `ignoresMouseEvents` at all, even back to false, stops AppKit passing
    /// clicks through a window's transparent parts, and the room kept for
    /// magnification would swallow them from then on.
    func setRevealed(_ revealed: Bool, duration: TimeInterval) {
        isRevealed = revealed
        let target: CGFloat = revealed ? 0 : 1
        if revealed { window?.orderFrontRegardless() }

        guard duration > 0 else {
            // Through the animator as well, which ends any slide in progress.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                animator().hiddenFraction = target
            }
            hiddenFraction = target
            if !revealed { leaveScreen() }
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().hiddenFraction = target
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // It may have been called back while it was leaving.
                guard let self, !self.isRevealed else { return }
                self.leaveScreen()
            }
        }
    }

    private func leaveScreen() {
        window?.orderOut(nil)
        onGone()
    }

    /// Where the contents are when shown, in this view.
    var restingContentFrame: NSRect {
        var frame = bounds
        switch edge {
        case .bottom:
            frame.origin.y += edgeInset
            frame.size.height -= edgeInset
        case .top:
            frame.size.height -= edgeInset
        case .left:
            frame.origin.x += edgeInset
            frame.size.width -= edgeInset
        case .right:
            frame.size.width -= edgeInset
        }
        return frame
    }

    private func place() {
        let resting = restingContentFrame
        let distance = travel * hiddenFraction
        let target = switch edge {
        case .bottom: resting.offsetBy(dx: 0, dy: -distance)
        case .top: resting.offsetBy(dx: 0, dy: distance)
        case .left: resting.offsetBy(dx: -distance, dy: 0)
        case .right: resting.offsetBy(dx: distance, dy: 0)
        }
        if content.frame != target { content.frame = target }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }
}
