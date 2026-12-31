import AppKit
import CoreText
import PilgecCore

/// Sadece çizimi değiştiren değerler menü çubuğunun önbellek anahtarına girer.
struct BatteryIcon: Equatable {
    enum Fill {
        case normal, charging, lowPower, critical

        func colors(dark: Bool) -> (background: NSColor, digits: NSColor) {
            switch self {
            case .normal:
                return dark ? (.white, .black) : (.black, .white)
            case .charging:
                return dark
                    ? (NSColor(srgbRed: 0.20, green: 0.88, blue: 0.43, alpha: 1), .black)
                    : (NSColor(srgbRed: 0.00, green: 0.50, blue: 0.24, alpha: 1), .white)
            case .lowPower:
                return (NSColor(srgbRed: 1, green: dark ? 0.82 : 0.71, blue: 0.04, alpha: 1), .black)
            case .critical:
                return dark
                    ? (NSColor(srgbRed: 1, green: 0.34, blue: 0.31, alpha: 1), .black)
                    : (NSColor(srgbRed: 0.84, green: 0.15, blue: 0.13, alpha: 1), .white)
            }
        }
    }

    static let size = NSSize(width: 37, height: 22)
    private static let body = CGRect(x: 1, y: 4, width: 32, height: 14)
    private static let interior = body.insetBy(dx: 1, dy: 1)
    private static let blue = NSColor(srgbRed: 10 / 255, green: 132 / 255, blue: 1, alpha: 1).cgColor
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .black)
    private static let compactFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .black)

    let percentage: Int
    let fill: Fill
    let indicator: PluggedInIndicator

    init(percentage: Int, charging: Bool, lowPower: Bool, indicator: PluggedInIndicator = .neutral) {
        self.percentage = min(100, max(0, percentage))
        self.indicator = charging || indicator == .coloredWatt ? .neutral : indicator
        if charging {
            fill = .charging
        } else if percentage <= 20 {
            fill = .critical
        } else {
            fill = lowPower ? .lowPower : .normal
        }
    }

    var accessibilityLabel: String {
        let label = "Pilgeç, pil %\(percentage)"
        let source = indicator == .neutral ? label : label + ", prizde bekliyor"
        switch fill {
        case .charging: return source + ", şarj oluyor"
        case .lowPower: return source + ", düşük güç modu"
        case .critical: return source + ", düşük pil"
        case .normal: return source
        }
    }

    // Tek renkli vektör, rakamlarla aynı iki maskeden geçer.
    private static func bolt(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        path.move(to: point(0.78, 1))
        path.addLine(to: point(0, 0.41))
        path.addLine(to: point(0.40, 0.41))
        path.addLine(to: point(0.22, 0))
        path.addLine(to: point(1, 0.59))
        path.addLine(to: point(0.60, 0.59))
        path.closeSubpath()
        return path
    }

    func draw(in context: CGContext, dark: Bool, scale: CGFloat) {
        func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }

        let foreground: NSColor = dark ? .white : .black
        let outline = indicator == .blueOutline ? Self.blue : foreground.withAlphaComponent(0.68).cgColor
        let colors = fill.colors(dark: dark)
        let body = Self.body
        let interior = Self.interior
        context.setLineWidth(1)
        context.setStrokeColor(outline)
        context.addPath(CGPath(roundedRect: body.insetBy(dx: 0.5, dy: 0.5),
                               cornerWidth: 3, cornerHeight: 3, transform: nil))
        context.strokePath()

        // %0'da doluluk göstermeden durumu kutup ucunda belirt.
        let tipX = body.maxX + 1
        let blueTip = indicator == .blueTip || indicator == .blueOutline
        context.setFillColor(blueTip ? Self.blue : (percentage == 0 ? colors.background.cgColor : outline))
        context.move(to: CGPoint(x: tipX, y: body.midY - 3))
        context.addCurve(to: CGPoint(x: tipX, y: body.midY + 3),
                         control1: CGPoint(x: tipX + 2.7, y: body.midY - 2),
                         control2: CGPoint(x: tipX + 2.7, y: body.midY + 2))
        context.fillPath()

        if indicator == .underline {
            let bar = CGRect(x: body.midX - 7, y: 1, width: 14, height: 2)
            let green = dark
                ? NSColor(srgbRed: 48 / 255, green: 209 / 255, blue: 88 / 255, alpha: 1)
                : NSColor(srgbRed: 0, green: 0.59, blue: 0.24, alpha: 1)
            context.setFillColor(green.cgColor)
            context.addPath(CGPath(roundedRect: bar, cornerWidth: 1, cornerHeight: 1, transform: nil))
            context.fillPath()
        }

        // İki maske aynı fiziksel pikselde buluşur. %1 ve %99 uçlarında bir pikseli koru.
        var width = pixel(interior.width * CGFloat(percentage) / 100)
        if (1...99).contains(percentage) {
            width = min(interior.width - 1 / scale, max(1 / scale, width))
        }
        let (filled, empty) = interior.divided(atDistance: width, from: .minXEdge)
        context.addPath(CGPath(roundedRect: interior, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        context.clip()
        context.setFillColor(colors.background.cgColor)
        context.fill(filled)

        let hasBolt = indicator == .insideBolt
        let compact = hasBolt && percentage == 100
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(percentage), attributes: [
            .font: compact ? Self.compactFont : Self.font, .kern: compact ? 0.25 : 0.5,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let boltWidth: CGFloat = compact ? 6 : 7
        let extra = hasBolt ? boltWidth + pixel(1.5) : 0
        let origin = CGPoint(x: pixel(body.midX - ink.midX - extra / 2), y: pixel(body.midY - ink.midY))
        let bolt = hasBolt ? Self.bolt(in: CGRect(
            x: pixel(body.midX + (ink.width + extra) / 2) - boltWidth,
            y: body.midY - 5, width: boltWidth, height: 10
        )) : nil
        func drawContent(in mask: CGRect, color: NSColor) {
            guard !mask.isEmpty else { return }
            context.saveGState()
            context.clip(to: mask)
            context.setFillColor(color.cgColor)
            context.textPosition = origin
            CTLineDraw(line, context)
            if let bolt {
                context.addPath(bolt)
                context.fillPath()
            }
            context.restoreGState()
        }
        drawContent(in: filled, color: colors.digits)
        drawContent(in: empty, color: foreground)
    }
}
