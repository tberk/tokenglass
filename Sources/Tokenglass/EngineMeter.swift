import AppKit
import TokenglassCore

/// The tachometer drawn into Tokenglass's menu bar icon, one look per theme.
@MainActor
enum EngineMeter {
    /// Default theme: a plain dial in the menu bar's text color,
    /// and the update dot in the corner when there is one.
    static func image(_ dial: EngineDial, update: Bool) -> NSImage {
        let size = NSSize(width: 24, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            drawStandard(dial, update: update)
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Width the neon dial takes inside the Neon Coast pill.
    static let neonWidth: CGFloat = 17

    // MARK: Drawing

    private static func angle(_ f: Double) -> Double { 210 - 240 * f }

    private static func point(_ c: NSPoint, _ f: Double, _ radius: Double) -> NSPoint {
        let a = angle(f) * .pi / 180
        return NSPoint(x: c.x + radius * cos(a), y: c.y + radius * sin(a))
    }

    private static func drawStandard(_ dial: EngineDial, update: Bool) {
        let c = NSPoint(x: 13, y: 7), r = 8.5
        let ink = NSColor.labelColor
        let redFrom = EngineDial.redFraction

        let arc = NSBezierPath()
        arc.appendArc(withCenter: c, radius: r, startAngle: angle(0), endAngle: angle(redFrom), clockwise: true)
        arc.lineWidth = 1.2
        ink.withAlphaComponent(0.55).setStroke()
        arc.stroke()

        let red = NSBezierPath()
        red.appendArc(withCenter: c, radius: r, startAngle: angle(redFrom), endAngle: angle(1), clockwise: true)
        red.lineWidth = 2
        NSColor.systemRed.setStroke()
        red.stroke()

        ticks(c, r, ink.withAlphaComponent(0.55))

        let needle = NSBezierPath()
        needle.move(to: c)
        needle.line(to: point(c, dial.fraction, r - 0.5))
        needle.lineWidth = 1.4
        needle.lineCapStyle = .round
        (dial.limit ? NSColor.systemRed : ink).setStroke()
        needle.stroke()
        ink.setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 1.6, y: c.y - 1.6, width: 3.2, height: 3.2)).fill()

        if update {
            NSColor.systemBlue.setFill()
            NSBezierPath(ovalIn: NSRect(x: 19, y: 12, width: 5, height: 5)).fill()
        }
    }

    /// Neon Coast: a glowing dial, pink sliding into orange, a cyan needle and a hot red zone.
    /// Drawn inside the pill, after the text.
    static func drawNeon(_ dial: EngineDial, in rect: NSRect) {
        let c = NSPoint(x: rect.minX + 8, y: rect.minY + 5.5), r = 7.0
        let redFrom = EngineDial.redFraction
        let pink = hex(0xFF8AC2), orange = hex(0xFFB36B), cyan = hex(0x64F7F6), hot = hex(0xFF3D7F)

        NSGraphicsContext.saveGraphicsState()
        // Short segments, so the color can slide along the arc.
        let steps = 24
        for k in 0..<steps {
            let a = redFrom * Double(k) / Double(steps), b = redFrom * Double(k + 1) / Double(steps)
            let seg = NSBezierPath()
            seg.appendArc(withCenter: c, radius: r, startAngle: angle(a), endAngle: angle(b), clockwise: true)
            seg.lineWidth = 1.3
            (pink.blended(withFraction: CGFloat(k) / CGFloat(steps - 1), of: orange) ?? pink).setStroke()
            seg.stroke()
        }
        glow(hot, 3)
        let red = NSBezierPath()
        red.appendArc(withCenter: c, radius: r, startAngle: angle(redFrom), endAngle: angle(1), clockwise: true)
        red.lineWidth = 2
        hot.setStroke()
        red.stroke()
        NSGraphicsContext.restoreGraphicsState()

        ticks(c, r, cyan.withAlphaComponent(0.45))

        NSGraphicsContext.saveGraphicsState()
        let tip = dial.limit ? hot : cyan
        glow(tip, dial.limit ? 4 : 2.5)
        let needle = NSBezierPath()
        needle.move(to: c)
        needle.line(to: point(c, dial.fraction, r + 0.5))
        needle.lineWidth = 1.4
        needle.lineCapStyle = .round
        tip.setStroke()
        needle.stroke()
        hex(0x8FF3EC).setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 1.5, y: c.y - 1.5, width: 3, height: 3)).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A tick per 1000 RPM.
    private static func ticks(_ c: NSPoint, _ r: Double, _ color: NSColor) {
        let path = NSBezierPath()
        for k in 0...Int(EngineDial.maxRPM / 1000) {
            let f = Double(k) * 1000 / EngineDial.maxRPM
            path.move(to: point(c, f, r - 2))
            path.line(to: point(c, f, r))
        }
        path.lineWidth = 0.8
        color.setStroke()
        path.stroke()
    }

    private static func glow(_ color: NSColor, _ radius: CGFloat) {
        let shadow = NSShadow()
        shadow.shadowColor = color.withAlphaComponent(0.9)
        shadow.shadowBlurRadius = radius
        shadow.shadowOffset = .zero
        shadow.set()
    }

    private static func hex(_ v: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
