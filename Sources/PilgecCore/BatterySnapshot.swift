import Foundation

public enum PowerFlowState: Equatable, Sendable {
    case charging
    case pluggedInFull
    case pluggedInNotCharging
    case discharging

    public var statusTitle: String {
        switch self {
        case .charging:             return "Şarj Oluyor"
        case .pluggedInFull:        return "Prize Takılı · Pil Dolu"
        case .pluggedInNotCharging: return "Prize Takılı · Şarj Beklemede"
        case .discharging:          return "Pilde Çalışıyor"
        }
    }
}

/// Ardışık pil ölçümlerinden şarjı doğrular ve sonucu tüm görünümlerle paylaşır.
public struct PowerFlowTracker {
    private var positiveSince: TimeInterval?
    private var charging = false

    public init() {}

    public mutating func update(_ sample: BatterySnapshot) -> BatterySnapshot {
        var result = sample
        // Şarj başladıktan sonra ufak dalgalanmalarda 1,5 W / 0,15 A alt eşiğini kullan.
        let positive = charging
            ? (sample.batteryFlowWatts >= 1.5 || sample.batteryAmperageA >= 0.15)
            : sample.hasChargingFlow
        if sample.externalConnected && sample.isInstalled && positive {
            let start = min(positiveSince ?? sample.timestamp, sample.timestamp)
            positiveSince = start
            charging = sample.timestamp - start >= 2
        } else {
            positiveSince = nil
            charging = false
        }
        result.confirmedCharging = charging
        return result
    }
}

public struct BatterySnapshot: Equatable, Sendable {
    public var timestamp: TimeInterval
    public var isInstalled: Bool
    public var percentage: Int                  // macOS UI yüzdesi (0..100)
    public var externalConnected: Bool
    public var isCharging: Bool
    fileprivate var confirmedCharging: Bool?
    public var isFullyCharged: Bool

    // Güç değerleri (Watt)
    public var adapterInputWatts: Double        // Adaptörden Mac'e giren toplam güç (örn. 67.7 W)
    public var batteryFlowWatts: Double         // + ise pile giren şarj gücü, - ise pilden çekilen güç
    public var systemLoadWatts: Double          // Mac'in o an tükettiği saf sistem gücü (örn. 5.1 W)

    // Elektriksel detaylar
    public var batteryVoltageV: Double          // Örn: 11.90 V
    public var batteryAmperageA: Double         // İşaretli amper (örn: +5.08 A veya -0.64 A)
    public var adapterVoltageV: Double          // Örn: 20.01 V (USB-C PD)
    public var adapterCurrentA: Double          // Örn: 3.38 A

    // Kapasite ve sağlık
    public var currentCapacityMAH: Int          // AppleRawCurrentCapacity (mAh)
    public var maxCapacityMAH: Int              // AppleRawMaxCapacity (mAh)
    public var designCapacityMAH: Int           // DesignCapacity (mAh)
    public var nominalCapacityMAH: Int          // NominalChargeCapacity (mAh)
    public var cycleCount: Int
    public var designCycleCount: Int

    // Sıcaklık (°C)
    public var temperatureC: Double?
    public var minTemperatureC: Double?
    public var avgTemperatureC: Double?
    public var maxTemperatureC: Double?

    // Süre tahmini (dakika, nil = hesaplanıyor veya geçersiz)
    public var minutesRemaining: Int?

    // Adaptör kimliği
    public var adapterName: String?
    public var adapterManufacturer: String?
    public var adapterRatedWatts: Int?
    public var adapterNegotiatedVolts: Double?
    public var adapterNegotiatedAmps: Double?

    public init(
        timestamp: TimeInterval = Date().timeIntervalSince1970,
        isInstalled: Bool = true,
        percentage: Int = 0,
        externalConnected: Bool = false,
        isCharging: Bool = false,
        isFullyCharged: Bool = false,
        adapterInputWatts: Double = 0,
        batteryFlowWatts: Double = 0,
        systemLoadWatts: Double = 0,
        batteryVoltageV: Double = 0,
        batteryAmperageA: Double = 0,
        adapterVoltageV: Double = 0,
        adapterCurrentA: Double = 0,
        currentCapacityMAH: Int = 0,
        maxCapacityMAH: Int = 0,
        designCapacityMAH: Int = 0,
        nominalCapacityMAH: Int = 0,
        cycleCount: Int = 0,
        designCycleCount: Int = 1000,
        temperatureC: Double? = nil,
        minTemperatureC: Double? = nil,
        avgTemperatureC: Double? = nil,
        maxTemperatureC: Double? = nil,
        minutesRemaining: Int? = nil,
        adapterName: String? = nil,
        adapterManufacturer: String? = nil,
        adapterRatedWatts: Int? = nil,
        adapterNegotiatedVolts: Double? = nil,
        adapterNegotiatedAmps: Double? = nil
    ) {
        self.timestamp = timestamp
        self.isInstalled = isInstalled
        self.percentage = percentage
        self.externalConnected = externalConnected
        self.isCharging = isCharging
        self.isFullyCharged = isFullyCharged
        self.adapterInputWatts = adapterInputWatts
        self.batteryFlowWatts = batteryFlowWatts
        self.systemLoadWatts = systemLoadWatts
        self.batteryVoltageV = batteryVoltageV
        self.batteryAmperageA = batteryAmperageA
        self.adapterVoltageV = adapterVoltageV
        self.adapterCurrentA = adapterCurrentA
        self.currentCapacityMAH = currentCapacityMAH
        self.maxCapacityMAH = maxCapacityMAH
        self.designCapacityMAH = designCapacityMAH
        self.nominalCapacityMAH = nominalCapacityMAH
        self.cycleCount = cycleCount
        self.designCycleCount = designCycleCount
        self.temperatureC = temperatureC
        self.minTemperatureC = minTemperatureC
        self.avgTemperatureC = avgTemperatureC
        self.maxTemperatureC = maxTemperatureC
        self.minutesRemaining = minutesRemaining
        self.adapterName = adapterName
        self.adapterManufacturer = adapterManufacturer
        self.adapterRatedWatts = adapterRatedWatts
        self.adapterNegotiatedVolts = adapterNegotiatedVolts
        self.adapterNegotiatedAmps = adapterNegotiatedAmps
    }

    fileprivate var hasChargingFlow: Bool {
        batteryFlowWatts >= 2 || batteryAmperageA >= 0.2
    }

    public var flowState: PowerFlowState {
        guard externalConnected else { return .discharging }
        if confirmedCharging ?? hasChargingFlow { return .charging }
        if percentage >= 100 || (isFullyCharged && percentage >= 99) { return .pluggedInFull }
        return .pluggedInNotCharging
    }

    // Eski çağrılar için korunur. Yüzde sınırı yalnızca süre hesabını etkiler.
    public func flowState(activeChargeLimit: Int?) -> PowerFlowState { flowState }

    /// Akıllı ana Watt değeri: Adaptördeyken prizden çekilen toplam anlık güç, pildeyken pilden çekilen anlık güç.
    public var primaryActiveWatts: Double {
        if externalConnected {
            if adapterInputWatts > 0.05 {
                return adapterInputWatts
            }
            return max(0, systemLoadWatts + max(0, batteryFlowWatts))
        } else {
            if systemLoadWatts > 0.05 {
                return systemLoadWatts
            }
            return abs(batteryFlowWatts)
        }
    }

    /// Pil sağlığı yüzdesi (AppleRawMaxCapacity / DesignCapacity)
    public var healthPercent: Double {
        guard designCapacityMAH > 0, maxCapacityMAH > 0 else { return 100.0 }
        let ratio = (Double(maxCapacityMAH) / Double(designCapacityMAH)) * 100.0
        return min(105.0, max(0.0, ratio))
    }

    /// Tahmini maksimum enerji kapasitesi (Wh)
    public var estimatedMaxEnergyWh: Double {
        return (Double(maxCapacityMAH) * 11.4) / 1000.0
    }

    /// Tahmini mevcut enerji (Wh)
    public var estimatedCurrentEnergyWh: Double {
        return (Double(currentCapacityMAH) * 11.4) / 1000.0
    }

    public var menuBarSymbolName: String {
        switch flowState {
        case .charging:
            return "bolt.fill"
        case .pluggedInFull, .pluggedInNotCharging:
            return "powerplug.fill"
        case .discharging:
            if percentage >= 88 { return "battery.100percent" }
            if percentage >= 63 { return "battery.75percent" }
            if percentage >= 38 { return "battery.50percent" }
            if percentage >= 15 { return "battery.25percent" }
            return "battery.0percent"
        }
    }
}

public enum BatteryFormatter {
    public static func watts(_ value: Double, showDecimal: Bool = true, signed: Bool = false) -> String {
        let absVal = abs(value)
        let prefix: String
        if signed {
            if value > 0.05 { prefix = "+" }
            else if value < -0.05 { prefix = "-" }
            else { prefix = "" }
        } else {
            prefix = value < -0.05 ? "-" : ""
        }

        if !showDecimal || absVal >= 100.0 {
            return String(format: "%@%.0fW", prefix, absVal)
        }
        return String(format: "%@%.1fW", prefix, absVal)
    }

    public static func wattsSpaced(_ value: Double, signed: Bool = false) -> String {
        let absVal = abs(value)
        let prefix: String
        if signed {
            if value > 0.05 { prefix = "+" }
            else if value < -0.05 { prefix = "-" }
            else { prefix = "" }
        } else {
            prefix = value < -0.05 ? "-" : ""
        }
        return String(format: "%@%.1f W", prefix, absVal)
    }

    public static func shortDuration(minutes: Int?) -> String? {
        guard let m = minutes, m > 0, m < 6000 else { return nil }
        let h = m / 60
        let rem = m % 60
        if h > 0 {
            return "\(h)s \(rem)d"
        }
        return "\(rem)d"
    }

    public static func longDuration(minutes: Int?, flowState: PowerFlowState, now: Date = Date()) -> String {
        guard (flowState == .charging || flowState == .discharging),
              let m = minutes, m > 0, m < 6000 else {
            switch flowState {
            case .charging: return "Süre hesaplanıyor…"
            case .pluggedInFull: return "Tam dolu"
            case .pluggedInNotCharging: return "Harici güçte"
            case .discharging: return "Süre hesaplanıyor…"
            }
        }

        let durationAndETA = durationAndETA(minutes: m, now: now)
        return flowState == .charging
            ? "Dolmasına \(durationAndETA)"
            : "Kalan ~\(durationAndETA)"
    }

    public static func chargingStatusLine(
        for snapshot: BatterySnapshot,
        activeChargeLimit: Int?,
        now: Date = Date()
    ) -> String {
        let flowState = snapshot.flowState
        let minutesRemaining = displayedMinutesRemaining(for: snapshot, activeChargeLimit: activeChargeLimit)

        if snapshot.externalConnected,
           let activeChargeLimit,
           activeChargeLimit > 0,
           activeChargeLimit < 100,
           flowState == .charging {
            guard snapshot.percentage < activeChargeLimit else { return flowState.statusTitle }
            guard let minutesRemaining else {
                return "\(flowState.statusTitle) · %\(activeChargeLimit)'e süre hesaplanıyor…"
            }
            let duration = durationAndETA(minutes: minutesRemaining, now: now)
            return "\(flowState.statusTitle) · %\(activeChargeLimit)'e \(duration)"
        }

        return "\(flowState.statusTitle) · \(longDuration(minutes: minutesRemaining, flowState: flowState, now: now))"
    }

    public static func displayedMinutesRemaining(
        for snapshot: BatterySnapshot,
        activeChargeLimit: Int?
    ) -> Int? {
        guard snapshot.externalConnected,
              let activeChargeLimit,
              activeChargeLimit > 0,
              activeChargeLimit < 100 else {
            return snapshot.minutesRemaining
        }

        guard snapshot.percentage < activeChargeLimit,
              snapshot.flowState == .charging else {
            return nil
        }
        return minutesToChargeLimit(for: snapshot, chargeLimit: activeChargeLimit)
    }

    private static func minutesToChargeLimit(for snapshot: BatterySnapshot, chargeLimit: Int) -> Int? {
        let remainingCapacityMAH: Double
        if snapshot.maxCapacityMAH > 0 {
            let targetCapacityMAH = Double(snapshot.maxCapacityMAH) * (Double(chargeLimit) / 100.0)
            remainingCapacityMAH = targetCapacityMAH - Double(snapshot.currentCapacityMAH)
        } else {
            remainingCapacityMAH = 0
        }

        let voltage = snapshot.batteryVoltageV > 0.5 ? snapshot.batteryVoltageV : 11.4
        let power = snapshot.batteryFlowWatts > 0.5
            ? snapshot.batteryFlowWatts
            : (snapshot.batteryAmperageA > 0.05 && snapshot.batteryVoltageV > 0.5
                ? snapshot.batteryAmperageA * snapshot.batteryVoltageV
                : 0)

        if remainingCapacityMAH > 0, power > 0.5 {
            let remainingEnergyWh = remainingCapacityMAH * voltage / 1000.0
            let minutes = remainingEnergyWh / power * 60.0
            if minutes.isFinite, minutes > 0, minutes < 6000 {
                return Int(ceil(minutes))
            }
        }

        guard let fullMinutes = snapshot.minutesRemaining,
              fullMinutes > 0,
              fullMinutes < 6000,
              snapshot.percentage < 100 else {
            return nil
        }
        let remainingPercent = Double(chargeLimit - snapshot.percentage)
        let fullRemainingPercent = Double(100 - snapshot.percentage)
        let minutes = Double(fullMinutes) * remainingPercent / fullRemainingPercent
        guard minutes.isFinite, minutes > 0, minutes < 6000 else { return nil }
        return Int(ceil(minutes))
    }

    private static func durationAndETA(minutes: Int, now: Date) -> String {
        let h = minutes / 60
        let rem = minutes % 60
        let timeText = h > 0 ? "\(h) sa \(rem) dk" : "\(rem) dk"

        let targetDate = now.addingTimeInterval(TimeInterval(minutes * 60))
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "tr_TR")
        cal.timeZone = .current
        let comps = cal.dateComponents([.hour, .minute], from: targetDate)
        let clockText = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)

        let dayDiff = cal.dateComponents(
            [.day],
            from: cal.startOfDay(for: now),
            to: cal.startOfDay(for: targetDate)
        ).day ?? 0

        let etaText: String
        if dayDiff <= 0 {
            etaText = "(~\(clockText))"
        } else if dayDiff == 1 {
            etaText = "(Yarın \(clockText))"
        } else {
            etaText = "(+\(dayDiff) gün \(clockText))"
        }

        return "\(timeText) \(etaText)"
    }

    public static func menuBarText(for snap: BatterySnapshot, mode: MenuBarDisplayMode, showDecimal: Bool) -> String {
        switch mode {
        case .iconOnly:
            return ""
        case .wattOnly:
            return watts(snap.primaryActiveWatts, showDecimal: showDecimal, signed: false)
        case .wattAndPercent:
            let w = watts(snap.primaryActiveWatts, showDecimal: showDecimal, signed: false)
            return "\(w) · %\(snap.percentage)"
        case .percentAndWatt:
            let w = watts(snap.primaryActiveWatts, showDecimal: showDecimal, signed: false)
            return "%\(snap.percentage) · \(w)"
        case .signedBatteryWatt:
            return watts(snap.batteryFlowWatts, showDecimal: showDecimal, signed: true)
        case .wattAndTime:
            let w = watts(snap.primaryActiveWatts, showDecimal: showDecimal, signed: false)
            if let t = shortDuration(minutes: snap.minutesRemaining) {
                return "\(w) · \(t)"
            }
            return "\(w) · %\(snap.percentage)"
        case .percentAndTime:
            if let t = shortDuration(minutes: snap.minutesRemaining) {
                return "%\(snap.percentage) · \(t)"
            }
            return "%\(snap.percentage)"
        case .percentOnly:
            return "%\(snap.percentage)"
        }
    }

    /// Menü çubuğunda aktif görünüm formatı için olası en geniş örnek metni döndürür.
    public static func widestMenuBarSample(mode: MenuBarDisplayMode, showDecimal: Bool) -> String {
        let maxUnsignedWatt = showDecimal ? "99.9W" : "99W"
        let maxSignedWatt = showDecimal ? "+99.9W" : "+99W"

        switch mode {
        case .iconOnly:
            return ""
        case .wattOnly:
            return maxUnsignedWatt
        case .signedBatteryWatt:
            return maxSignedWatt
        case .wattAndPercent:
            return "\(maxUnsignedWatt) · %99"
        case .percentAndWatt:
            return "%99 · \(maxUnsignedWatt)"
        case .wattAndTime:
            return "\(maxUnsignedWatt) · 19s 59d"
        case .percentAndTime:
            return "%99 · 19s 59d"
        case .percentOnly:
            return "%99"
        }
    }
}

/// Sabit kapasiteli (240 bayt), sıfır dinamik tahsisli (zero-reallocation) halka tampon.
public struct PowerHistoryRingBuffer: Sendable {
    public let capacity: Int
    private var storage: [Float]
    private var head: Int = 0
    public private(set) var count: Int = 0

    public init(capacity: Int = 60) {
        let cap = max(8, capacity)
        self.capacity = cap
        self.storage = Array(repeating: 0, count: cap)
    }

    public mutating func append(_ watts: Double) {
        storage[head] = Float(watts)
        head = (head + 1) % capacity
        if count < capacity {
            count += 1
        }
    }

    public var chronologicalValues: [Float] {
        guard count > 0 else { return [] }
        if count < capacity {
            return Array(storage[0..<count])
        }
        var result = [Float]()
        result.reserveCapacity(capacity)
        for i in 0..<capacity {
            result.append(storage[(head + i) % capacity])
        }
        return result
    }
}
