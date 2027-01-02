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
        settings.setMenuBarStyle(.batteryLight)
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
        #expect(settings.menuBarStyle == .batteryLight)
        settings.setMenuBarStyle(.classic)
        let snapshot = BatterySnapshot(percentage: 85, systemLoadWatts: 7.8)
        let classic = MenuBarContent(snapshot: snapshot, settings: settings, lowPower: false)
        #expect(classic == .classic(text: "%85 · 8W", symbol: nil))

        var changes: [MenuBarStyle] = []
        settings.onChange = { [unowned settings] in changes.append(settings.menuBarStyle) }
        settings.setMenuBarStyle(.batteryLight)
        settings.setMenuBarStyle(.batteryLight)
        #expect(changes == [.batteryLight])
        let reloaded = AppSettings(defaults: try #require(UserDefaults(suiteName: domain)))
        #expect(reloaded.menuBarStyle == .batteryLight)
        #expect(MenuBarContent(snapshot: snapshot, settings: reloaded, lowPower: false)
                == .battery(BatteryIcon(percentage: 85, charging: false, lowPower: false),
                            watt: .init(text: "8W", afterIcon: true)))
        reloaded.setMenuBarStyle(.classic)
        #expect(MenuBarContent(snapshot: snapshot, settings: AppSettings(defaults: defaults), lowPower: false) == classic)
        defaults.set(999, forKey: "pilgec.menuBarStyle")
        #expect(AppSettings(defaults: defaults).menuBarStyle == .batteryLight)
    }

    @Test("İki pil stili arasında geçiş simgeyi anında yeniler ve seçimi saklar")
    @MainActor
    func liveBatteryStyle() throws {
        #expect(MenuBarStyle.allCases.map(\.label) == [
            "Klasik", "Pil İçi (Açık Kutu / Siyah Rakam)", "Pil İçi (Koyu Zemin / Beyaz Rakam)"
        ])
        let domain = "pilgec.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(1, forKey: "pilgec.menuBarStyle")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.menuBarStyle == .batteryLight)
        let sample = BatterySnapshot(percentage: 85, externalConnected: true, adapterInputWatts: 59.4)
        func content() -> MenuBarContent {
            MenuBarContent(snapshot: sample, settings: settings, lowPower: false)
        }
        let initial = content()
        var updates: [MenuBarContent] = []
        settings.onChange = { updates.append(content()) }
        defer { settings.onChange = nil }
        settings.setMenuBarStyle(.batteryDark)
        settings.setMenuBarStyle(.batteryDark)
        #expect(AppSettings(defaults: defaults).menuBarStyle == .batteryDark)
        settings.setMenuBarStyle(.batteryLight)
        #expect(AppSettings(defaults: defaults).menuBarStyle == .batteryLight)
        #expect(updates.count == 2)
        #expect(updates.first != initial && updates.last == initial)
        guard case let .battery(light, watts) = initial,
              case let .battery(dark, otherWatts) = updates.first else {
            Issue.record("Her iki stilde pil simgesi bekleniyor")
            return
        }
        #expect(light.style == .lightBox && dark.style == .darkBackground)
        #expect(light.indicator == .insideBolt && dark.indicator == .insideBolt)
        #expect(watts == otherWatts)
        let cache = MenuBarContent.IconCache()
        let first = try #require(cache.image(for: light, dark: true, scale: 2))
        let second = try #require(cache.image(for: dark, dark: true, scale: 2))
        #expect(first !== second && first.size == second.size)
    }

    @Test("Açık kutuda siyah rakamlar ve şimşek, opak dolgu ve durum renkleri",
          arguments: [1, 2], [false, true])
    @MainActor
    func lightBoxPixels(scale: Int, dark: Bool) throws {
        func renderBox(_ level: Int, charging: Bool = false, lowPower: Bool = false,
                       indicator: PluggedInIndicator = .neutral) throws -> NSBitmapImageRep {
            try render(level, dark: dark, scale: scale, charging: charging, lowPower: lowPower,
                       indicator: indicator, style: .lightBox)
        }
        let regular = try renderBox(69)
        let full = try #require(regular.colorAt(x: 5 * scale, y: 11 * scale))
        let empty = try #require(regular.colorAt(x: 29 * scale, y: 11 * scale))
        #expect(full.alphaComponent == 1 && empty.alphaComponent == 1)
        #expect(abs(full.redComponent - 0.94) < 0.01 && abs(empty.redComponent - 0.62) < 0.01)
        let charging = try renderBox(38, charging: true)
        let green = try #require(charging.colorAt(x: 5 * scale, y: 11 * scale))
        #expect(abs(green.greenComponent - 0.88) < 0.01 && green.redComponent < 0.22)
        let lowPower = try renderBox(76, lowPower: true)
        let amber = try #require(lowPower.colorAt(x: 5 * scale, y: 11 * scale))
        #expect(amber.redComponent > amber.greenComponent && amber.blueComponent < 0.1)
        let critical = try renderBox(19)
        let red = try #require(critical.colorAt(x: 5 * scale, y: 11 * scale))
        #expect(red.redComponent > red.greenComponent + 0.5)

        for level in [38, 69, 76, 85, 100] {
            let charging = level == 38 || level == 76
            let waiting = level >= 85
            let bitmap = try renderBox(level, charging: charging, indicator: waiting ? .insideBolt : .neutral)
            var ink = CGRect.null
            var hasBlack = false
            for x in 3 * scale..<31 * scale {
                for y in 6 * scale..<16 * scale {
                    let pixel = bitmap.colorAt(x: x, y: y)!
                    if max(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) == 0 {
                        hasBlack = true
                    }
                    if max(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) < 0.3 {
                        ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
            }
            #expect(hasBlack && !ink.isNull)
            #expect(abs(ink.midY - CGFloat(11 * scale)) <= 1)
            #expect(ink.minX >= CGFloat(4 * scale) && ink.maxX <= CGFloat(30 * scale))
            if charging || waiting { #expect(ink.maxX >= CGFloat(26 * scale)) }
        }
    }

    @Test("Klasik watt tercihleri pil içi yüzdeye taşınır", arguments: MenuBarDisplayMode.allCases)
    func wattModes(_ mode: MenuBarDisplayMode) throws {
        let domain = "pilgec.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        settings.setDisplayMode(mode)
        settings.setMenuBarStyle(.batteryLight)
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
                        lowPower: Bool = false, indicator: PluggedInIndicator = .neutral,
                        style: BatteryIcon.Style = .darkBackground) throws -> NSBitmapImageRep {
        let content = MenuBarContent.battery(BatteryIcon(percentage: level, charging: charging, lowPower: lowPower,
                                                        indicator: indicator, style: style))
        let image = try #require(content.makeImage(dark: dark, scale: CGFloat(scale)))
        return try #require(image.representations.first as? NSBitmapImageRep)
    }

    // Yarı saydam beyaz zemini tam opak beyaz rakamlardan ayır.
    private func whiteInk(_ pixel: NSColor) -> CGFloat {
        min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) * pixel.alphaComponent
    }

    @Test("Rakamlar Watt boyunda, ayrık ve gövdenin ortasında kalır", arguments: [1, 2], [false, true])
    @MainActor
    func digitSpacing(scale: Int, dark: Bool) throws {
        let s = CGFloat(scale)
        let icon = BatteryIcon(percentage: 85, charging: false, lowPower: false, style: .darkBackground)
        let sample = MenuBarContent.battery(icon, watt: .init(text: "85W", afterIcon: true))
        let image = try #require(sample.makeImage(dark: dark, scale: s))
        let rep = try #require(image.representations.first as? NSBitmapImageRep)
        let wattHeight = (0..<rep.pixelsHigh).filter { y in
            (37 * scale..<rep.pixelsWide).contains { x in rep.colorAt(x: x, y: y)!.alphaComponent > 0.5 }
        }.count
        #expect(wattHeight >= 9 * scale)
        for level in [0, 1, 8, 19, 20, 21, 45, 50, 53, 58, 65, 69, 71, 85, 99, 100] {
            let bitmap = try render(level, dark: dark, scale: scale)
            var ink = CGRect.null
            var runs = 0, previous = false
            for x in (2 * scale)..<(32 * scale) {
                var occupied = false
                for y in (4 * scale)..<(18 * scale) {
                    let pixel = bitmap.colorAt(x: x, y: y)!
                    if whiteInk(pixel) > 0.75 {
                        occupied = true
                        ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
                if occupied && !previous { runs += 1 }
                previous = occupied
            }
            #expect(runs == String(level).count, "Rakam aralığı %\(level)")
            #expect(ink.minX >= 4 * s && ink.maxX <= 30 * s, "Yatay boşluk %\(level)")
            #expect(abs(ink.midY - 11 * s) <= 0.5, "Dikey merkez %\(level)")
            #expect(ink.height >= (dark ? 9 : 10) * s && ink.height <= 11.5 * s, "Rakam yüksekliği %\(level)")
            #expect(abs(ink.height - CGFloat(wattHeight)) <= 1.5 * s, "Watt ile fark %\(level)")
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

    @Test("30 × 14 pt gövdenin dört köşesi yuvarlak, yanları düz kalır")
    @MainActor
    func batteryCorners() throws {
        let rep = try render(100, dark: true, scale: 2)
        for (x, innerX) in [(4, 7), (63, 60)] {
            for (y, innerY) in [(8, 10), (35, 33)] {
                #expect(rep.colorAt(x: x, y: y)!.alphaComponent == 0)
                // Köşenin içinde %48 beyaz dolgu ile yarım puntoluk kenar üst üste gelir.
                let inner = rep.colorAt(x: innerX, y: innerY)!
                #expect((0.47...0.67).contains(inner.alphaComponent) && inner.redComponent == 1)
            }
        }
    }

    @Test("Gövdenin iki ucunda %1 ve %99 mavi çerçevede de görünür", arguments: [1, 2], [false, true])
    @MainActor
    func extremes(scale: Int, dark: Bool) throws {
        for indicator in [PluggedInIndicator.neutral, .blueOutline] {
            func bitmap(_ level: Int) throws -> NSBitmapImageRep {
                try render(level, dark: dark, scale: scale, indicator: indicator)
            }
            let empty = try bitmap(0), one = try bitmap(1)
            let almostFull = try bitmap(99), full = try bitmap(100)
            let border = indicator == .blueOutline ? scale : 0
            let left = 2 * scale + border, right = 32 * scale - 1 - border, y = 11 * scale
            let red = try #require(one.colorAt(x: left, y: y))
            #expect(red.redComponent > red.greenComponent + 0.2)
            #expect(one.colorAt(x: left + 1, y: y) == empty.colorAt(x: left + 1, y: y))
            #expect(almostFull.colorAt(x: right, y: y) == empty.colorAt(x: right, y: y))
            #expect(almostFull.colorAt(x: right, y: y) != full.colorAt(x: right, y: y))
            #expect(almostFull.colorAt(x: right - 1, y: y) == full.colorAt(x: right - 1, y: y))
        }
    }

    @Test("Rakam ve şimşek doluluk sınırında renk değiştirmez", arguments: [1, 2], [false, true])
    @MainActor
    func singleColor(scale: Int, dark: Bool) throws {
        func check(_ level: Int, charging: Bool = false, lowPower: Bool = false,
                   indicator: PluggedInIndicator = .neutral) throws {
            let bitmap = try render(level, dark: dark, scale: scale, charging: charging,
                                    lowPower: lowPower, indicator: indicator)
            let split = 2 * scale + Int((Double(30 * scale * level) / 100).rounded())
            // Rakamların üstünde artık boş satır yok. Zemini iki uçtan örnekle.
            let left = bitmap.colorAt(x: 4 * scale - 1, y: 11 * scale)!
            let right = bitmap.colorAt(x: 30 * scale, y: 11 * scale)!
            var filledInk = false, emptyInk = false
            for x in (5 * scale)..<(29 * scale) {
                let base = x < split ? left : right
                for y in (6 * scale)..<(16 * scale) {
                    let pixel = bitmap.colorAt(x: x, y: y)!
                    if pixel.alphaComponent < base.alphaComponent || whiteInk(pixel) + 0.01 < whiteInk(base) {
                        Issue.record("Ters renk veya saydamlık %\(level) · \(indicator) · (\(x), \(y))")
                        return
                    }
                    if whiteInk(pixel) == 1 {
                        if x < split { filledInk = true } else { emptyInk = true }
                    }
                }
            }
            #expect(filledInk || emptyInk, "%\(level) · \(indicator)")
            if (45...65).contains(level) || (indicator == .insideBolt && level == 75) {
                #expect(filledInk && emptyInk, "Sınırın iki yanında da yazı bekleniyor · %\(level) · \(indicator)")
            }
        }
        for level in 0...100 {
            try check(level)
            try check(level, indicator: .insideBolt)
        }
        try check(53, charging: true)
        try check(58, lowPower: true)
        try check(75, lowPower: true, indicator: .insideBolt)
    }

    @Test("Durum renkleri açık ve koyu temada korunur", arguments: [false, true])
    @MainActor
    func fillColors(dark: Bool) throws {
        let gray: CGFloat = dark ? 1 : 0.40
        func colors(_ level: Int, charging: Bool = false, lowPower: Bool = false) throws -> NSColor {
            let rep = try render(level, dark: dark, scale: 2, charging: charging, lowPower: lowPower)
            let empty = try #require(rep.colorAt(x: 61, y: 22))
            #expect(abs(empty.alphaComponent - (dark ? 0.22 : 1)) < 0.01 && abs(empty.redComponent - gray) < 0.01)
            #expect(empty.redComponent == empty.greenComponent && empty.greenComponent == empty.blueComponent)
            return try #require(rep.colorAt(x: 8, y: 22))
        }
        let normal = try colors(50)
        let critical = try colors(19)
        let charging = try colors(53, charging: true)
        let amber = try colors(58, lowPower: true)
        #expect(abs(normal.redComponent - (dark ? 1 : 0.08)) < 0.01)
        #expect(abs(normal.alphaComponent - (dark ? 0.48 : 1)) < 0.01)
        #expect(critical.redComponent > critical.greenComponent + 0.3)
        #expect(charging.greenComponent > charging.redComponent + 0.3 && charging.greenComponent > charging.blueComponent)
        if dark {
            #expect(abs(charging.redComponent * 255 - 30) <= 1)
            #expect(abs(charging.greenComponent * 255 - 142) <= 1)
            #expect(abs(charging.blueComponent * 255 - 62) <= 1)
        }
        #expect(amber.redComponent > amber.greenComponent && amber.greenComponent > amber.blueComponent + 0.3)

        // 2× ölçekte yarım puntoluk konturun hemen ardından dolgu ve gri başlamalı.
        let half = try render(50, dark: dark, scale: 2)
        for y in [9, 34] {
            #expect(half.colorAt(x: 24, y: y) == normal)
            #expect(abs(whiteInk(half.colorAt(x: 44, y: y)!) - (dark ? 0.22 : gray)) < 0.01)
        }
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
        settings.setMenuBarStyle(.batteryLight)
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
        #expect(charging.accessibilityLabel == "Pilgeç, pil %70, şarj oluyor")
        snapshot.externalConnected = false
        let unplugged = try icon()
        #expect(unplugged.indicator == .neutral && unplugged.fill == .normal)
    }

    @Test("Mavi kutup, çerçeve ve yeşil alt çizgi yalnızca seçilen alana çizilir", arguments: [1, 2], [false, true])
    @MainActor
    func indicatorPixels(scale: Int, dark: Bool) throws {
        for style in BatteryIcon.Style.allCases {
            try checkIndicatorPixels(scale: scale, dark: dark, style: style)
        }
    }

    @MainActor
    private func checkIndicatorPixels(scale: Int, dark: Bool, style: BatteryIcon.Style) throws {
        let cache = MenuBarContent.IconCache()
        func bitmap(_ indicator: PluggedInIndicator) throws -> NSBitmapImageRep {
            let icon = BatteryIcon(percentage: 85, charging: false, lowPower: false, indicator: indicator, style: style)
            let image = try #require(cache.image(for: icon, dark: dark, scale: CGFloat(scale)))
            return try #require(image.representations.first as? NSBitmapImageRep)
        }
        let neutral = try bitmap(.neutral)
        let tip = try bitmap(.blueTip)
        let frame = try bitmap(.blueOutline)
        let line = try bitmap(.underline)
        let watt = try bitmap(.coloredWatt)
        let pole = try #require(neutral.colorAt(x: 33 * scale, y: 11 * scale))
        #expect(abs(pole.alphaComponent - (dark && style == .darkBackground ? 0.70 : 1)) < 0.01 && pole.redComponent == (dark ? 1 : 0))
        for (rep, x, y) in [(tip, 33, 11), (frame, 2, 11), (frame, 33, 11)] {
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
            #expect(matches(tip, 0..<33))
            if (5 * scale..<(17 * scale)).contains(y) {
                #expect(matches(frame, 9..<25))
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

    @Test("Şarjda ve beklemede şimşek rakamlarla aynı renkte, ortalı ve ayrı durur",
          arguments: [1, 2, 8], [false, true])
    @MainActor
    func insideBolt(scale: Int, dark: Bool) throws {
        for style in BatteryIcon.Style.allCases {
            for charging in [false, true] {
                try checkBolt(scale: scale, dark: dark, style: style, charging: charging)
            }
        }
    }

    @MainActor
    private func checkBolt(scale: Int, dark: Bool, style: BatteryIcon.Style, charging: Bool) throws {
        func ink(_ pixel: NSColor) -> CGFloat {
            if style == .lightBox { return 1 - max(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) }
            return whiteInk(pixel)
        }
        let levels = scale == 8 ? [0, 1, 9, 19, 20, 38, 50, 71, 75, 76, 85, 100] : Array(0...100)
        // 1× ekranda komşu rakamların yumuşatılmış kenarlarını birleştirme.
        let minimumCoverage: CGFloat = scale == 1 ? 0.5 : 0.25
        for level in levels {
            let rep = try render(level, dark: dark, scale: scale, charging: charging,
                                 indicator: charging ? .neutral : .insideBolt, style: style)
            #expect(rep.pixelsWide == 37 * scale && rep.pixelsHigh == 22 * scale)
            let split = 2 * scale + Int((Double(30 * scale * level) / 100).rounded())
            let left = ink(rep.colorAt(x: 3 * scale, y: 11 * scale)!)
            let right = ink(rep.colorAt(x: 31 * scale - 1, y: 11 * scale)!)
            var groups: [CGRect] = []
            for x in (3 * scale)..<(31 * scale) {
                let base = x < split ? left : right
                var column = CGRect.null
                for y in (5 * scale)..<(17 * scale) {
                    // Gövdenin yuvarlatılmış köşelerini rakam olarak sayma.
                    if style == .lightBox && (y < 6 * scale || y >= 16 * scale) { continue }
                    if (x < 4 * scale || x >= 30 * scale) && (y < 8 * scale || y >= 14 * scale) { continue }
                    let color = rep.colorAt(x: x, y: y)!
                    // İnce uçlarda kenar yumuşatmasını zemine göre ölç.
                    let coverage = (ink(color) - base) / (1 - base)
                    if coverage > minimumCoverage {
                        column = column.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
                guard !column.isNull else { continue }
                if let last = groups.last, last.maxX == column.minX {
                    groups[groups.count - 1] = last.union(column)
                } else {
                    groups.append(column)
                }
            }
            try #require(groups.count == String(level).count + 1, "%\(level) · \(style) · şarj \(charging) · \(groups)")
            let bolt = groups.removeLast()
            let digits = groups.reduce(CGRect.null) { $0.union($1) }
            let s = CGFloat(scale)
            // Konturlu rakamın dış kenarı ile sivri uç arasında en çok ¼ pt veya bir piksel fark.
            #expect(abs(digits.union(bolt).midX - 17 * s) <= max(1, s / 4), "%\(level)")
            #expect(abs(bolt.midY - digits.midY) <= 1, "%\(level)")
            // Açık kutuda 0,5 pt konturun içinden itibaren en az 1 pt boşluk kalır.
            let inset: CGFloat = style == .lightBox ? 1.5 : 2
            #expect(digits.minX >= (2 + inset) * s && bolt.maxX <= (32 - inset) * s)
            #expect(bolt.width >= 3 * s && bolt.width <= 5 * s + 1)
            for bounds in [digits, bolt] {
                let pureInk = (Int(bounds.minX)..<Int(bounds.maxX)).contains { x in
                    (Int(bounds.minY)..<Int(bounds.maxY)).contains { y in
                        ink(rep.colorAt(x: x, y: y)!) == 1
                    }
                }
                #expect(pureInk, "%\(level) · \(style) · \(bounds)")
            }
            // 8× ölçekte sivri uçların ve aralığın yuvarlama payı küçülür.
            if scale == 8 {
                #expect(abs(bolt.height / digits.height - (style == .lightBox || dark ? 0.80 : 0.75)) < 0.04, "%\(level)")
                #expect((1...1.75).contains((bolt.minX - digits.maxX) / s), "%\(level)")
            }
            if level == 50 { #expect(groups.contains { $0.minX < CGFloat(split) && $0.maxX > CGFloat(split) }) }
            if level == 75 && style == .darkBackground { #expect(bolt.minX < CGFloat(split) && bolt.maxX > CGFloat(split)) }
        }
    }

    @Test("Pilde, şarjda ve beklemede simge ve toplam genişlik piksel piksel sabittir",
          arguments: [1, 2], [false, true])
    @MainActor
    func stableWidth(scale: Int, dark: Bool) throws {
        for style in [MenuBarStyle.batteryLight, .batteryDark] {
            try checkStableWidth(scale: scale, dark: dark, style: style)
        }
    }

    @MainActor
    private func checkStableWidth(scale: Int, dark: Bool, style: MenuBarStyle) throws {
        let domain = "pilgec.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        settings.setMenuBarStyle(style)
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
        settings.setMenuBarStyle(.batteryLight)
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
