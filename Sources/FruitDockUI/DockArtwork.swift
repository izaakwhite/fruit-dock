import AppKit

/// Icons Apple's Dock draws itself rather than taking from a file.
@MainActor
enum DockArtwork {
    /// Drawn at any size, so this only sets the proportions.
    private static let canvas = NSSize(width: 128, height: 128)

    /// The rounded square inside an icon's canvas: 824 of 1024 points.
    private static func plate(in rect: NSRect) -> NSRect {
        rect.insetBy(dx: rect.width * 0.0977, dy: rect.height * 0.0977)
    }

    /// A minimised window: its picture with the application's icon in the
    /// corner. Proportions measured from Apple's Dock on macOS 26.
    static func minimizedWindow(_ picture: NSImage, icon: NSImage) -> NSImage {
        NSImage(size: canvas, flipped: false) { rect in
            let side = rect.width * 0.91
            let longest = max(picture.size.width, picture.size.height, 1)
            let size = NSSize(
                width: picture.size.width / longest * side,
                height: picture.size.height / longest * side)
            let frame = NSRect(
                x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                width: size.width, height: size.height)
            picture.draw(in: frame)

            // Its artwork, not its canvas, meets the window's right edge.
            let badge = rect.width * 0.38
            let inset = badge * 0.0977
            icon.draw(in: NSRect(
                x: frame.maxX - badge + inset, y: max(frame.minY - badge * 0.35, 0),
                width: badge, height: badge))
            return true
        }
    }

    /// Calendar, showing `date`. Its file only holds a generic icon; the date
    /// comes from a plug-in the Dock alone loads.
    static func calendar(showing date: Date) -> NSImage {
        let weekday = date.formatted(.dateTime.weekday(.abbreviated))
        let day = date.formatted(.dateTime.day())

        return NSImage(size: canvas, flipped: false) { rect in
            let plate = plate(in: rect)
            let shape = NSBezierPath(
                roundedRect: plate, xRadius: plate.width * 0.225, yRadius: plate.width * 0.225)
            NSGradient(starting: NSColor(white: 0.93, alpha: 1), ending: .white)?
                .draw(in: shape, angle: 90)

            func draw(_ text: String, size: CGFloat, weight: NSFont.Weight, colour: NSColor,
                      centre: CGFloat) {
                let string = NSAttributedString(string: text, attributes: [
                    .font: NSFont.systemFont(ofSize: plate.height * size, weight: weight),
                    .foregroundColor: colour,
                ])
                let bounds = string.size()
                string.draw(at: NSPoint(
                    x: plate.midX - bounds.width / 2,
                    y: plate.minY + plate.height * centre - bounds.height / 2))
            }
            draw(weekday, size: 0.22, weight: .semibold,
                 colour: NSColor(srgbRed: 0.93, green: 0.23, blue: 0.2, alpha: 1), centre: 0.79)
            draw(day, size: 0.56, weight: .regular, colour: NSColor(white: 0.12, alpha: 1),
                 centre: 0.4)
            return true
        }
    }
}

/// An unread badge over the corner of an icon.
@MainActor
final class BadgeView: NSView {
    var label: String? {
        didSet { if label != oldValue { needsDisplay = true } }
    }

    /// The icon beneath takes the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let label, !label.isEmpty else { return }
        // Proportions measured from Apple's Dock on macOS 26.
        let side = bounds.width
        let height = side * 0.36
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: side * 0.21),
            .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        let width = min(max(height, size.width + height * 0.3), side)
        let badge = NSRect(
            x: min(side * 0.81 - width / 2, side - width), y: side * 0.82 - height / 2,
            width: width, height: height)

        NSColor.systemRed.setFill()
        NSBezierPath(roundedRect: badge, xRadius: height / 2, yRadius: height / 2).fill()
        text.draw(at: NSPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2))
    }
}
