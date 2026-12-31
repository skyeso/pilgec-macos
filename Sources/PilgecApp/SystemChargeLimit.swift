import Foundation
import ChargeReader

enum SystemChargeLimit {
    private static let key = "pilgec.lastVerifiedSystemChargeLimit"
    private static let valid = [80, 85, 90, 95, 100]

    struct Reading: Equatable {
        enum Mode { case cached, settings, limited, temporary }
        var limit: Int?
        var mode: Mode = .cached

        init(limit: Int? = nil, mode: Mode = .cached) {
            self.limit = limit
            self.mode = mode
        }

        init(manual: Int, rawMode: Int) {
            // PowerUI'da %100 tek başına geçici tam şarj anlamına gelmez.
            self.limit = manual
            switch (rawMode, manual) {
            case (3, 100): mode = .temporary
            case (1, 80), (1, 85), (1, 90), (1, 95): mode = .limited
            default: mode = .settings
            }
        }
    }

    static func read(onAC: Bool) -> Reading {
        let manual = Int(PilgecManualLimit())
        let defaults = UserDefaults.standard
        let cached = defaults.integer(forKey: key)
        let reading: Reading
        if valid.contains(manual) {
            reading = Reading(manual: manual, rawMode: Int(PilgecManualMode()))
        } else if let value = current(), value != 100 || onAC {
            reading = Reading(limit: value, mode: .settings)
        } else {
            return Reading(limit: valid.contains(cached) ? cached : nil)
        }
        if reading.mode != .temporary, let value = reading.limit, value != cached {
            defaults.set(value, forKey: key)
        }
        return reading
    }

    // Yalnızca seri limit kuyruğunda. Tek istekten sonra sistem durumunu tekrar oku.
    static func change(_ operation: FullChargeSession.Operation, onAC: Bool) -> (accepted: Bool, reading: Reading) {
        let accepted = PilgecRequestTemporaryCharge(Int32(operation.expectedLimit), operation == .restore)
        var reading = read(onAC: onAC)
        if accepted && !operation.confirmed(by: reading) {
            Thread.sleep(forTimeInterval: 0.6)
            reading = read(onAC: onAC)
        }
        return (accepted, reading)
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
