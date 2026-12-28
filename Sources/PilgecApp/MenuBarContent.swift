import AppKit
import CoreText

struct MenuBarContent: Equatable {
    let text: String
    let symbol: String?

    private static let height: CGFloat = 24
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .heavy)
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

    func makeImage(dark: Bool, scale: CGFloat) -> NSImage? {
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
        guard width > 0, let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((width * scale).rounded()),
            pixelsHigh: Int((size.height * scale).rounded()), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        bitmap.size = size
        guard let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphics

        let centerY = size.height / 2
        if let icon {
            // SF Symbols hizalama alanı, simgenin üst ve alt boşluklarını dışarıda bırakır.
            let origin = NSPoint(x: 0, y: pixel(centerY - icon.alignmentRect.midY))
            icon.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
        }
        let context = graphics.cgContext
        context.setShouldSmoothFonts(false)
        context.textMatrix = .identity
        let baselineY = pixel(centerY - Self.numberFont.capHeight / 2)
        drawText(context, baselineY)

        let image = NSImage(size: size)
        image.isTemplate = false
        image.addRepresentation(bitmap)
        image.accessibilityDescription = text.isEmpty ? "Pilgeç" : "Pilgeç, \(text)"
        return image
    }
}
