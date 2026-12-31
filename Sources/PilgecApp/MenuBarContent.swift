import AppKit
import CoreText
import PilgecCore

extension MenuBarDisplayMode {
    /// Pil zaten yüzdeyi gösterir. Klasik tercihi değiştirmeden sadece watt düzenini al.
    var batteryMode: MenuBarDisplayMode {
        switch self {
        case .wattAndPercent, .wattOnly, .wattAndTime: return .wattAndPercent
        case .percentAndWatt, .signedBatteryWatt: return self
        case .percentOnly, .percentAndTime, .iconOnly: return .percentOnly
        }
    }
}

enum MenuBarContent: Equatable {
    struct Watt: Equatable {
        enum Tint {
            case neutral, waiting, charging

            func color(dark: Bool) -> NSColor {
                switch self {
                case .neutral: return dark ? .white : .black
                case .waiting:
                    return dark
                        ? NSColor(srgbRed: 0.32, green: 0.83, blue: 1, alpha: 1)
                        : NSColor(srgbRed: 0, green: 0.35, blue: 0.74, alpha: 1)
                case .charging:
                    return dark
                        ? BatteryIcon.Fill.charging.lightBoxColor
                        : BatteryIcon.Fill.charging.color(dark: false)
                }
            }
        }

        let text: String
        let afterIcon: Bool
        var signed = false
        var tint: Tint = .neutral
    }

    case classic(text: String, symbol: String?)
    case battery(BatteryIcon, watt: Watt? = nil)

    init(snapshot: BatterySnapshot, settings: AppSettings, lowPower: Bool) {
        switch settings.menuBarStyle {
        case .classic:
            let text = BatteryFormatter.menuBarText(
                for: snapshot, mode: settings.displayMode, showDecimal: settings.showDecimalWatts
            )
            self = .classic(text: text, symbol: settings.showMenuBarIcon || text.isEmpty ? snapshot.menuBarSymbolName : nil)
        case .batteryLight, .batteryDark:
            let charging = snapshot.flowState == .charging
            let waiting = snapshot.externalConnected && !charging
            let indicator = settings.pluggedInIndicator
            let icon = BatteryIcon(percentage: snapshot.percentage, charging: charging, lowPower: lowPower,
                                   indicator: waiting ? indicator : .neutral,
                                   style: settings.menuBarStyle == .batteryLight ? .lightBox : .darkBackground)
            let mode = settings.displayMode.batteryMode
            guard mode != .percentOnly else {
                self = .battery(icon)
                return
            }
            let signed = mode == .signedBatteryWatt
            let text = BatteryFormatter.watts(
                signed ? snapshot.batteryFlowWatts : snapshot.primaryActiveWatts,
                showDecimal: settings.showDecimalWatts, signed: signed
            )
            var watt = Watt(text: text, afterIcon: mode == .percentAndWatt, signed: signed)
            if indicator == .coloredWatt && snapshot.externalConnected {
                watt.tint = charging ? .charging : .waiting
            }
            self = .battery(icon, watt: watt)
        }
    }

    // Watt sık değişse bile pil simgesini tekrar çizme.
    final class IconCache {
        private var last: (icon: BatteryIcon, dark: Bool, scale: CGFloat, image: NSImage)?

        func image(for icon: BatteryIcon, dark: Bool, scale: CGFloat) -> NSImage? {
            if let last, last.icon == icon, last.dark == dark, last.scale == scale { return last.image }
            let image = MenuBarContent.bitmap(size: BatteryIcon.size, scale: scale, label: icon.accessibilityLabel) {
                icon.draw(in: $0, dark: dark, scale: scale)
            }
            if let image { last = (icon, dark, scale, image) }
            return image
        }
    }

    func makeImage(dark: Bool, scale: CGFloat, iconCache: IconCache = IconCache()) -> NSImage? {
        switch self {
        case let .classic(text, symbol):
            return Self.classicImage(text: text, symbol: symbol, dark: dark, scale: scale)
        case let .battery(icon, watt):
            guard let image = iconCache.image(for: icon, dark: dark, scale: scale) else { return nil }
            guard let watt else { return image }

            let line = Self.makePartLine(watt.text, color: watt.tint.color(dark: dark))
            let width = Self.lineWidth(line)
            // 0 W işaretsiz yazılsa da seçili düzenin genişliği sabit kalır.
            let slot = ceil((watt.signed ? Self.signedWattWidth : Self.wattWidth) * scale) / scale
            let gap: CGFloat = 3
            let size = NSSize(width: slot + gap + image.size.width, height: image.size.height)
            let state = watt.tint == .waiting ? ", prizde bekliyor" : ""
            let label = "\(icon.accessibilityLabel)\(state), \(watt.text)"
            return Self.bitmap(size: size, scale: scale, label: label) { context in
                let iconX = watt.afterIcon ? 0 : slot + gap
                image.draw(at: NSPoint(x: iconX, y: 0), from: .zero, operation: .sourceOver, fraction: 1)
                let textX = watt.afterIcon ? image.size.width + gap : max(0, slot - width)
                let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                context.translateBy(x: (textX * scale).rounded() / scale,
                                    y: ((size.height / 2 - ink.midY) * scale).rounded() / scale)
                // Örneğin 99,99 W yuvarlanıp 100.0W olursa simgeyi kaydırmadan sığdır.
                if width > slot { context.scaleBy(x: slot / width, y: 1) }
                context.textPosition = .zero
                CTLineDraw(line, context)
            }
        }
    }

    private static let height: CGFloat = 24
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .heavy)
    private static let unitFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private static let separatorFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    private static func makePartLine(_ part: String, color: NSColor) -> CTLine {
        let title = NSMutableAttributedString(string: part, attributes: [
            .font: numberFont, .foregroundColor: color
        ])
        let unit = title.mutableString.range(of: "W")
        if unit.location != NSNotFound {
            title.addAttributes([
                .font: unitFont, .foregroundColor: color.withAlphaComponent(0.8)
            ], range: unit)
        }
        return CTLineCreateWithAttributedString(title)
    }

    private static func makeSeparatorLine(color: NSColor) -> CTLine {
        let title = NSAttributedString(string: " · ", attributes: [
            .font: separatorFont,
            .foregroundColor: color.withAlphaComponent(0.55),
            .baselineOffset: (numberFont.capHeight - separatorFont.xHeight) / 2
        ])
        return CTLineCreateWithAttributedString(title)
    }

    private static func lineWidth(_ line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    // Punto cinsinden dizgi genişlikleri tema ve ekran ölçeğinden bağımsızdır.
    private static let wattWidth = lineWidth(makePartLine("99.9W", color: .black))
    private static let signedWattWidth = lineWidth(makePartLine("+99.9W", color: .black))
    private static let percentPrefixWidth = lineWidth(makePartLine("%99", color: .black))
    private static let percentSuffixWidth = lineWidth(makePartLine("99%", color: .black))

    private static func fixedSlotWidth(for part: String, actualWidth: CGFloat) -> CGFloat {
        if part.hasSuffix("W") {
            let signed = part.hasPrefix("+") || part.hasPrefix("-")
            return max(actualWidth, signed ? signedWattWidth : wattWidth)
        }
        if part.hasPrefix("%") { return max(actualWidth, percentPrefixWidth) }
        if part.hasSuffix("%") { return max(actualWidth, percentSuffixWidth) }
        return actualWidth
    }

    private static func classicImage(text: String, symbol: String?, dark: Bool, scale: CGFloat) -> NSImage? {
        func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded(.toNearestOrEven) / scale }

        let color: NSColor = dark ? .white : .black
        let icon = symbol.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: Self.numberFont.pointSize, weight: .bold)
                    .applying(.init(paletteColors: [color])))
        }

        let textX = pixel((icon?.size.width ?? 0) + (icon != nil && !text.isEmpty ? 2 : 0))
        let parts = text.components(separatedBy: " · ")

        let width: CGFloat
        let drawText: (CGContext, CGFloat) -> Void

        if parts.count == 2 {
            let leftLine = Self.makePartLine(parts[0], color: color)
            let leftWidth = Self.lineWidth(leftLine)
            let leftSlotWidth = Self.fixedSlotWidth(for: parts[0], actualWidth: leftWidth)

            let sepLine = Self.makeSeparatorLine(color: color)
            let sepWidth = Self.lineWidth(sepLine)

            let rightLine = Self.makePartLine(parts[1], color: color)
            let rightWidth = Self.lineWidth(rightLine)
            let rightSlotWidth = Self.fixedSlotWidth(for: parts[1], actualWidth: rightWidth)

            let sepX = pixel(textX + leftSlotWidth)
            let rightX = pixel(sepX + sepWidth)
            width = ceil((rightX + rightSlotWidth) * scale) / scale

            drawText = { context, baselineY in
                context.textPosition = CGPoint(x: pixel(textX + leftSlotWidth - leftWidth), y: baselineY)
                CTLineDraw(leftLine, context)

                context.textPosition = CGPoint(x: sepX, y: baselineY)
                CTLineDraw(sepLine, context)

                context.textPosition = CGPoint(x: rightX, y: baselineY)
                CTLineDraw(rightLine, context)
            }
        } else {
            let line = Self.makePartLine(text, color: color)
            let actualWidth = Self.lineWidth(line)
            let slotWidth = Self.fixedSlotWidth(for: text, actualWidth: actualWidth)
            width = ceil((textX + slotWidth) * scale) / scale

            drawText = { context, baselineY in
                context.textPosition = CGPoint(x: pixel(textX + slotWidth - actualWidth), y: baselineY)
                CTLineDraw(line, context)
            }
        }

        let size = NSSize(width: width, height: Self.height)
        let label = text.isEmpty ? "Pilgeç" : "Pilgeç, \(text)"
        return bitmap(size: size, scale: scale, label: label) { context in
            let centerY = size.height / 2
            if let icon {
                // SF Symbols hizalama alanı, simgenin üst ve alt boşluklarını dışarıda bırakır.
                let origin = NSPoint(x: 0, y: pixel(centerY - icon.alignmentRect.midY))
                icon.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
            }
            let baselineY = pixel(centerY - Self.numberFont.capHeight / 2)
            drawText(context, baselineY)
        }
    }

    private static func bitmap(size: NSSize, scale: CGFloat, label: String, draw: (CGContext) -> Void) -> NSImage? {
        guard size.width > 0, let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()),
            pixelsHigh: Int((size.height * scale).rounded()), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        bitmap.size = size
        guard let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphics

        let context = graphics.cgContext
        context.setShouldSmoothFonts(false)
        context.textMatrix = .identity
        draw(context)

        let image = NSImage(size: size)
        image.isTemplate = false
        image.addRepresentation(bitmap)
        image.accessibilityDescription = label
        return image
    }
}
