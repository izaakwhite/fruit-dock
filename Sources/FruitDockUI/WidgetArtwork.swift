import AppKit
import FruitDockCore

/// Draws widget tiles in the shape of the application icons beside them.
///
/// Drawn on demand rather than rendered once, so a tile is as sharp magnified
/// to 128 points as it is at rest. Every measurement is a fraction of the plate.
@MainActor
enum WidgetArtwork {
    private static let canvas = NSSize(width: 128, height: 128)

    static func image(for face: WidgetFace, isDark: Bool) -> NSImage {
        let palette = Palette(
            isDark: isDark, increasesContrast: SystemAppearance.increasesContrast)
        return NSImage(size: canvas, flipped: false) { rect in
            // 824 of 1024 points, as in Apple's icon template.
            let plate = rect.insetBy(dx: rect.width * 0.0977, dy: rect.height * 0.0977)
            let painter = Painter(plate: plate, palette: palette)
            painter.drawPlate()
            painter.draw(face)
            return true
        }
    }
}

private struct Palette {
    let top, bottom, edge, ink, faint, track: NSColor
    let green, blue, purple, red, orange: NSColor

    init(isDark: Bool, increasesContrast: Bool) {
        func grey(_ white: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
            NSColor(srgbRed: white, green: white, blue: white, alpha: alpha)
        }
        func colour(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
            NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
        }
        top = isDark ? grey(0.25) : grey(1)
        bottom = isDark ? grey(0.11) : grey(0.92)
        ink = isDark ? grey(1) : grey(0.11)
        faint = isDark
            ? grey(1, increasesContrast ? 0.85 : 0.62) : grey(0, increasesContrast ? 0.8 : 0.58)
        track = isDark
            ? grey(1, increasesContrast ? 0.4 : 0.17) : grey(0, increasesContrast ? 0.35 : 0.12)
        edge = isDark
            ? grey(1, increasesContrast ? 0.6 : 0.16) : grey(0, increasesContrast ? 0.5 : 0.1)

        // The system colours for each appearance, spelled out: the plate
        // follows the icon style, which semantic colours know nothing about.
        green = isDark ? colour(0.19, 0.82, 0.35) : colour(0.20, 0.78, 0.35)
        blue = isDark ? colour(0.04, 0.52, 1) : colour(0, 0.48, 1)
        purple = isDark ? colour(0.75, 0.35, 0.95) : colour(0.69, 0.32, 0.87)
        red = isDark ? colour(1, 0.27, 0.23) : colour(1, 0.23, 0.19)
        orange = isDark ? colour(1, 0.62, 0.04) : colour(1, 0.58, 0)
    }
}

@MainActor
private struct Painter {
    let plate: NSRect
    let palette: Palette

    private var side: CGFloat { plate.width }
    private func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
        NSPoint(x: plate.minX + side * x, y: plate.minY + side * y)
    }

    func drawPlate() {
        let radius = side * 0.225
        let shape = NSBezierPath(roundedRect: plate, xRadius: radius, yRadius: radius)
        NSGradient(starting: palette.bottom, ending: palette.top)?.draw(in: shape, angle: 90)

        // Without an edge a white plate disappears into a light dock.
        let width = max(side * 0.01, 0.5)
        let edge = NSBezierPath(
            roundedRect: plate.insetBy(dx: width / 2, dy: width / 2),
            xRadius: radius - width / 2, yRadius: radius - width / 2)
        edge.lineWidth = width
        palette.edge.setStroke()
        edge.stroke()
    }

    func draw(_ face: WidgetFace) {
        switch face {
        case .analogueClock(let hourHand, let minuteHand):
            drawAnalogue(hourHand: hourHand, minuteHand: minuteHand)
        case .digitalClock(let time, let period):
            drawDigital(time: time, period: period)
        case .battery(let percent, let symbol):
            drawBattery(percent: percent, symbol: symbol)
        case .gauge(let kind, let percent, let isHigh):
            drawGauge(kind, percent: percent, isHigh: isHigh)
        case .storage(let free, let unit, let usedPercent, let isLow):
            drawStorage(free: free, unit: unit, usedPercent: usedPercent, isLow: isLow)
        }
    }

    // MARK: - Faces

    private func drawAnalogue(hourHand: Double, minuteHand: Double) {
        for hour in 0..<12 {
            let isQuarter = hour.isMultiple(of: 3)
            line(angle: Double(hour) * 30, from: isQuarter ? 0.33 : 0.36, to: 0.42,
                 width: isQuarter ? 0.034 : 0.022, colour: isQuarter ? palette.ink : palette.faint)
        }
        line(angle: hourHand, from: 0, to: 0.21, width: 0.065, colour: palette.ink)
        line(angle: minuteHand, from: 0, to: 0.34, width: 0.045, colour: palette.ink)
        dot(diameter: 0.11, colour: palette.orange)
    }

    /// A line outwards from the centre, `angle` degrees clockwise from twelve.
    private func line(
        angle: Double, from: CGFloat, to: CGFloat, width: CGFloat, colour: NSColor
    ) {
        let radians = angle * .pi / 180
        func at(_ distance: CGFloat) -> NSPoint {
            point(0.5 + sin(radians) * distance, 0.5 + cos(radians) * distance)
        }
        let path = NSBezierPath()
        path.move(to: at(from))
        path.line(to: at(to))
        path.lineWidth = side * width
        path.lineCapStyle = .round
        colour.setStroke()
        path.stroke()
    }

    private func dot(diameter: CGFloat, colour: NSColor) {
        let centre = point(0.5, 0.5)
        let size = side * diameter
        colour.setFill()
        NSBezierPath(ovalIn: NSRect(
            x: centre.x - size / 2, y: centre.y - size / 2, width: size, height: size)).fill()
    }

    private func drawDigital(time: String, period: String?) {
        text(time, size: 0.36, weight: .semibold, colour: palette.ink,
             centre: period == nil ? 0.5 : 0.56, fitting: 0.86)
        if let period {
            text(period, size: 0.19, weight: .semibold, colour: palette.orange, centre: 0.24)
        }
    }

    private func drawBattery(percent: Int, symbol: BatterySymbol?) {
        let body = NSRect(
            x: plate.minX + side * 0.15, y: plate.minY + side * 0.49,
            width: side * 0.64, height: side * 0.33)
        let stroke = side * 0.036
        let outline = NSBezierPath(
            roundedRect: body.insetBy(dx: stroke / 2, dy: stroke / 2),
            xRadius: side * 0.09, yRadius: side * 0.09)
        outline.lineWidth = stroke
        palette.faint.setStroke()
        outline.stroke()

        palette.faint.setFill()
        NSBezierPath(
            roundedRect: NSRect(
                x: body.maxX + side * 0.02, y: body.midY - side * 0.06,
                width: side * 0.036, height: side * 0.12),
            xRadius: side * 0.018, yRadius: side * 0.018).fill()

        let inside = body.insetBy(dx: stroke * 1.8, dy: stroke * 1.8)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(
            roundedRect: inside, xRadius: side * 0.05, yRadius: side * 0.05).addClip()
        (symbol == .low ? palette.red : palette.green).setFill()
        // Never quite nothing: an empty outline reads as a missing value.
        NSRect(
            x: inside.minX, y: inside.minY,
            width: inside.width * max(CGFloat(percent) / 100, 0.06), height: inside.height).fill()
        NSGraphicsContext.restoreGraphicsState()

        let name: String? = switch symbol {
        case .charging: "bolt.fill"
        case .pluggedIn: "powerplug.fill"
        case .low: "exclamationmark"
        case nil: nil
        }
        if let name { self.symbol(name, height: 0.22, centre: NSPoint(x: body.midX, y: body.midY)) }

        text("\(percent)%", size: 0.3, weight: .semibold, colour: palette.ink,
             centre: 0.28, fitting: 0.86)
    }

    /// An open ring, with the caption in its gap.
    private func drawGauge(_ kind: GaugeKind, percent: Int?, isHigh: Bool) {
        let (caption, usual) = switch kind {
        case .processor: ("CPU", palette.blue)
        case .memory: ("MEM", palette.purple)
        }
        let colour = isHigh ? palette.red : usual
        let start: CGFloat = 225
        let sweep: CGFloat = 270

        func arc(_ share: CGFloat, _ colour: NSColor) {
            let path = NSBezierPath()
            path.appendArc(
                withCenter: point(0.5, 0.48), radius: side * 0.355,
                startAngle: start, endAngle: start - sweep * share, clockwise: true)
            path.lineWidth = side * 0.085
            path.lineCapStyle = .round
            colour.setStroke()
            path.stroke()
        }
        arc(1, palette.track)
        if let percent, percent > 0 { arc(CGFloat(percent) / 100, colour) }

        text(percent.map(String.init) ?? "–", size: 0.33, weight: .semibold,
             colour: palette.ink, centre: 0.51, fitting: 0.52)
        text(caption, size: 0.16, weight: .bold, colour: palette.faint, centre: 0.17)
    }

    private func drawStorage(free: String, unit: String, usedPercent: Int, isLow: Bool) {
        text(free, size: 0.36, weight: .semibold, colour: palette.ink, centre: 0.7, fitting: 0.8)
        text(unit.isEmpty ? "" : "\(unit) free", size: 0.16, weight: .semibold,
             colour: palette.faint, centre: 0.42, fitting: 0.8)

        let bar = NSRect(
            x: plate.minX + side * 0.14, y: plate.minY + side * 0.17,
            width: side * 0.72, height: side * 0.12)
        let shape = NSBezierPath(
            roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2)
        palette.track.setFill()
        shape.fill()

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        (isLow ? palette.red : palette.orange).setFill()
        NSRect(
            x: bar.minX, y: bar.minY,
            width: bar.width * CGFloat(usedPercent) / 100, height: bar.height).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Marks

    /// Centred across the plate, and shrunk if need be to `fitting` of its
    /// width: a time or a size can be longer than the one it was designed with.
    private func text(
        _ string: String, size: CGFloat, weight: NSFont.Weight, colour: NSColor,
        centre: CGFloat, fitting: CGFloat = 1
    ) {
        func attributed(_ size: CGFloat) -> NSAttributedString {
            let plain = NSFont.systemFont(ofSize: size, weight: weight)
            let rounded = plain.fontDescriptor.withDesign(.rounded)
                .flatMap { NSFont(descriptor: $0, size: size) }
            return NSAttributedString(
                string: string, attributes: [.font: rounded ?? plain, .foregroundColor: colour])
        }
        var line = attributed(side * size)
        let widest = side * fitting
        if line.size().width > widest {
            line = attributed(side * size * widest / line.size().width)
        }
        let bounds = line.size()
        line.draw(at: NSPoint(
            x: plate.midX - bounds.width / 2,
            y: plate.minY + side * centre - bounds.height / 2))
    }

    /// With a halo in the plate's own shade, since the fill beneath it can stop
    /// anywhere and the mark has to read on both sides of that.
    private func symbol(_ name: String, height: CGFloat, centre: NSPoint) {
        let configuration = NSImage.SymbolConfiguration(pointSize: side * height, weight: .bold)
            .applying(.init(paletteColors: [palette.ink]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        else { return }

        let scale = side * height / image.size.height
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = palette.top
        shadow.shadowBlurRadius = side * 0.035
        shadow.set()
        image.draw(in: NSRect(
            x: centre.x - size.width / 2, y: centre.y - size.height / 2,
            width: size.width, height: size.height))
        NSGraphicsContext.restoreGraphicsState()
    }
}
