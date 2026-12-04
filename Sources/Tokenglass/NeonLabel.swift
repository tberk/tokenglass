import AppKit
import TokenglassCore

/// Neon Coast'nin menü çubuğu etiketi. Zemini kendinden olduğu için her duvar kâğıdında okunur.
@MainActor
enum NeonLabel {
    static func image(_ title: String, update: Bool, dial: EngineDial? = nil) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        // With the engine gauge, it goes last, after a separator like the one between tokens and cost.
        let text = NSMutableAttributedString(string: dial != nil && !title.isEmpty ? title + " ·" : title, attributes: [.font: font])
        let n = text.length
        // Renk, pembeden turuncuya harf harf akar.
        for i in 0..<n {
            let c = color(0xFF8AC2).blended(withFraction: CGFloat(i) / CGFloat(max(n - 1, 1)), of: color(0xFFB36B)) ?? .white
            text.addAttribute(.foregroundColor, value: c, range: NSRange(location: i, length: 1))
        }
        let line = text.size(), left: CGFloat = update ? 17 : 8, icon: CGFloat = 12
        let gauge: CGFloat = dial == nil ? 0 : 5 + EngineMeter.neonWidth
        // Yazısız (şerit açıkken) simge ortada kalsın.
        let size = NSSize(width: ceil(left + icon + (title.isEmpty ? 0 : 5 + line.width) + gauge + 8), height: 18)
        let image = NSImage(size: size, flipped: false) { box in
            let pill = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 8.5, yRadius: 8.5)
            NSGradient(starting: color(0x1B0B33), ending: color(0x3A124A))?.draw(in: pill, angle: -90)
            color(0xFF5FA8).withAlphaComponent(0.7).setStroke()
            pill.stroke()
            if update {
                color(0x8FF3EC).setFill()
                NSBezierPath(ovalIn: NSRect(x: 7, y: 6, width: 6, height: 6)).fill()
            }
            cocktail(NSRect(x: left, y: 3, width: icon, height: 12))
            text.draw(at: NSPoint(x: left + icon + 5, y: (box.height - line.height) / 2))
            if let dial {
                let x = left + icon + (title.isEmpty ? 0 : 5 + line.width) + 5
                EngineMeter.drawNeon(dial, in: NSRect(x: x, y: 3, width: EngineMeter.neonWidth, height: 12))
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Uzun kokteyl bardağı: gün batımı renginde içki, pipet ve kenarda portakal dilimi.
    nonisolated private static func cocktail(_ r: NSRect) {
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: r.minX + x, y: r.minY + y) }
        // Dilim ve pipet bardağın arkasında kalır.
        color(0xFFC65C).setFill()
        NSBezierPath(ovalIn: NSRect(x: r.minX + 6.6, y: r.minY + 7.2, width: 4.8, height: 4.8)).fill()
        let straw = NSBezierPath()
        straw.move(to: p(4.6, 6)); straw.line(to: p(3.3, 11.5))
        straw.lineWidth = 1; straw.lineCapStyle = .round
        color(0xFF8AC2).setStroke()
        straw.stroke()
        let drink = NSBezierPath()
        drink.move(to: p(2.1, 8)); drink.line(to: p(8.4, 8)); drink.line(to: p(7.7, 0.6)); drink.line(to: p(2.8, 0.6)); drink.close()
        NSGradient(starting: color(0xFF4F93), ending: color(0xFFB24D))?.draw(in: drink, angle: 90)
        let glass = NSBezierPath()
        glass.move(to: p(1.6, 10)); glass.line(to: p(2.5, 0.3)); glass.line(to: p(8, 0.3)); glass.line(to: p(8.9, 10))
        glass.lineWidth = 1; glass.lineCapStyle = .round; glass.lineJoinStyle = .round
        color(0x64F7F6).setStroke()
        glass.stroke()
    }

    nonisolated private static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
