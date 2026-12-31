import Darwin
import Foundation

/// IOReport enerji sayaçları yalnızca panel açıkken, süreçlerle aynı aralıkta okunur.
final class ComputePowerReader {
    // Özel arayüz veya bir sembol yoksa uygulama sistem gücüyle çalışmaya devam eder.
    private struct API {
        typealias Report = Unmanaged<CFDictionary>
        typealias Channels = Unmanaged<CFMutableDictionary>
        typealias Label = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
        typealias Group = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Report?
        typealias Subscribe = @convention(c) (
            CFAllocator?, CFMutableDictionary, UnsafeMutablePointer<Channels?>, UInt64, CFTypeRef?
        ) -> Unmanaged<CFTypeRef>?
        typealias Read = @convention(c) (CFTypeRef, CFDictionary, CFTypeRef?) -> Report?
        typealias Delta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Report?
        typealias Value = @convention(c) (CFDictionary, Int32) -> Int64

        let group: Group
        let subscribe: Subscribe
        let read: Read
        let delta: Delta
        let name: Label
        let unit: Label
        let value: Value

        static let shared: API? = {
            guard let lib = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY | RTLD_LOCAL) else { return nil }
            guard let group = dlsym(lib, "IOReportCopyChannelsInGroup"),
                  let subscribe = dlsym(lib, "IOReportCreateSubscription"),
                  let read = dlsym(lib, "IOReportCreateSamples"),
                  let delta = dlsym(lib, "IOReportCreateSamplesDelta"),
                  let name = dlsym(lib, "IOReportChannelGetChannelName"),
                  let unit = dlsym(lib, "IOReportChannelGetUnitLabel"),
                  let value = dlsym(lib, "IOReportSimpleGetIntegerValue") else {
                dlclose(lib)
                return nil
            }
            return API(group: unsafeBitCast(group, to: Group.self),
                       subscribe: unsafeBitCast(subscribe, to: Subscribe.self),
                       read: unsafeBitCast(read, to: Read.self),
                       delta: unsafeBitCast(delta, to: Delta.self),
                       name: unsafeBitCast(name, to: Label.self),
                       unit: unsafeBitCast(unit, to: Label.self),
                       value: unsafeBitCast(value, to: Value.self))
        }()
    }

    private let api: API
    private let channels: CFMutableDictionary
    private let subscription: CFTypeRef
    private var previous: CFDictionary?

    init?() {
        guard let api = API.shared,
              let group = api.group("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let list = (group as NSDictionary)["IOReportChannels"] as? [NSDictionary],
              let channels = CFDictionaryCreateMutableCopy(nil, 0, group) else { return nil }
        let names = list.compactMap { api.name($0)?.takeUnretainedValue() as String? }
        guard names.contains(where: { Energy.matches($0, "CPU Energy") }),
              names.contains(where: { Energy.matches($0, "GPU Energy") }) else { return nil }
        var subscribed: API.Channels?
        let sub = api.subscribe(nil, channels, &subscribed, 0, nil)?.takeRetainedValue()
        defer { subscribed?.release() }
        guard let sub, let first = api.read(sub, channels, nil)?.takeRetainedValue() else { return nil }
        self.api = api
        self.channels = channels
        subscription = sub
        previous = first
    }

    func sample(elapsedSeconds: Double) -> Double? {
        let current = api.read(subscription, channels, nil)?.takeRetainedValue()
        defer { previous = current }
        guard let previous, let current,
              let delta = api.delta(previous, current, nil)?.takeRetainedValue(),
              let list = (delta as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return nil }
        var energy = Energy()
        for channel in list {
            guard let name = api.name(channel)?.takeUnretainedValue(),
                  let unit = api.unit(channel)?.takeUnretainedValue() else { continue }
            energy.add(name: name as String, unit: unit as String, delta: api.value(channel, 0))
        }
        return energy.watts(elapsedSeconds: elapsedSeconds)
    }

    struct Energy {
        private var joules: [String: Double] = [:]

        static func matches(_ name: String, _ total: String) -> Bool {
            name == total || (name.hasPrefix("DIE_") && name.hasSuffix("_" + total))
        }

        mutating func add(name: String, unit: String, delta: Int64) {
            guard delta >= 0 else { return }
            let scale: Double
            switch unit {
            case "J": scale = 1
            case "mJ": scale = 1e-3
            case "uJ", "µJ", "μJ": scale = 1e-6
            case "nJ": scale = 1e-9
            default: return
            }
            joules[name] = Double(delta) * scale
        }

        func watts(elapsedSeconds: Double) -> Double? {
            // Toplam sayaç varsa çekirdek ve DIE alt sayaçlarını tekrar toplama.
            func total(_ name: String) -> Double? {
                if let value = joules[name] { return value }
                let dies = joules.filter { Self.matches($0.key, name) }
                return dies.isEmpty ? nil : dies.values.reduce(0, +)
            }
            // Bazı macOS sürümlerinde CPU sayacı görünse de güncellenmez.
            guard elapsedSeconds.isFinite, elapsedSeconds > 0.05,
                  let cpu = total("CPU Energy"), cpu > 0, let gpu = total("GPU Energy") else { return nil }
            let ane = total("ANE Energy") ?? joules.reduce(0.0) { sum, channel in
                let name = channel.key
                guard name.hasPrefix("ANE") || name.hasPrefix("DIE_"),
                      let component = name.split(separator: "_").last,
                      component.hasPrefix("ANE"), Int(component.dropFirst(3)) != nil else { return sum }
                return sum + channel.value
            }
            return (cpu + gpu + ane) / elapsedSeconds
        }
    }
}
