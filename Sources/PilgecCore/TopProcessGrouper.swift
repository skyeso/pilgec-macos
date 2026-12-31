import Foundation

public struct RunningAppMetadata: Equatable, Sendable {
    public let pid: Int32
    public let bundlePath: String?
    public let executablePath: String?
    public let localizedName: String
    public let isRegularApp: Bool

    public init(
        pid: Int32,
        bundlePath: String?,
        executablePath: String? = nil,
        localizedName: String,
        isRegularApp: Bool
    ) {
        self.pid = pid
        self.bundlePath = bundlePath
        self.executablePath = executablePath
        self.localizedName = localizedName
        self.isRegularApp = isRegularApp
    }
}

public struct TopConsumerApp: Equatable, Sendable {
    public let name: String
    /// Etkinlik Monitörü benzeri bileşik Enerji Etkisi skoru (örn. 14.2, 3.8).
    public let energyImpact: Double
    /// Watt payı için yuvarlanmamış süreç toplamı. Uyku engeli puanı yalnızca eski göstergede kullanılır.
    public let activityScore: Double
    public let iconPath: String
    public let pid: Int32?
    public let preventsSleep: Bool

    public var toolTip: String {
        if preventsSleep {
            return "\(name) · Uyku Engeli Aktif"
        }
        if let pid = pid, pid > 0 {
            return "\(name) (PID: \(pid))"
        }
        return name
    }

    public init(
        name: String,
        energyImpact: Double,
        activityScore: Double? = nil,
        iconPath: String,
        pid: Int32? = nil,
        preventsSleep: Bool = false
    ) {
        self.name = name
        self.energyImpact = energyImpact
        self.activityScore = activityScore ?? energyImpact
        self.iconPath = iconPath
        self.pid = pid
        self.preventsSleep = preventsSleep
    }
}

/// Native `proc_pid_rusage(RUSAGE_INFO_V4)` + `proc_pidpath` üzerinden alınan tekil süreç delta enerji örneği.
public struct ProcessEnergySample: Equatable, Sendable {
    public let pid: Int32
    public let ppid: Int32
    /// Bu süreç için hesaplanan bileşik Enerji Etkisi katkısı (CPU + Idle Wakeups + Disk I/O).
    public let energyScore: Double
    /// Sürecin aktif bir uyku engelleme (`PreventUserIdleSystemSleep` vb.) tutup tutmadığı.
    public let preventsSleep: Bool
    /// `proc_pidpath` ile alınan kesilmemiş tam çalıştırılabilir dosya yolu.
    public let executablePath: String

    public init(
        pid: Int32,
        ppid: Int32,
        energyScore: Double,
        preventsSleep: Bool = false,
        executablePath: String
    ) {
        self.pid = pid
        self.ppid = ppid
        self.energyScore = energyScore
        self.preventsSleep = preventsSleep
        self.executablePath = executablePath
    }
}

public enum TopProcessGrouper {
    /// Uygulama başına uykuyu engelleyen (`PreventUserIdleSystemSleep` vb.) güç beyanı ek ağırlığı.
    public static let sleepAssertionBonus: Double = 1.5
    /// Listede gösterilecek anlamlı minimum Enerji Etkisi eşiği.
    public static let defaultMinimumEnergyImpact: Double = 2.0

    /// İki ölçüm arasındaki delta CPU süresi (saniye), boşta uyanma (wakeup) sayısı ve disk I/O (bayt) değerlerinden
    /// Etkinlik Monitörü *Enerji Etkisi* ölçeğine uyumlu tekil süreç enerji puanı üretir.
    ///
    /// Formül:
    /// - CPU bileşeni: `(cpuDeltaSeconds / elapsedSeconds) * 100.0` (1 tam çekirdek = 100 puan)
    /// - Wakeup bileşeni: `min(35.0, (Double(deltaWakeups) / elapsedSeconds) * 0.02)` (100 wakeup/sn = +2.0 puan)
    /// - Disk I/O bileşeni: `min(35.0, (diskMB / elapsedSeconds) * 0.35)` (10 MB/sn = +3.5 puan)
    public static func computeProcessEnergyScore(
        cpuDeltaSeconds: Double,
        deltaWakeups: UInt64,
        deltaDiskBytes: UInt64,
        elapsedSeconds: Double
    ) -> Double {
        guard elapsedSeconds > 0.001 else { return 0.0 }

        let cpuScore = max(0.0, (cpuDeltaSeconds / elapsedSeconds) * 100.0)
        let wakeupsPerSec = Double(deltaWakeups) / elapsedSeconds
        let wakeupScore = min(35.0, wakeupsPerSec * 0.02)

        let diskMBPerSec = (Double(deltaDiskBytes) / 1_000_000.0) / elapsedSeconds
        let diskScore = min(35.0, diskMBPerSec * 0.35)

        return cpuScore + wakeupScore + diskScore
    }

    private struct AppBucket {
        var name: String
        var iconPath: String
        var baseEnergy: Double
        var primaryPID: Int32?
        var preventsSleep: Bool

        var totalEnergy: Double {
            baseEnergy + (preventsSleep ? TopProcessGrouper.sleepAssertionBonus : 0.0)
        }
    }

    /// Yalnızca gerçek kullanıcı `.app` uygulamalarını (`NSRunningApplication` / `/Applications`, `/System/Applications`,
    /// `~/Applications` ve `Finder.app`) toplar; `Helper`, `Renderer`, `GPU`, `Plugin`, `WebContent` gibi tüm alt süreçlerin
    /// enerji skorlarını `proc_pidpath` ve `ppid` zinciri üzerinden ana `.app` altında birleştirir; sistem arka plan
    /// daemon'larını (`iconservicesagent`, `launchservicesd`, `Spotlight`, `Bildirim Merkezi`, `cfprefsd` vb.) hariç tutar.
    public static func groupEnergySamples(
        _ samples: [ProcessEnergySample],
        runningApps: [RunningAppMetadata],
        excludedPIDs: Set<Int32> = [],
        minimumEnergyImpact: Double = TopProcessGrouper.defaultMinimumEnergyImpact,
        limit: Int = 5
    ) -> [TopConsumerApp] {
        var sampleByPID: [Int32: ProcessEnergySample] = [:]
        sampleByPID.reserveCapacity(samples.count)
        for s in samples {
            sampleByPID[s.pid] = s
        }

        var appByPID: [Int32: RunningAppMetadata] = [:]
        var appByRootBundle: [String: RunningAppMetadata] = [:]
        var appByLowerName: [String: RunningAppMetadata] = [:]

        for app in runningApps {
            appByPID[app.pid] = app
            let rootBundle = (app.bundlePath ?? app.executablePath).flatMap { extractRootAppBundlePath(from: $0) }
            if let root = rootBundle {
                if let existing = appByRootBundle[root] {
                    if app.bundlePath == root || (app.isRegularApp && !existing.isRegularApp) {
                        appByRootBundle[root] = app
                    }
                } else {
                    appByRootBundle[root] = app
                }

                let bundleStem = ((root as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
                if appByLowerName[bundleStem] == nil || app.bundlePath == root || app.isRegularApp {
                    appByLowerName[bundleStem] = app
                }
            }

            let lowerLoc = app.localizedName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !lowerLoc.isEmpty {
                if let existing = appByLowerName[lowerLoc] {
                    if app.isRegularApp && !existing.isRegularApp {
                        appByLowerName[lowerLoc] = app
                    }
                } else {
                    appByLowerName[lowerLoc] = app
                }
            }
        }

        let safariApp = appByLowerName["safari"]
        var buckets: [String: AppBucket] = [:]

        for sample in samples {
            if sample.pid <= 1 || excludedPIDs.contains(sample.pid) {
                continue
            }
            guard sample.energyScore > 0.0 || sample.preventsSleep else {
                continue
            }

            // 1) Doğrudan `proc_pidpath` üzerinden ana `.app` paketini bul
            var resolvedRootBundle = extractRootAppBundlePath(from: sample.executablePath)
                ?? appByPID[sample.pid]?.bundlePath.flatMap { extractRootAppBundlePath(from: $0) }
                ?? appByPID[sample.pid]?.executablePath.flatMap { extractRootAppBundlePath(from: $0) }

            // 2) Eğer kendi yolu bir sistem framework XPC/helper veya CLI ise `ppid` üst süreç zincirinden ana kullanıcı `.app` paketini bul
            if resolvedRootBundle == nil || !isEligibleUserApp(rootBundle: resolvedRootBundle!, matchedApp: appByRootBundle[resolvedRootBundle!]) {
                var curPPID = sample.ppid
                var hops = 0
                while curPPID > 1 && hops < 12 {
                    if let parentApp = appByPID[curPPID],
                       let root = (parentApp.bundlePath ?? parentApp.executablePath).flatMap({ extractRootAppBundlePath(from: $0) }),
                       isEligibleUserApp(rootBundle: root, matchedApp: appByRootBundle[root] ?? parentApp) {
                        resolvedRootBundle = root
                        break
                    }
                    if let parentSample = sampleByPID[curPPID] {
                        if let root = extractRootAppBundlePath(from: parentSample.executablePath),
                           isEligibleUserApp(rootBundle: root, matchedApp: appByRootBundle[root]) {
                            resolvedRootBundle = root
                            break
                        }
                        curPPID = parentSample.ppid
                    } else {
                        break
                    }
                    hops += 1
                }
            }

            // 3) Safari çalışıyorsa `com.apple.WebKit.*` (`WebContent`, `GPU`, `Networking`) ve `com.apple.Safari.*` XPC süreçlerini Safari'ye bağla
            if (resolvedRootBundle == nil || !isEligibleUserApp(rootBundle: resolvedRootBundle!, matchedApp: appByRootBundle[resolvedRootBundle!])),
               let safariMeta = safariApp,
               safariMeta.isRegularApp,
               let safariRoot = safariMeta.bundlePath.flatMap({ extractRootAppBundlePath(from: $0) }),
               (sample.executablePath.contains("com.apple.WebKit") || sample.executablePath.contains("com.apple.Safari")) {
                resolvedRootBundle = safariRoot
            }

            // 4) "Brave Browser Helper" -> açık "Brave Browser" gibi isim kökü eşleştirmesi (yalnızca düzenli kullanıcı uygulamaları için)
            if resolvedRootBundle == nil, !sample.executablePath.isEmpty {
                let baseName = (sample.executablePath as NSString).lastPathComponent
                let stripped = stripHelperSuffix(from: baseName).lowercased()
                if let matched = appByLowerName[stripped],
                   matched.isRegularApp,
                   let root = matched.bundlePath.flatMap({ extractRootAppBundlePath(from: $0) }) {
                    resolvedRootBundle = root
                }
            }

            // Yalnızca gerçek kullanıcı `.app` paketlerini kabul et; sistem daemon'larını hariç tut
            guard let root = resolvedRootBundle,
                  !isSelfBundle(root) else {
                continue
            }
            let matched = appByRootBundle[root]
            guard isEligibleUserApp(rootBundle: root, matchedApp: matched) else {
                continue
            }

            let title = appDisplayName(forRootBundle: root, matchedApp: matched)
            let candidatePID = matched?.pid ?? sample.pid

            if var existing = buckets[root] {
                existing.baseEnergy += sample.energyScore
                if sample.preventsSleep && existing.baseEnergy > 0.05 {
                    existing.preventsSleep = true
                }
                if let matchedPID = matched?.pid {
                    existing.primaryPID = matchedPID
                } else if existing.primaryPID == nil {
                    existing.primaryPID = sample.pid
                }
                buckets[root] = existing
            } else {
                buckets[root] = AppBucket(
                    name: title,
                    iconPath: root,
                    baseEnergy: sample.energyScore,
                    primaryPID: candidatePID,
                    preventsSleep: sample.preventsSleep && sample.energyScore > 0.05
                )
            }
        }

        // Eşik altındaki boşta uygulamaları ele ve gösterilecek puana göre büyükten küçüğe sırala
        var visible: [TopConsumerApp] = []
        for bucket in buckets.values {
            let rawScore = bucket.totalEnergy
            let roundedScore = (rawScore * 10.0).rounded() / 10.0
            guard rawScore >= minimumEnergyImpact, roundedScore >= minimumEnergyImpact else {
                continue
            }
            visible.append(
                TopConsumerApp(
                    name: bucket.name,
                    energyImpact: roundedScore,
                    activityScore: bucket.baseEnergy,
                    iconPath: bucket.iconPath,
                    pid: bucket.primaryPID,
                    preventsSleep: bucket.preventsSleep
                )
            )
        }

        visible.sort { a, b in
            if a.energyImpact != b.energyImpact {
                return a.energyImpact > b.energyImpact
            }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        return Array(visible.prefix(limit))
    }

    public static func stripHelperSuffix(from raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix(".app") {
            s = String(s.dropLast(4))
        }

        if let range = s.range(of: " Helper", options: [.caseInsensitive]) {
            let tail = s[range.upperBound...]
            if tail.isEmpty || tail.hasPrefix(" ") || tail.hasPrefix("(") || tail.hasPrefix(".") {
                let prefix = String(s[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty {
                    return prefix
                }
            }
        }

        for suffix in [" (Renderer)", " (GPU)", " (Plugin)", " (Networking)", " (Alerts)"] {
            if s.hasSuffix(suffix) {
                let trimmed = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return s
    }

    public static func extractRootAppBundlePath(from rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }

        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        guard let firstAppIdx = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") }) else {
            return nil
        }

        var targetIdx = firstAppIdx

        // Xcode.app/Contents/Developer/Applications/Simulator.app gibi iç uygulamaları koru
        if firstAppIdx + 4 < parts.count,
           parts[firstAppIdx + 1] == "Contents",
           parts[firstAppIdx + 2] == "Developer",
           parts[firstAppIdx + 3] == "Applications",
           let nestedIdx = parts[(firstAppIdx + 4)...].firstIndex(where: { $0.lowercased().hasSuffix(".app") }) {
            targetIdx = nestedIdx
        } else if firstAppIdx + 3 < parts.count,
                  parts[firstAppIdx + 1] == "Contents",
                  parts[firstAppIdx + 2] == "Applications",
                  let nestedIdx = parts[(firstAppIdx + 3)...].firstIndex(where: { $0.lowercased().hasSuffix(".app") }) {
            targetIdx = nestedIdx
        }

        let candidate = "/" + parts[0...targetIdx].joined(separator: "/")

        // Cryptex Safari vb. sistem uygulamalarını /Applications ile birleştir
        let cryptexPrefix = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/"
        if candidate.hasPrefix(cryptexPrefix) {
            let appFile = (candidate as NSString).lastPathComponent
            let directApp = "/Applications/" + appFile
            if FileManager.default.fileExists(atPath: directApp) {
                return directApp
            }
        }

        return candidate
    }

    /// Yalnızca gerçek kullanıcı uygulamalarını (`Dock`/menü düzenli uygulamaları, `/Applications`, `/System/Applications`,
    /// `~/Applications` ve `Finder.app`) kabul eder; `/System/Library/CoreServices` altındaki `NotificationCenter`,
    /// `ControlCenter`, `Spotlight`, `Dock`, `SystemUIServer` vb. sistem arka plan servislerini reddeder.
    public static func isEligibleUserApp(rootBundle: String, matchedApp: RunningAppMetadata?) -> Bool {
        let lower = rootBundle.lowercased()
        if lower.hasSuffix("/finder.app") {
            return true
        }
        // CoreServices / PrivateFrameworks / Frameworks altındaki sistem yardımcı .app paketlerini reddet
        if lower.hasPrefix("/system/library/") || lower.hasPrefix("/library/apple/") {
            return false
        }
        if matchedApp?.isRegularApp == true {
            return true
        }
        if rootBundle.hasPrefix("/Applications/") {
            return true
        }
        if rootBundle.hasPrefix("/System/Applications/") {
            return true
        }
        if rootBundle.hasPrefix("/System/Volumes/Preboot/Cryptexes/App/System/Applications/") {
            return true
        }
        if rootBundle.hasPrefix("/Users/") && rootBundle.contains("/Applications/") {
            return true
        }
        return false
    }

    private static func appDisplayName(forRootBundle root: String, matchedApp: RunningAppMetadata?) -> String {
        if root.lowercased().hasSuffix("/finder.app") {
            return "Finder"
        }
        let fallbackStem = stripHelperSuffix(from: ((root as NSString).lastPathComponent as NSString).deletingPathExtension)
        if let loc = matchedApp?.localizedName.trimmingCharacters(in: .whitespacesAndNewlines),
           !loc.isEmpty,
           !loc.localizedCaseInsensitiveContains(" Helper") {
            return loc
        }
        let plistPath = (root as NSString).appendingPathComponent("Contents/Info.plist")
        if let info = NSDictionary(contentsOfFile: plistPath) {
            if let disp = (info["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !disp.isEmpty {
                return disp
            }
            if let name = (info["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                return name
            }
        }
        return fallbackStem
    }

    private static func isSelfBundle(_ rootBundle: String) -> Bool {
        let name = (rootBundle as NSString).lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
        return name == "pilgeç.app" || name == "pilgec.app"
    }
}
