import Foundation
import ChargeReader

enum SystemChargeLimit {
    private static let key = "pilgec.lastVerifiedSystemChargeLimit"
    private static let valid = [80, 85, 90, 95, 100]

    static func read(onAC: Bool) -> Int? {
        let manual = Int(PilgecManualLimit())
        let defaults = UserDefaults.standard
        let cached = defaults.integer(forKey: key)
        let value = valid.contains(manual) ? manual : current().flatMap {
            $0 == 100 && !onAC ? nil : $0
        }
        guard let value else { return valid.contains(cached) ? cached : nil }
        if value != cached { defaults.set(value, forKey: key) }
        return value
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
