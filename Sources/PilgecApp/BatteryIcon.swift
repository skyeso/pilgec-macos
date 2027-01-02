import AppKit
import CoreText
import PilgecCore

/// Sadece çizimi değiştiren değerler menü çubuğunun önbellek anahtarına girer.
struct BatteryIcon: Equatable {
    enum Style: CaseIterable {
        case lightBox, darkBackground
    }

    enum Fill {
        case normal, charging, lowPower, critical

        var lightBoxColor: NSColor {
            switch self {
            case .normal:   return BatteryIcon.gray(0.94)
            case .charging: return NSColor(srgbRed: 0.20, green: 0.88, blue: 0.43, alpha: 1)
            case .lowPower: return NSColor(srgbRed: 1, green: 0.82, blue: 0.04, alpha: 1)
            case .critical: return NSColor(srgbRed: 1, green: 0.32, blue: 0.29, alpha: 1)
            }
        }

        func color(dark: Bool) -> NSColor {
            switch self {
            case .normal:
                return dark ? NSColor.white.withAlphaComponent(0.48) : BatteryIcon.gray(0.08)
            case .charging:
                return dark
                    ? NSColor(srgbRed: 30 / 255, green: 142 / 255, blue: 62 / 255, alpha: 1)
                    : NSColor(srgbRed: 0.00, green: 0.50, blue: 0.24, alpha: 1)
            case .lowPower:
                return dark
                    ? NSColor(srgbRed: 0.63, green: 0.42, blue: 0.00, alpha: 1)
                    : NSColor(srgbRed: 0.69, green: 0.48, blue: 0, alpha: 1)
            case .critical:
                return NSColor(srgbRed: 0.84, green: 0.15, blue: 0.13, alpha: 1)
            }
        }
    }

    private static func gray(_ value: CGFloat) -> NSColor {
        NSColor(srgbRed: value, green: value, blue: value, alpha: 1)
    }

    static let size = NSSize(width: 37, height: 22)
    private static let body = CGRect(x: 2, y: 4, width: 30, height: 14)
    private static let cornerRadius: CGFloat = 4
    private static let bodyPath = CGPath(roundedRect: body, cornerWidth: cornerRadius,
                                         cornerHeight: cornerRadius, transform: nil)
    private static let blue = NSColor(srgbRed: 10 / 255, green: 132 / 255, blue: 1, alpha: 1).cgColor
    private static let roundedFont = rounded(.monospacedDigitSystemFont(ofSize: 11.5, weight: .heavy))
    private static let roundedCompactFont = rounded(.systemFont(ofSize: 11, weight: .heavy))

    private static func rounded(_ font: NSFont) -> NSFont {
        guard let descriptor = font.fontDescriptor.withDesign(.rounded) else { return font }
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    // Koyu modda Watt ile aynı rakamları kullan. Üç haneli yüzdeyi gövdeye sığdır.
    private static let darkNarrowFont = NSFont.systemFont(ofSize: 13.5, weight: .heavy, width: .condensed)
    private static let darkCompactFont = NSFont.systemFont(ofSize: 13.5, weight: .heavy, width: .compressed)
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 14.5, weight: .bold)
    private static let narrowFont = NSFont.systemFont(ofSize: 14.5, weight: .bold, width: .condensed)
    private static let compactFont = NSFont.systemFont(ofSize: 13, weight: .bold, width: .compressed)

    let percentage: Int
    let fill: Fill
    let indicator: PluggedInIndicator
    let style: Style

    init(percentage: Int, charging: Bool, lowPower: Bool, indicator: PluggedInIndicator = .neutral,
         style: Style = .lightBox) {
        self.percentage = min(100, max(0, percentage))
        self.style = style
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

    private static func bolt(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        path.move(to: point(0.80, 1))
        path.addLine(to: point(0, 0.42))
        path.addLine(to: point(0.42, 0.42))
        path.addLine(to: point(0.20, 0))
        path.addLine(to: point(1, 0.58))
        path.addLine(to: point(0.58, 0.58))
        path.closeSubpath()
        return path
    }

    func draw(in context: CGContext, dark: Bool, scale: CGFloat) {
        func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }

        context.setShouldSmoothFonts(false)
        context.setAllowsFontSmoothing(false)
        context.setShouldAntialias(true)

        let lightBox = style == .lightBox
        let translucent = dark && !lightBox
        let foreground: NSColor = dark ? .white : .black
        let inkColor: NSColor = lightBox ? .black : .white
        let fillColor = lightBox ? fill.lightBoxColor : fill.color(dark: dark)
        let blueOutline = indicator == .blueOutline
        let body = Self.body

        // Dolgu ve boş zemin aynı gövdeyi uçtan uca kaplar.
        var width = pixel(body.width * CGFloat(percentage) / 100)
        if (1...99).contains(percentage) {
            // Opak mavi çerçevenin yanında da en az bir piksel görünsün.
            let minimum = (blueOutline ? 1 : 0) + 1 / scale
            width = min(body.width - minimum, max(minimum, width))
        }
        let (filled, empty) = body.divided(atDistance: width, from: .minXEdge)
        context.saveGState()
        context.addPath(Self.bodyPath)
        context.clip()
        let emptyColor = translucent ? NSColor.white.withAlphaComponent(0.22) : Self.gray(lightBox ? 0.62 : 0.40)
        context.setFillColor(emptyColor.cgColor)
        context.fill(empty)
        context.setFillColor(fillColor.cgColor)
        context.fill(filled)

        // Aynı yolun içte kalan yarısı 0,5 pt kontur, mavi çerçevede 1 pt.
        context.setStrokeColor(blueOutline ? Self.blue : foreground.withAlphaComponent(translucent ? 0.34 : 0.55).cgColor)
        context.setLineWidth(blueOutline ? 2 : 1)
        context.addPath(Self.bodyPath)
        context.strokePath()
        context.restoreGState()

        // %0'da doluluk göstermeden durumu kutup ucunda belirt.
        let tipX = body.maxX + 1
        let blueTip = indicator == .blueTip || blueOutline
        let tip = percentage == 0 ? fillColor : foreground.withAlphaComponent(translucent ? 0.70 : 1)
        context.setFillColor(blueTip ? Self.blue : tip.cgColor)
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

        let hasBolt = fill == .charging || indicator == .insideBolt
        let compact = hasBolt && percentage == 100
        let font: NSFont
        let spacing: CGFloat
        if lightBox {
            font = compact ? Self.roundedCompactFont : Self.roundedFont
            spacing = 0
        } else if dark {
            font = compact ? Self.darkCompactFont : (percentage == 100 ? Self.darkNarrowFont : MenuBarContent.numberFont)
            spacing = 0
        } else {
            let narrow = percentage == 100 || (hasBolt && percentage >= 10)
            font = compact ? Self.compactFont : (narrow ? Self.narrowFont : Self.font)
            spacing = hasBolt && (10...99).contains(percentage) && scale == 1 ? 1.5 : 0.6
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .kern: spacing, .foregroundColor: inkColor
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(percentage), attributes: attributes))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        // Şimşeği görünen rakam yüksekliğine göre ölçekle ve son rakama hizala.
        let boltHeight = ink.height * (lightBox || dark ? 0.80 : 0.75)
        let boltWidth = boltHeight * (lightBox || dark ? 0.61 : 0.62)
        let boltGap: CGFloat = 1.5
        let extra = hasBolt ? boltWidth + boltGap : 0
        let origin = CGPoint(x: pixel(body.midX - ink.midX - extra / 2), y: pixel(body.midY - ink.midY))
        context.textPosition = origin
        CTLineDraw(line, context)
        if hasBolt {
            var bolt = CGRect(x: origin.x + ink.maxX + boltGap, y: origin.y + ink.midY - boltHeight / 2,
                              width: boltWidth, height: boltHeight)
            // 1× ekranda şimşeğin ince orta bandı bir pikseli tam kaplasın.
            if scale == 1 {
                bolt = bolt.offsetBy(dx: floor(bolt.midX) + 0.5 - bolt.midX,
                                     dy: floor(bolt.midY) + 0.5 - bolt.midY)
            }
            context.setFillColor(inkColor.cgColor)
            context.addPath(Self.bolt(in: bolt))
            context.fillPath()
        }
    }
}
