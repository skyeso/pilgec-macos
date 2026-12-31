import Foundation
import ChargeReader

struct SystemChargeLimit {
    private static let key = "pilgec.lastVerifiedSystemChargeLimit"
    private static let restoreKey = "pilgec.temporaryCharge.originalLimit"
    static let valid = [80, 85, 90, 95, 100]

    struct Reading: Equatable {
        enum Mode { case cached, settings, limited, unlimited, temporary }
        var limit: Int?
        var mode: Mode = .cached
        var restoreLimit: Int?

        func matches(_ target: Int) -> Bool {
            limit == target && mode == (target == 100 ? .unlimited : .limited)
        }

        var verified: Bool { mode == .limited || mode == .unlimited || mode == .temporary }

        init(limit: Int? = nil, mode: Mode = .cached) {
            self.limit = limit
            self.mode = mode
        }

        init(manual: Int, rawMode: Int) {
            // PowerUI'da %100 tek başına geçici tam şarj anlamına gelmez.
            self.limit = manual
            switch (rawMode, manual) {
            case (3, 100): mode = .temporary
            case (0...2, 100): mode = .unlimited
            case (1, 80), (1, 85), (1, 90), (1, 95): mode = .limited
            default: mode = .settings
            }
        }
    }

    struct Client {
        var read: () -> Reading?
        var start: (Int) -> String?
        var set: (_ limit: Int, _ current: Int, _ temporary: Bool) -> String?
        var wait: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }

        static let system = Client(
            read: {
                let limit = Int(PilgecManualLimit())
                guard valid.contains(limit) else { return nil }
                return Reading(manual: limit, rawMode: Int(PilgecManualMode()))
            },
            start: { PilgecStartTemporaryCharge(Int32($0)) },
            set: { PilgecSetManualLimit(Int32($0), Int32($1), $2) }
        )
    }

    struct Result {
        let reading: Reading
        let error: String?
    }

    private let defaults: UserDefaults
    private let client: Client

    init(defaults: UserDefaults = .standard, client: Client = .system) {
        self.defaults = defaults
        self.client = client
    }

    var savedLimit: Int? {
        let limit = defaults.integer(forKey: Self.restoreKey)
        return Self.valid.contains(limit) && limit < 100 ? limit : nil
    }

    // Yalnızca seri şarj kuyruğunda. Önbellek ve powerd yedeği yazmayı yetkilendirmez.
    private func sample(onAC: Bool) -> Reading {
        let cached = defaults.integer(forKey: Self.key)
        let reading: Reading
        if let manual = client.read() {
            reading = manual
        } else if let value = Self.current(), value != 100 || onAC {
            reading = Reading(limit: value, mode: .settings)
        } else {
            return Reading(limit: Self.valid.contains(cached) ? cached : nil)
        }
        if reading.mode != .temporary, let value = reading.limit, value != cached {
            defaults.set(value, forKey: Self.key)
        }
        return reading
    }

    private func reconcile(_ reading: Reading, finishing: Bool = false) -> Reading {
        guard let savedLimit else { return reading }
        var value = reading
        // Fiş çekilirken macOS önce kendi %80 varsayılanına dönmüş olabilir.
        if reading.mode == .temporary || (finishing && reading.matches(80) && savedLimit != 80) {
            value.restoreLimit = savedLimit
        } else if reading.verified {
            defaults.removeObject(forKey: Self.restoreKey)
        }
        return value
    }

    func read(onAC: Bool, finishing: Bool = false) -> Reading {
        reconcile(sample(onAC: onAC), finishing: finishing)
    }

    func change(_ operation: FullChargeSession.Operation, onAC: Bool, automatic: Bool = false) -> Result {
        let before = sample(onAC: onAC)
        let original = savedLimit
        let error: String?
        guard before.verified, let current = before.limit else {
            return Result(reading: before, error: "PowerUI etkin şarj sınırını doğrulayamadı.")
        }
        switch operation {
        case .start(let expected):
            guard onAC, expected < 100, before.matches(expected) else {
                return Result(reading: reconcile(before), error: "Şarj sınırı veya güç kaynağı değişti.")
            }
            defaults.set(current, forKey: Self.restoreKey)
            error = client.start(current)
            if error != nil { defaults.removeObject(forKey: Self.restoreKey) }
        case .restore:
            guard let target = original else {
                return Result(reading: before, error: "Tam şarj öncesindeki sınır bulunamadı.")
            }
            if before.matches(target) { return Result(reading: reconcile(before), error: nil) }
            guard before.mode == .temporary || (automatic && before.matches(80)) else {
                return Result(reading: reconcile(before), error: "Şarj sınırı başka bir işlemle değiştirildi.")
            }
            error = client.set(target, current, before.mode == .temporary)
        case .select(let target):
            guard Self.valid.contains(target) else {
                return Result(reading: before, error: "Geçersiz şarj sınırı.")
            }
            if before.matches(target) { return Result(reading: reconcile(before), error: nil) }
            error = client.set(target, current, before.mode == .temporary)
        }

        // Yazmayı tekrarlama. PowerUI yeni değeri yayımlayana kadar kısa süre bekle.
        var after = sample(onAC: onAC)
        if error == nil {
            for delay in [0.15, 0.35, 0.65] {
                if operation.confirmed(by: after, restoring: original) { break }
                client.wait(delay)
                after = sample(onAC: onAC)
            }
        }
        let value = reconcile(after)
        if let error { return Result(reading: value, error: error) }
        guard operation.confirmed(by: after, restoring: original) else {
            let message: String
            switch operation {
            case .start: message = "PowerUI geçici tam şarjı doğrulamadı."
            case .restore:
                let target = original.map { "%\($0)" } ?? "önceki"
                message = "PowerUI \(target) sınırına dönüşü doğrulamadı."
            case .select(let target): message = "PowerUI %\(target) seçimini doğrulamadı."
            }
            return Result(reading: value, error: message)
        }
        return Result(reading: value, error: nil)
    }

    private static func current() -> Int? {
        let url = URL(fileURLWithPath: "/Library/Preferences/com.apple.powerd.charging.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let archive = plist["policies"] as? Data else { return nil }
        return decode(archive)
    }

    static func decode(_ archive: Data) -> Int? {
        guard let decoder = try? NSKeyedUnarchiver(forReadingFrom: archive) else { return nil }
        decoder.requiresSecureCoding = true
        decoder.decodingFailurePolicy = .setErrorAndReturn
        decoder.setClass(Policy.self, forClassName: "ChargeCtrlPolicy")
        defer { decoder.finishDecoding() }
        guard let policies = decoder.decodeObject(of: [NSArray.self, Policy.self],
            forKey: NSKeyedArchiveRootObjectKey) as? [Policy], decoder.error == nil else { return nil }
        // An empty manual policy is meaningful only on settled AC power.
        let manual = policies.filter { $0.reason == "manualChargeLimit" && !$0.terminated }
        guard let policy = manual.first else { return 100 }
        guard manual.count == 1, valid.contains(policy.limit) else { return nil }
        return policy.limit
    }

    @objc(PilgecChargePolicy) private final class Policy: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }
        let reason: String
        let limit: Int
        let terminated: Bool

        required init?(coder: NSCoder) {
            guard let reason = coder.decodeObject(of: NSString.self, forKey: "reason") as String?,
                  coder.containsValue(forKey: "terminated") else { return nil }
            self.reason = reason
            limit = coder.decodeInteger(forKey: "soclimit")
            terminated = coder.decodeBool(forKey: "terminated")
        }

        func encode(with coder: NSCoder) {
            coder.encode(reason, forKey: "reason")
            coder.encode(limit, forKey: "soclimit")
            coder.encode(terminated, forKey: "terminated")
        }
    }
}
