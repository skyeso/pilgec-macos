import AppKit
import PilgecCore
import Testing
@testable import Pilgec

@Suite("Menü çubuğu")
struct MenuBarTests {
    @Test("Pil seviyesi ve kritik eşik", arguments: [0, 1, 19, 20, 21, 50, 85, 100])
    func percentage(_ level: Int) {
        let icon = BatteryIcon(percentage: level, charging: false, lowPower: false)
        #expect(icon.percentage == level)
        #expect(icon.fill == (level <= 20 ? .critical : .normal))
    }

    @Test("Şarj, kritik pil, düşük güç ve beklemedeki adaptör")
    func powerStates() {
        #expect(BatteryIcon(percentage: 85, charging: false, lowPower: false).fill == .normal)
        #expect(BatteryIcon(percentage: 85, charging: false, lowPower: true).fill == .lowPower)
        #expect(BatteryIcon(percentage: 20, charging: false, lowPower: true).fill == .critical)
        #expect(BatteryIcon(percentage: 20, charging: true, lowPower: true).fill == .charging)
        #expect(BatteryIcon(percentage: 85, charging: true, lowPower: false).fill == .charging)
    }

    @Test("Akım veya watt iki saniye sürmeli, eşik çevresinde renk titrememeli")
    func confirmCharging() {
        var tracker = PowerFlowTracker()
        var sample = BatterySnapshot(timestamp: 0, percentage: 85, externalConnected: true)
        func flow(_ time: TimeInterval, watts: Double = 0, amps: Double = 0) -> PowerFlowState {
            sample.timestamp = time
            sample.batteryFlowWatts = watts
            sample.batteryAmperageA = amps
            return tracker.update(sample).flowState
        }
        #expect(flow(0, watts: 2) == .pluggedInNotCharging)
        #expect(flow(1.9, watts: 2) == .pluggedInNotCharging)
        #expect(flow(2, watts: 2) == .charging)
        #expect(flow(3, watts: 1.6) == .charging)
        #expect(flow(4, watts: 1.4) == .pluggedInNotCharging)
        #expect(flow(5, amps: 0.2) == .pluggedInNotCharging)
        #expect(flow(7, amps: 0.2) == .charging)
        #expect(flow(8, amps: 0.15) == .charging)
        #expect(flow(9, amps: 0.1) == .pluggedInNotCharging)
        sample.isCharging = true
        #expect(flow(10, watts: 36.9) == .pluggedInNotCharging)
        #expect(flow(11) == .pluggedInNotCharging)
        #expect(flow(14, watts: 1.9) == .pluggedInNotCharging)
        #expect(flow(17, watts: 0.1) == .pluggedInNotCharging)
        sample.externalConnected = false
        #expect(flow(18, watts: 36.9) == .discharging)
        sample.externalConnected = true
        #expect(flow(25, watts: 36.9) == .pluggedInNotCharging)
    }

    @Test("Sınırda panel ve simge aynı doğrulanmış pil akışını kullanır",
          arguments: [80, 85, 90, 95], PluggedInIndicator.allCases)
    func chargeLimit(_ limit: Int, choice: PluggedInIndicator) throws {
        let domain = "pilgec.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        settings.setMenuBarStyle(.batteryPercentage)
        settings.setDisplayMode(.percentOnly)
        settings.setPluggedInIndicator(choice)
        var tracker = PowerFlowTracker()
        var sample = BatterySnapshot(timestamp: 0, percentage: limit, externalConnected: true,
                                     isCharging: false, adapterInputWatts: 49, batteryFlowWatts: 36.9,
                                     batteryAmperageA: 2.94, minutesRemaining: 30)
        let first = tracker.update(sample)
        #expect(first.flowState == .pluggedInNotCharging)
        sample.timestamp = 2
        let charging = tracker.update(sample)
        #expect(charging.flowState == .charging)
        #expect(BatteryFormatter.chargingStatusLine(for: charging, activeChargeLimit: limit) == "Şarj Oluyor")
        #expect(BatteryFormatter.displayedMinutesRemaining(for: charging, activeChargeLimit: limit) == nil)
        #expect(MenuBarContent(snapshot: charging, settings: settings, lowPower: false)
                == .battery(.init(percentage: limit, charging: true, lowPower: false)))
        sample.batteryAmperageA = 0
        for (flag, watts) in [(true, 0.0), (false, 0.2), (true, -0.1), (true, 1.4), (false, 0.0)] {
            sample.timestamp += 2
            sample.isCharging = flag
            sample.batteryFlowWatts = watts
            let idle = tracker.update(sample)
            #expect(idle.flowState == .pluggedInNotCharging)
            #expect(BatteryFormatter.chargingStatusLine(for: idle, activeChargeLimit: limit)
                    == "Prize Takılı · Şarj Beklemede · Harici güçte")
            #expect(MenuBarContent(snapshot: idle, settings: settings, lowPower: false)
                    == .battery(.init(percentage: limit, charging: false, lowPower: false, indicator: choice)))
        }
    }

    @Test("Stil anında değişir, yeniden açıldığında hatırlanır ve klasik ayarları korur")
    func stylePreference() throws {
        let domain = "pilgec.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(2, forKey: "pilgec.displayMode.v2")
        defaults.set(false, forKey: "pilgec.showMenuBarIcon")
        defaults.set(false, forKey: "pilgec.showDecimal")
        let settings = AppSettings(defaults: defaults)
        let snapshot = BatterySnapshot(percentage: 85, systemLoadWatts: 7.8)
        let classic = MenuBarContent(snapshot: snapshot, settings: settings, lowPower: false)
        #expect(classic == .classic(text: "%85 · 8W", symbol: nil))

        var changes: [MenuBarStyle] = []
        settings.onChange = { [unowned settings] in changes.append(settings.menuBarStyle) }
        settings.setMenuBarStyle(.batteryPercentage)
        settings.setMenuBarStyle(.batteryPercentage)
        #expect(changes == [.batteryPercentage])
        let reloaded = AppSettings(defaults: try #require(UserDefaults(suiteName: domain)))
        #expect(reloaded.menuBarStyle == .batteryPercentage)
        #expect(MenuBarContent(snapshot: snapshot, settings: reloaded, lowPower: false)
                == .battery(BatteryIcon(percentage: 85, charging: false, lowPower: false),
                            watt: .init(text: "8W", afterIcon: true)))
        reloaded.setMenuBarStyle(.classic)
        #expect(MenuBarContent(snapshot: snapshot, settings: AppSettings(defaults: defaults), lowPower: false) == classic)
        defaults.set(999, forKey: "pilgec.menuBarStyle")
        #expect(AppSettings(defaults: defaults).menuBarStyle == .classic)
    }

    @Test("Klasik watt tercihleri pil içi yüzdeye taşınır", arguments: MenuBarDisplayMode.allCases)
    func wattModes(_ mode: MenuBarDisplayMode) throws {
        let domain = "pilgec.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        settings.setDisplayMode(mode)
        settings.setMenuBarStyle(.batteryPercentage)
        var snapshot = BatterySnapshot(percentage: 85, externalConnected: true,
                                       adapterInputWatts: 49, batteryFlowWatts: -3.4)
        var tracker = PowerFlowTracker()
        func content() -> MenuBarContent {
            MenuBarContent(snapshot: tracker.update(snapshot), settings: settings, lowPower: false)
        }
        let icon = BatteryIcon(percentage: 85, charging: false, lowPower: false, indicator: .insideBolt)
        switch mode {
        case .wattAndPercent, .wattOnly, .percentAndWatt, .wattAndTime:
            let after = mode == .percentAndWatt
            #expect(content() == .battery(icon, watt: .init(text: "49.0W", afterIcon: after)))
            settings.setShowDecimalWatts(false)
            #expect(content() == .battery(icon, watt: .init(text: "49W", afterIcon: after)))
        case .signedBatteryWatt:
            #expect(content() == .battery(icon, watt: .init(text: "-3.4W", afterIcon: false, signed: true)))
            snapshot.batteryFlowWatts = 12.6
            settings.setShowDecimalWatts(false)
            #expect(content() == .battery(icon, watt: .init(text: "+13W", afterIcon: false, signed: true)))
            snapshot.timestamp += 2
            #expect(content() == .battery(.init(percentage: 85, charging: true, lowPower: false),
                                          watt: .init(text: "+13W", afterIcon: false, signed: true)))
        case .percentAndTime, .percentOnly, .iconOnly:
            #expect(content() == .battery(icon))
            snapshot.adapterInputWatts = 10
            snapshot.minutesRemaining = 65
            #expect(content() == .battery(icon))
        }
        settings.setMenuBarStyle(.classic)
        #expect(settings.displayMode == mode)
    }

    @MainActor
    private func render(_ level: Int, dark: Bool, scale: Int, charging: Bool = false,
                        lowPower: Bool = false) throws -> NSBitmapImageRep {
        let content = MenuBarContent.battery(BatteryIcon(percentage: level, charging: charging, lowPower: lowPower))
        let image = try #require(content.makeImage(dark: dark, scale: CGFloat(scale)))
        return try #require(image.representations.first as? NSBitmapImageRep)
    }

    @Test("Kalın rakamlar ayrık ve gövde içinde kalır", arguments: [1, 2])
    @MainActor
    func digitSpacing(scale: Int) throws {
        #expect(BatteryIcon.font == NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .black))
        for level in Array(45...65) + [85, 100] {
            let bitmap = try render(level, dark: false, scale: scale)
            let split = 2 * scale + Int((Double(30 * scale * level) / 100).rounded())
            // Açık temada dolgunun üzerinde beyaz, şeffaf alanda siyah rakamları say.
            var ink = CGRect.null
            var runs = 0, previous = false
            for x in (4 * scale)..<(30 * scale) {
                var occupied = false
                for y in (5 * scale)..<(17 * scale) {
                    let pixel = bitmap.colorAt(x: x, y: y)!
                    let coverage = x < split ? pixel.redComponent : pixel.alphaComponent
                    if coverage > 0.5 {
                        occupied = true
                        ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
                if occupied && !previous { runs += 1 }
                previous = occupied
            }
            #expect(runs == String(level).count, "Rakam aralığı %\(level)")
            #expect(ink.minX > CGFloat(4 * scale) && ink.maxX < CGFloat(30 * scale), "Yatay boşluk %\(level)")
            #expect(ink.minY > CGFloat(5 * scale) && ink.maxY < CGFloat(17 * scale), "Dikey boşluk %\(level)")
        }
    }

    @Test("Watt ortalanır ve değişince aynı pil görüntüsü kullanılır", arguments: [1, 2], [false, true])
    @MainActor
    func wattLayout(scale: Int, after: Bool) throws {
        let cache = MenuBarContent.IconCache()
        let icon = BatteryIcon(percentage: 85, charging: false, lowPower: false)
        let s = CGFloat(scale)
        let plain = try #require(cache.image(for: icon, dark: false, scale: s))
        for text in ["49.0W", "1W", "+12.5W", "100.0W", "+100.0W"] {
            let content = MenuBarContent.battery(icon, watt: .init(text: text, afterIcon: after, signed: text.hasPrefix("+")))
            let image = try #require(content.makeImage(dark: false, scale: s, iconCache: cache))
            let rep = try #require(image.representations.first as? NSBitmapImageRep)
            #expect(image.size.height == plain.size.height)
            #expect(image.accessibilityDescription?.contains(text) == true)
            let iconWidth = Int(plain.size.width) * scale
            let area = after ? iconWidth..<rep.pixelsWide : 0..<(rep.pixelsWide - iconWidth)
            var ink = CGRect.null
            for x in area {
                for y in 0..<rep.pixelsHigh where rep.colorAt(x: x, y: y)!.alphaComponent > 0.5 {
                    ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            #expect(ink.width > 0)
            #expect(abs(ink.midY - CGFloat(rep.pixelsHigh) / 2) <= 1)
            let gap = after ? ink.minX - CGFloat(area.lowerBound) : CGFloat(area.upperBound) - ink.maxX
            #expect(gap >= 2 * s && gap <= 5 * s)
            #expect(cache.image(for: icon, dark: false, scale: s) === plain)
        }
        #expect(cache.image(for: icon, dark: true, scale: s) !== plain)
    }

    @Test("Boş, bir piksellik ve tam dolu pil", arguments: [1, 2], [false, true])
    @MainActor
    func extremes(scale: Int, dark: Bool) throws {
        let empty = try render(0, dark: dark, scale: scale)
        let one = try render(1, dark: dark, scale: scale)
        let full = try render(100, dark: dark, scale: scale)
        #expect(full.pixelsHigh == 22 * scale)
        #expect(full.pixelsWide == 37 * scale)
        let x = 2 * scale, y = 11 * scale
        #expect(empty.colorAt(x: x, y: y)?.alphaComponent == 0)
        #expect(one.colorAt(x: x, y: y)?.alphaComponent == 1)
        #expect(one.colorAt(x: x + 1, y: y)?.alphaComponent == 0)
        #expect(full.colorAt(x: 32 * scale - 1, y: y)?.alphaComponent == 1)

        // Tam doluyken ters renkli "100" gövdenin dört kenarından da içeride kalmalı.
        var ink = CGRect.null
        for y in (5 * scale)..<(17 * scale) {
            for x in (2 * scale)..<(32 * scale) {
                let pixel = full.colorAt(x: x, y: y)!
                if pixel.alphaComponent > 0.9 && (dark ? pixel.redComponent < 0.4 : pixel.redComponent > 0.6) {
                    ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        #expect(ink.width > CGFloat(18 * scale))
        #expect(ink.minX >= CGFloat(4 * scale) && ink.maxX <= CGFloat(30 * scale))
        #expect(ink.minY > CGFloat(5 * scale) && ink.maxY < CGFloat(17 * scale))
    }

    @Test("Doluluk sınırında rakamlar iki tarafta da kontrastlı", arguments: [45, 50, 55, 60, 65], [false, true])
    @MainActor
    func clipping(level: Int, dark: Bool) throws {
        let bitmap = try render(level, dark: dark, scale: 2)
        let split = 4 + Int((60.0 * Double(level) / 100).rounded())
        var filledInk = 0, emptyInk = 0
        for y in 11..<33 {
            for x in 10..<58 {
                let pixel = bitmap.colorAt(x: x, y: y)!
                guard pixel.alphaComponent > 0.8 else { continue }
                let light = pixel.redComponent > 0.5
                if x < split && light != dark { filledInk += 1 }
                if x >= split && light == dark { emptyInk += 1 }
            }
        }
        #expect(filledInk > 0)
        #expect(emptyInk > 0)
    }

    @Test("Durum renkleri açık ve koyu temada korunur", arguments: [false, true])
    @MainActor
    func fillColors(dark: Bool) throws {
        let critical = try render(20, dark: dark, scale: 2).colorAt(x: 8, y: 22)!
        let charging = try render(85, dark: dark, scale: 2, charging: true).colorAt(x: 8, y: 22)!
        let amber = try render(50, dark: dark, scale: 2, lowPower: true).colorAt(x: 8, y: 22)!
        #expect(critical.redComponent > critical.greenComponent + 0.3)
        #expect(charging.greenComponent > charging.redComponent + 0.3)
        #expect(amber.redComponent > amber.greenComponent && amber.greenComponent > amber.blueComponent + 0.3)
    }

    @Test("Bekleme menüsü sırası ve önceki tercihler korunur")
    func indicatorOptions() throws {
        #expect(PluggedInIndicator.allCases.map(\.label) == [
            "Pil İçi Şimşek", "Sade (Nötr)", "Mavi Kutup", "Mavi Çerçeve", "Alt Gösterge Çizgisi", "Renkli Watt"
        ])
        let domain = "pilgec.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        for (value, choice) in [(0, PluggedInIndicator.neutral), (1, .blueOutline), (2, .blueTip),
                                (3, .underline), (4, .coloredWatt), (999, .insideBolt)] {
            defaults.set(value, forKey: "pilgec.pluggedInIndicator")
            #expect(AppSettings(defaults: defaults).pluggedInIndicator == choice)
        }
    }

    @Test("Prizde bekleme tercihi kalıcıdır ve yalnızca harici güçte beklerken görünür",
          arguments: PluggedInIndicator.allCases)
    func pluggedInIndicator(_ choice: PluggedInIndicator) throws {
        let domain = "pilgec.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.pluggedInIndicator == .insideBolt)
        settings.setMenuBarStyle(.batteryPercentage)
        settings.setDisplayMode(.percentOnly)
        var changes = 0
        settings.onChange = { changes += 1 }
        settings.setPluggedInIndicator(choice)
        settings.setPluggedInIndicator(choice)
        #expect(changes == (choice == .insideBolt ? 0 : 1))
        #expect(AppSettings(defaults: defaults).pluggedInIndicator == choice)

        var snapshot = BatterySnapshot(timestamp: 10, percentage: 85, externalConnected: true,
                                       isCharging: true, batteryFlowWatts: 0)
        var tracker = PowerFlowTracker()
        func icon(lowPower: Bool = false) throws -> BatteryIcon {
            let content = MenuBarContent(snapshot: tracker.update(snapshot), settings: settings, lowPower: lowPower)
            let result: BatteryIcon? = if case let .battery(icon, nil) = content { icon } else { nil }
            return try #require(result)
        }
        let waiting = try icon()
        let visible: PluggedInIndicator = choice == .coloredWatt ? .neutral : choice
        #expect(waiting.indicator == visible && waiting.fill == .normal)
        snapshot.timestamp += 3
        snapshot.isCharging = false
        #expect(try icon() == waiting)
        snapshot.percentage = 100
        #expect(try icon().indicator == visible)
        snapshot.percentage = 70
        #expect(try icon(lowPower: true).fill == .lowPower)
        snapshot.percentage = 19
        #expect(try icon().fill == .critical)
        snapshot.percentage = 70
        snapshot.isCharging = true
        snapshot.batteryFlowWatts = 5
        _ = try icon()
        snapshot.timestamp += 2
        let charging = try icon()
        #expect(charging.indicator == .neutral && charging.fill == .charging)
        snapshot.externalConnected = false
        let unplugged = try icon()
        #expect(unplugged.indicator == .neutral && unplugged.fill == .normal)
    }

    @Test("Mavi kutup, çerçeve ve yeşil alt çizgi yalnızca seçilen alana çizilir", arguments: [1, 2], [false, true])
    @MainActor
    func indicatorPixels(scale: Int, dark: Bool) throws {
        let cache = MenuBarContent.IconCache()
        func bitmap(_ indicator: PluggedInIndicator) throws -> NSBitmapImageRep {
            let icon = BatteryIcon(percentage: 85, charging: false, lowPower: false, indicator: indicator)
            let image = try #require(cache.image(for: icon, dark: dark, scale: CGFloat(scale)))
            return try #require(image.representations.first as? NSBitmapImageRep)
        }
        let neutral = try bitmap(.neutral)
        let tip = try bitmap(.blueTip)
        let frame = try bitmap(.blueOutline)
        let line = try bitmap(.underline)
        let watt = try bitmap(.coloredWatt)
        for (rep, x, y) in [(tip, 34, 11), (frame, 1, 11), (frame, 34, 11)] {
            let color = try #require(rep.colorAt(x: x * scale, y: y * scale))
            #expect(color.blueComponent > 0.9 && color.redComponent < 0.15 && color.greenComponent > 0.35)
        }
        var bounds = CGRect.null
        for y in 0..<neutral.pixelsHigh {
            let original = neutral.bitmapData! + y * neutral.bytesPerRow
            func matches(_ rep: NSBitmapImageRep, _ region: Range<Int>) -> Bool {
                let row = rep.bitmapData! + y * rep.bytesPerRow
                let offset = region.lowerBound * scale * 4
                return memcmp(original + offset, row + offset, region.count * scale * 4) == 0
            }
            #expect(matches(watt, 0..<37))
            #expect(matches(tip, 0..<34))
            if (5 * scale..<(17 * scale)).contains(y) {
                #expect(matches(frame, 5..<29))
            }
            if y < 18 * scale {
                #expect(matches(line, 0..<37))
            } else {
                for x in 0..<line.pixelsWide where line.colorAt(x: x, y: y)!.alphaComponent > 0 {
                    bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        let green = try #require(line.colorAt(x: 17 * scale, y: 20 * scale))
        #expect(green.greenComponent > green.redComponent + 0.35 && green.greenComponent > green.blueComponent + 0.25)
        #expect(bounds.midX == CGFloat(17 * scale))
        #expect(bounds.width == CGFloat(14 * scale))
        #expect(bounds.height == CGFloat(2 * scale))
        #expect(bounds.maxY == CGFloat(21 * scale))
    }

    @Test("Şimşek ve rakamlar ortalı, ayrık ve iki maskede de okunaklıdır", arguments: [1, 2], [false, true])
    @MainActor
    func insideBolt(scale: Int, dark: Bool) throws {
        for level in [50, 75, 85, 100] {
            let icon = BatteryIcon(percentage: level, charging: false, lowPower: false, indicator: .insideBolt)
            let image = try #require(MenuBarContent.battery(icon).makeImage(dark: dark, scale: CGFloat(scale)))
            let rep = try #require(image.representations.first as? NSBitmapImageRep)
            #expect(rep.pixelsWide == 37 * scale && rep.pixelsHigh == 22 * scale)
            let split = 2 * scale + Int((Double(30 * scale * level) / 100).rounded())
            var groups: [Range<Int>] = []
            for x in (3 * scale)..<(31 * scale) {
                let visible = (6 * scale..<(16 * scale)).contains { y in
                    let color = rep.colorAt(x: x, y: y)!
                    if x >= split { return color.alphaComponent > 0.5 }
                    return (dark ? 1 - color.redComponent : color.redComponent) > 0.5
                }
                guard visible else { continue }
                if let last = groups.last, last.upperBound == x {
                    groups[groups.count - 1] = last.lowerBound..<(x + 1)
                } else {
                    groups.append(x..<(x + 1))
                }
            }
            let first = try #require(groups.first)
            let bolt = try #require(groups.last)
            #expect(groups.count == String(level).count + 1, "%\(level) · \(groups)")
            #expect(abs(first.lowerBound + bolt.upperBound - 34 * scale) <= 2, "%\(level) · \(groups)")
            #expect(first.lowerBound >= 3 * scale && bolt.upperBound <= 31 * scale)
            #expect(bolt.count >= 4 * scale)
            if level == 50 { #expect(groups.dropLast().contains { $0.contains(split) && $0.lowerBound < split }) }
            if level == 75 { #expect(bolt.contains(split) && bolt.lowerBound < split) }
        }
    }

    @Test("Pilde, şarjda ve beklemede simge ve toplam genişlik piksel piksel sabittir",
          arguments: [1, 2], [false, true])
    @MainActor
    func stableWidth(scale: Int, dark: Bool) throws {
        let domain = "pilgec.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        settings.setMenuBarStyle(.batteryPercentage)
        var tracker = PowerFlowTracker()
        func sample(_ time: Double, _ plugged: Bool, _ watts: Double, _ flow: Double) -> BatterySnapshot {
            tracker.update(BatterySnapshot(timestamp: time, percentage: 85, externalConnected: plugged,
                                           adapterInputWatts: watts, batteryFlowWatts: flow))
        }
        var samples = [
            sample(0, false, 0, -7.5), sample(1, true, 49, 36.9), sample(3, true, 49, 36.9),
            sample(4, true, 140, 99.99), sample(5, true, 12.1, 0), sample(6, false, 0, -99.99)
        ]
        #expect(samples.map(\.flowState) == [.discharging, .pluggedInNotCharging, .charging,
                                             .charging, .pluggedInNotCharging, .discharging])
        for level in [0, 1, 20, 50, 75, 100] {
            samples.append(BatterySnapshot(percentage: level, externalConnected: true, adapterInputWatts: 12.1))
        }
        let modes: [MenuBarDisplayMode] = [.percentOnly, .wattAndPercent, .percentAndWatt, .signedBatteryWatt]
        for mode in modes {
            settings.setDisplayMode(mode)
            var widths = Set<Int>()
            for decimal in [true, false] {
                settings.setShowDecimalWatts(decimal)
                for choice in PluggedInIndicator.allCases {
                    settings.setPluggedInIndicator(choice)
                    for snapshot in samples {
                        let content = MenuBarContent(snapshot: snapshot, settings: settings, lowPower: false)
                        let image = try #require(content.makeImage(dark: dark, scale: CGFloat(scale)))
                        let rep = try #require(image.representations.first as? NSBitmapImageRep)
                        #expect(rep.pixelsHigh == 22 * scale)
                        #expect(image.size.width * CGFloat(scale) == CGFloat(rep.pixelsWide))
                        widths.insert(rep.pixelsWide)
                        guard case let .battery(icon, watt) = content else {
                            Issue.record("Pil içi yüzde bekleniyordu")
                            continue
                        }
                        let charging = snapshot.flowState == .charging
                        let idleFill: BatteryIcon.Fill = snapshot.percentage <= 20 ? .critical : .normal
                        #expect(icon.fill == (charging ? .charging : idleFill))
                        if mode == .percentOnly {
                            #expect(watt == nil)
                            #expect(rep.pixelsWide == 37 * scale)
                        } else {
                            let colored = choice == .coloredWatt && snapshot.externalConnected
                            let expected: MenuBarContent.Watt.Tint = colored ? (charging ? .charging : .waiting) : .neutral
                            #expect(watt?.tint == expected)
                        }
                    }
                }
            }
            #expect(widths.count == 1, "Genişlik değişti: \(mode), \(widths)")
        }
    }

    @Test("Tam şarj yalnızca adaptörde ve doğrulanmış sınır varken sunulur", arguments: [80, 85, 90, 95])
    func chargeVisibility(_ limit: Int) {
        var session = FullChargeSession()
        var snapshot = BatterySnapshot(percentage: limit, externalConnected: true)
        #expect(session.row(for: snapshot) == .hidden)
        session.observe(.init(limit: limit))
        #expect(session.row(for: snapshot) == .hidden)
        session.observe(.init(manual: 100, rawMode: 0))
        #expect(session.row(for: snapshot) == .hidden)
        session.observe(.init(manual: limit, rawMode: 1))
        #expect(session.row(for: snapshot) == .start)
        snapshot.batteryFlowWatts = 36.9
        #expect(session.row(for: snapshot) == .start)
        snapshot.percentage = 100
        #expect(session.row(for: snapshot) == .hidden)
        snapshot.percentage = 60
        snapshot.externalConnected = false
        #expect(session.row(for: snapshot) == .hidden)
        #expect(session.begin(for: snapshot) == nil)
        snapshot.externalConnected = true
        snapshot.isInstalled = false
        #expect(session.row(for: snapshot) == .hidden)
    }

    @Test("Geçici tam şarj sistemce doğrulanır, tek tıklamayla sınıra dönülür")
    func fullChargeSession() {
        var session = FullChargeSession()
        let sample = BatterySnapshot(percentage: 85, externalConnected: true)
        let original = SystemChargeLimit.Reading(manual: 85, rawMode: 1)
        session.observe(original)
        #expect(session.begin(for: sample) == .start(85))
        #expect(session.row(for: sample) == .pending)
        #expect(session.begin(for: sample) == nil)
        let started = session.complete(accepted: true, with: .init(manual: 100, rawMode: 3))
        #expect(started)
        #expect(session.row(for: sample) == .active)
        #expect(session.finishIfNeeded(for: sample) == nil)
        #expect(session.begin(for: sample) == .restore)
        let restored = session.complete(accepted: true, with: original)
        #expect(restored)
        #expect(session.row(for: sample) == .start)
    }

    @Test("Tam dolumda veya prizden çıkınca yalnızca Pilgeç'in başlattığı işlem sonlanır", arguments: [false, true])
    func finishFullCharge(unplug: Bool) {
        var session = FullChargeSession()
        let sample = BatterySnapshot(percentage: 85, externalConnected: true)
        let end = BatterySnapshot(percentage: unplug ? 87 : 100, externalConnected: !unplug)
        let original = SystemChargeLimit.Reading(manual: 85, rawMode: 1)
        let temporary = SystemChargeLimit.Reading(manual: 100, rawMode: 3)
        session.observe(temporary)
        #expect(session.finishIfNeeded(for: end) == nil)
        if unplug { #expect(session.row(for: end) == .hidden) }
        session.observe(original)
        _ = session.begin(for: sample)
        session.complete(accepted: false, with: temporary)
        #expect(session.finishIfNeeded(for: end) == nil)
        session.observe(original)
        _ = session.begin(for: sample)
        session.complete(accepted: true, with: temporary)
        #expect(session.finishIfNeeded(for: end) == .restore)
        #expect(session.finishIfNeeded(for: end) == nil)
        let restored = session.complete(accepted: false, with: temporary)
        #expect(!restored)
        #expect(session.finishIfNeeded(for: end) == nil)
        #expect(session.row(for: sample) == .restoreSettings)
    }

    @Test("Desteklenmeyen veya doğrulanmayan işlemde Pil ayarlarına yönlendirilir")
    func unavailableFullCharge() {
        let sample = BatterySnapshot(percentage: 85, externalConnected: true)
        var session = FullChargeSession()
        session.observe(.init(manual: 85, rawMode: -1))
        #expect(session.row(for: sample) == .settings)
        #expect(session.begin(for: sample) == nil)
        let original = SystemChargeLimit.Reading(manual: 85, rawMode: 1)
        session.observe(original)
        _ = session.begin(for: sample)
        let started = session.complete(accepted: true, with: original)
        #expect(!started)
        #expect(session.row(for: sample) == .settings)
        session.observe(.init(manual: 100, rawMode: 1))
        #expect(session.row(for: sample) == .hidden)
    }

    @Test("Tam şarj kartı gizlenince tüm boşluk kapanır", arguments: [0, 1, 5])
    func fullChargeLayout(_ count: Int) {
        let shown = Graphite.cards(width: 364, topAppCount: count, showFullCharge: true)
        let hidden = Graphite.cards(width: 364, topAppCount: count, showFullCharge: false)
        #expect(shown.lowPower == hidden.lowPower)
        #expect(shown.lowPower.size == shown.fullCharge.size)
        #expect(shown.lowPower.maxY + Graphite.gap == shown.fullCharge.minY)
        #expect(shown.fullCharge.maxY + Graphite.gap == shown.info.minY)
        #expect(hidden.fullCharge.isEmpty)
        #expect(hidden.lowPower.maxY + Graphite.gap == hidden.info.minY)
        #expect(shown.apps.minY - hidden.apps.minY == shown.fullCharge.height + Graphite.gap)
    }

    @Test("Renkli Watt iki tarafta da pilde nötr, beklemede mavi, doğrulanmış şarjda yeşil",
          arguments: [false, true], [MenuBarDisplayMode.wattAndPercent, .percentAndWatt])
    @MainActor
    func wattColors(dark: Bool, mode: MenuBarDisplayMode) throws {
        let domain = "pilgec.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        settings.setMenuBarStyle(.batteryPercentage)
        settings.setDisplayMode(mode)
        settings.setPluggedInIndicator(.coloredWatt)
        var tracker = PowerFlowTracker()
        var snapshot = BatterySnapshot(timestamp: 0, percentage: 85, adapterInputWatts: 49, systemLoadWatts: 49)
        func textColor() throws -> NSColor {
            let content = MenuBarContent(snapshot: tracker.update(snapshot), settings: settings, lowPower: false)
            let image = try #require(content.makeImage(dark: dark, scale: 2))
            let rep = try #require(image.representations.first as? NSBitmapImageRep)
            let region = mode == .percentAndWatt ? 80..<rep.pixelsWide : 0..<(rep.pixelsWide - 80)
            for x in region {
                for y in 0..<rep.pixelsHigh {
                    if let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.98 { return color }
                }
            }
            Issue.record("Watt alanında opak metin pikseli bulunamadı")
            return .clear
        }
        let neutral = try textColor()
        #expect(neutral.redComponent == neutral.blueComponent && neutral.greenComponent == neutral.blueComponent)
        #expect(neutral.redComponent == (dark ? 1 : 0))
        snapshot.externalConnected = true
        snapshot.timestamp = 1
        let blue = try textColor()
        #expect(blue.blueComponent > blue.greenComponent && blue.greenComponent > blue.redComponent)
        snapshot.batteryFlowWatts = 36.9
        snapshot.timestamp = 2
        #expect(try textColor() == blue)
        snapshot.timestamp = 4
        let green = try textColor()
        #expect(green.greenComponent > green.blueComponent && green.greenComponent > green.redComponent)
        snapshot.batteryFlowWatts = 0
        snapshot.timestamp = 5
        #expect(try textColor() == blue)
    }
}
