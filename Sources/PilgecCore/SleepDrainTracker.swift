import Foundation

public struct SleepEntryState: Equatable, Sendable {
    public let timestamp: TimeInterval
    public let percentage: Int
    public let capacityMAH: Int
    public let externalConnected: Bool

    public init(timestamp: TimeInterval, percentage: Int, capacityMAH: Int, externalConnected: Bool) {
        self.timestamp = timestamp
        self.percentage = percentage
        self.capacityMAH = capacityMAH
        self.externalConnected = externalConnected
    }
}

public struct SleepDrainRecord: Equatable, Sendable {
    public let durationSeconds: TimeInterval
    public let startPercentage: Int
    public let endPercentage: Int
    public let startMAH: Int
    public let endMAH: Int
    public let chargedDuringSleep: Bool

    public init(
        durationSeconds: TimeInterval,
        startPercentage: Int,
        endPercentage: Int,
        startMAH: Int,
        endMAH: Int,
        chargedDuringSleep: Bool
    ) {
        self.durationSeconds = max(0, durationSeconds)
        self.startPercentage = startPercentage
        self.endPercentage = endPercentage
        self.startMAH = startMAH
        self.endMAH = endMAH
        self.chargedDuringSleep = chargedDuringSleep
    }

    public var percentageDelta: Int {
        endPercentage - startPercentage
    }

    public var mahLoss: Int {
        max(0, startMAH - endMAH)
    }

    public var formattedDuration: String {
        let totalMinutes = max(0, Int((durationSeconds / 60.0).rounded()))
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours > 0 {
            return "\(hours) sa \(mins) dk"
        } else if mins > 0 {
            return "\(mins) dk"
        } else {
            return "<1 dk"
        }
    }

    public var formattedSummary: String {
        if chargedDuringSleep {
            let gain = max(0, endPercentage - startPercentage)
            return "Uykuda Şarj Oldu (+%\(gain))"
        }
        let loss = startPercentage - endPercentage
        if loss > 0 {
            if mahLoss > 0 {
                return "-%\(loss) · \(formattedDuration) (-\(mahLoss) mAh)"
            }
            return "-%\(loss) · \(formattedDuration)"
        }
        return "%0 · \(formattedDuration)"
    }
}

/// Tamamen olay güdümlü (willSleep / didWake), sıfır arka plan yüküne sahip uyku pil kaçağı izleyicisi.
public final class SleepDrainTracker {
    public static let shared = SleepDrainTracker()

    private enum Keys {
        static let pendingTimestamp = "pilgec.sleep.pending.ts"
        static let pendingPercent = "pilgec.sleep.pending.pct"
        static let pendingMAH = "pilgec.sleep.pending.mah"
        static let pendingExternal = "pilgec.sleep.pending.ext"

        static let lastHasRecord = "pilgec.sleep.last.exists"
        static let lastDuration = "pilgec.sleep.last.duration"
        static let lastStartPct = "pilgec.sleep.last.startPct"
        static let lastEndPct = "pilgec.sleep.last.endPct"
        static let lastStartMAH = "pilgec.sleep.last.startMAH"
        static let lastEndMAH = "pilgec.sleep.last.endMAH"
        static let lastCharged = "pilgec.sleep.last.charged"
    }

    private let defaults: UserDefaults
    public private(set) var pendingSleep: SleepEntryState?
    public private(set) var lastRecord: SleepDrainRecord?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.pendingSleep = Self.loadPending(from: defaults)
        self.lastRecord = Self.loadLastRecord(from: defaults)
    }

    public var displaySummary: String {
        lastRecord?.formattedSummary ?? "Henüz kayıt yok"
    }

    public func recordWillSleep(snapshot: BatterySnapshot, now: TimeInterval? = nil) {
        guard snapshot.isInstalled else { return }
        let ts = now ?? snapshot.timestamp
        let entry = SleepEntryState(
            timestamp: ts,
            percentage: snapshot.percentage,
            capacityMAH: snapshot.currentCapacityMAH,
            externalConnected: snapshot.externalConnected
        )
        pendingSleep = entry
        defaults.set(entry.timestamp, forKey: Keys.pendingTimestamp)
        defaults.set(entry.percentage, forKey: Keys.pendingPercent)
        defaults.set(entry.capacityMAH, forKey: Keys.pendingMAH)
        defaults.set(entry.externalConnected, forKey: Keys.pendingExternal)
    }

    @discardableResult
    public func recordDidWake(snapshot: BatterySnapshot, now: TimeInterval? = nil) -> SleepDrainRecord? {
        guard snapshot.isInstalled, let start = pendingSleep else { return nil }
        let wakeTS = now ?? snapshot.timestamp
        let elapsed = wakeTS - start.timestamp
        clearPending()

        guard elapsed >= 1.0 else { return lastRecord }

        let pctGain = snapshot.percentage - start.percentage
        let mahGain = snapshot.currentCapacityMAH - start.capacityMAH
        let wasCharged = (!start.externalConnected && snapshot.externalConnected)
            || (pctGain > 0 && (start.externalConnected || snapshot.externalConnected || mahGain > 15))

        let record = SleepDrainRecord(
            durationSeconds: elapsed,
            startPercentage: start.percentage,
            endPercentage: snapshot.percentage,
            startMAH: start.capacityMAH,
            endMAH: snapshot.currentCapacityMAH,
            chargedDuringSleep: wasCharged
        )
        lastRecord = record
        saveLastRecord(record)
        return record
    }

    private func clearPending() {
        pendingSleep = nil
        defaults.removeObject(forKey: Keys.pendingTimestamp)
        defaults.removeObject(forKey: Keys.pendingPercent)
        defaults.removeObject(forKey: Keys.pendingMAH)
        defaults.removeObject(forKey: Keys.pendingExternal)
    }

    private func saveLastRecord(_ record: SleepDrainRecord) {
        defaults.set(true, forKey: Keys.lastHasRecord)
        defaults.set(record.durationSeconds, forKey: Keys.lastDuration)
        defaults.set(record.startPercentage, forKey: Keys.lastStartPct)
        defaults.set(record.endPercentage, forKey: Keys.lastEndPct)
        defaults.set(record.startMAH, forKey: Keys.lastStartMAH)
        defaults.set(record.endMAH, forKey: Keys.lastEndMAH)
        defaults.set(record.chargedDuringSleep, forKey: Keys.lastCharged)
    }

    private static func loadPending(from defaults: UserDefaults) -> SleepEntryState? {
        guard defaults.object(forKey: Keys.pendingTimestamp) != nil else { return nil }
        let ts = defaults.double(forKey: Keys.pendingTimestamp)
        guard ts > 0 else { return nil }
        return SleepEntryState(
            timestamp: ts,
            percentage: defaults.integer(forKey: Keys.pendingPercent),
            capacityMAH: defaults.integer(forKey: Keys.pendingMAH),
            externalConnected: defaults.bool(forKey: Keys.pendingExternal)
        )
    }

    private static func loadLastRecord(from defaults: UserDefaults) -> SleepDrainRecord? {
        guard defaults.bool(forKey: Keys.lastHasRecord) else { return nil }
        return SleepDrainRecord(
            durationSeconds: defaults.double(forKey: Keys.lastDuration),
            startPercentage: defaults.integer(forKey: Keys.lastStartPct),
            endPercentage: defaults.integer(forKey: Keys.lastEndPct),
            startMAH: defaults.integer(forKey: Keys.lastStartMAH),
            endMAH: defaults.integer(forKey: Keys.lastEndMAH),
            chargedDuringSleep: defaults.bool(forKey: Keys.lastCharged)
        )
    }
}
