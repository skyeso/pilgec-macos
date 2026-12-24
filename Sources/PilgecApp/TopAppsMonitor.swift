import AppKit
import Darwin
import Foundation
import IOKit.pwr_mgt
import PilgecCore

/// SADECE popover açıkken arka plan kuyruğunda çalışan, popover kapandığı anda tamamen duran (%0 boşta CPU)
/// native `proc_pid_rusage(RUSAGE_INFO_V4)` + `proc_pidpath` + `IOPMCopyAssertionsByProcess` Enerji Etkisi ölçümcüsü.
final class TopAppsMonitor {
    private static let initialDeltaDelaySeconds: Double = 0.8
    private static let repeatIntervalSeconds: Double = 2.0
    private static let minimumVisibleEnergyImpact: Double = TopProcessGrouper.defaultMinimumEnergyImpact
    private static let emaNewWeight: Double = 0.55
    private static let emaPrevWeight: Double = 0.45

    private static let ticksToSeconds: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let numer = Double(max(1, info.numer))
        let denom = Double(max(1, info.denom))
        return (numer / denom) / 1_000_000_000.0
    }()

    private struct ProcessIdentity: Hashable {
        let pid: Int32
        let startAbstime: UInt64
    }

    private struct RUsageSnapshot {
        let startAbstime: UInt64
        let cpuTicks: UInt64
        let pkgIdleWakeups: UInt64
        let interruptWakeups: UInt64
        let diskBytes: UInt64
    }

    private let samplerQueue = DispatchQueue(label: "com.eso.pilgec.topapps.energy", qos: .utility)

    private var timer: DispatchSourceTimer?
    private var isActive = false
    private var generation: UInt64 = 0
    private var isSamplingInFlight = false

    // Yalnızca `samplerQueue` üzerinde tutulan ve panel kapandığında tamamen silinen durumlar
    private var previousUsageByPID: [Int32: RUsageSnapshot] = [:]
    private var pathCache: [ProcessIdentity: String] = [:]
    private var smoothedEnergyByBundle: [String: Double] = [:]
    private var lastAppMetaByBundle: [String: TopConsumerApp] = [:]
    private var hasCompletedFirstDelta = false
    private var previousMachTime: UInt64 = 0

    var onUpdate: (([TopConsumerApp]) -> Void)?

    deinit {
        stop()
    }

    func start() {
        guard !isActive else { return }
        isActive = true
        generation &+= 1
        let activeGen = generation

        // T=0: İlk referans (baseline) rusage okumasını hemen arka planda al
        samplerQueue.async { [weak self] in
            self?.captureBaselineOnQueue()
        }

        // T=0.8 sn'de ilk kararlı Enerji Etkisi sonucunu göster, ardından her 2.0 sn'de bir yenile
        let t = DispatchSource.makeTimerSource(flags: [], queue: .main)
        t.schedule(
            deadline: .now() + Self.initialDeltaDelaySeconds,
            repeating: Self.repeatIntervalSeconds,
            leeway: .milliseconds(150)
        )
        t.setEventHandler { [weak self] in
            guard let self = self, self.isActive else { return }
            self.triggerDeltaSample(expectedGeneration: activeGen)
        }
        t.resume()
        timer = t
    }

    func stop() {
        isActive = false
        generation &+= 1
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
        isSamplingInFlight = false

        samplerQueue.async { [weak self] in
            guard let self = self else { return }
            self.previousUsageByPID.removeAll()
            self.pathCache.removeAll()
            self.smoothedEnergyByBundle.removeAll()
            self.lastAppMetaByBundle.removeAll()
            self.hasCompletedFirstDelta = false
            self.previousMachTime = 0
        }
    }

    private func triggerDeltaSample(expectedGeneration: UInt64) {
        guard isActive, !isSamplingInFlight else { return }
        isSamplingInFlight = true

        let runningApps: [RunningAppMetadata] = NSWorkspace.shared.runningApplications.compactMap { app in
            let pid = app.processIdentifier
            guard pid > 0 else { return nil }
            let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
            return RunningAppMetadata(
                pid: pid,
                bundlePath: app.bundleURL?.path,
                executablePath: app.executableURL?.path,
                localizedName: name,
                isRegularApp: app.activationPolicy == .regular
            )
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier

        samplerQueue.async { [weak self] in
            guard let self = self else { return }
            let topApps = self.sampleEnergyDeltaOnQueue(runningApps: runningApps, selfPID: selfPID)

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.isSamplingInFlight = false
                guard self.isActive, self.generation == expectedGeneration else { return }
                self.onUpdate?(topApps)
            }
        }
    }

    private func captureBaselineOnQueue() {
        previousUsageByPID.removeAll(keepingCapacity: true)
        let pids = Self.listAllPIDs()
        let nowMach = mach_absolute_time()

        for pid in pids where pid > 1 {
            if let snap = Self.readRUsageV4(pid: pid) {
                previousUsageByPID[pid] = snap
            }
        }
        previousMachTime = nowMach
    }

    private func sampleEnergyDeltaOnQueue(
        runningApps: [RunningAppMetadata],
        selfPID: Int32
    ) -> [TopConsumerApp] {
        let pids = Self.listAllPIDs()
        let nowMach = mach_absolute_time()
        let prevMach = previousMachTime
        let elapsedMach = nowMach > prevMach ? (nowMach - prevMach) : 0
        let elapsedSeconds = Double(elapsedMach) * Self.ticksToSeconds

        let sleepPreventingPIDs = Self.querySleepPreventingPIDs()

        var nextUsageByPID: [Int32: RUsageSnapshot] = [:]
        nextUsageByPID.reserveCapacity(pids.count)
        var activeIdentities = Set<ProcessIdentity>()
        activeIdentities.reserveCapacity(pids.count)

        var samples: [ProcessEnergySample] = []
        samples.reserveCapacity(pids.count)

        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)

        for pid in pids where pid > 0 {
            var bsd = proc_bsdinfo()
            let hasBSD = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize
            let ppid: Int32 = hasBSD ? Int32(bitPattern: bsd.pbi_ppid) : 0

            if let cur = Self.readRUsageV4(pid: pid) {
                nextUsageByPID[pid] = cur
                let identity = ProcessIdentity(pid: pid, startAbstime: cur.startAbstime)
                activeIdentities.insert(identity)

                var deltaCPUTicks: UInt64 = 0
                var deltaWakeups: UInt64 = 0
                var deltaDiskBytes: UInt64 = 0

                if elapsedSeconds > 0.05 {
                    if let prev = previousUsageByPID[pid], prev.startAbstime == cur.startAbstime {
                        if cur.cpuTicks >= prev.cpuTicks {
                            deltaCPUTicks = cur.cpuTicks - prev.cpuTicks
                        }
                        if cur.pkgIdleWakeups > 0 || prev.pkgIdleWakeups > 0 {
                            if cur.pkgIdleWakeups >= prev.pkgIdleWakeups {
                                deltaWakeups = cur.pkgIdleWakeups - prev.pkgIdleWakeups
                            }
                        } else if cur.interruptWakeups >= prev.interruptWakeups {
                            deltaWakeups = cur.interruptWakeups - prev.interruptWakeups
                        }
                        if cur.diskBytes >= prev.diskBytes {
                            deltaDiskBytes = cur.diskBytes - prev.diskBytes
                        }
                    } else if prevMach > 0 && cur.startAbstime >= prevMach {
                        // İki ölçüm arasında yeni başlatılan kısa ömürlü alt süreç
                        deltaCPUTicks = cur.cpuTicks
                        deltaWakeups = cur.pkgIdleWakeups > 0 ? cur.pkgIdleWakeups : cur.interruptWakeups
                        deltaDiskBytes = cur.diskBytes
                    }
                }

                let cpuDeltaSeconds = Double(deltaCPUTicks) * Self.ticksToSeconds
                let score = TopProcessGrouper.computeProcessEnergyScore(
                    cpuDeltaSeconds: cpuDeltaSeconds,
                    deltaWakeups: deltaWakeups,
                    deltaDiskBytes: deltaDiskBytes,
                    elapsedSeconds: elapsedSeconds
                )
                let holdsAssertion = sleepPreventingPIDs.contains(pid)
                let execPath = resolvedExecutablePath(for: identity)

                samples.append(
                    ProcessEnergySample(
                        pid: pid,
                        ppid: ppid,
                        energyScore: score,
                        preventsSleep: holdsAssertion,
                        executablePath: execPath
                    )
                )
            } else if hasBSD {
                // Üst süreç (`ppid`) zincirinin kopmaması için rusage izni olmayan ara süreçlerin yolunu koru
                let fallbackStart = (bsd.pbi_start_tvsec &* 1_000_000) &+ bsd.pbi_start_tvusec
                let identity = ProcessIdentity(pid: pid, startAbstime: fallbackStart)
                activeIdentities.insert(identity)
                let execPath = resolvedExecutablePath(for: identity)
                samples.append(
                    ProcessEnergySample(
                        pid: pid,
                        ppid: ppid,
                        energyScore: 0.0,
                        preventsSleep: false,
                        executablePath: execPath
                    )
                )
            }
        }

        previousUsageByPID = nextUsageByPID
        previousMachTime = nowMach

        if pathCache.count > activeIdentities.count + 64 {
            pathCache = pathCache.filter { activeIdentities.contains($0.key) }
        }

        guard elapsedSeconds > 0.05 else {
            return []
        }

        // EMA yumuşatma öncesi tüm aktif kullanıcı .app paketlerinin ham skorlarını al
        let rawAppScores = TopProcessGrouper.groupEnergySamples(
            samples,
            runningApps: runningApps,
            excludedPIDs: [selfPID],
            minimumEnergyImpact: 0.05,
            limit: 64
        )

        return applyEMASmoothingAndSort(rawAppScores)
    }

    private func applyEMASmoothingAndSort(_ currentApps: [TopConsumerApp]) -> [TopConsumerApp] {
        var currentByBundle: [String: TopConsumerApp] = [:]
        currentByBundle.reserveCapacity(currentApps.count)
        for app in currentApps {
            let key = app.iconPath.isEmpty ? app.name : app.iconPath
            currentByBundle[key] = app
            lastAppMetaByBundle[key] = app
        }

        if !hasCompletedFirstDelta {
            hasCompletedFirstDelta = true
            smoothedEnergyByBundle.removeAll(keepingCapacity: true)
            for (key, app) in currentByBundle {
                smoothedEnergyByBundle[key] = app.energyImpact
            }
        } else {
            let allKeys = Set(smoothedEnergyByBundle.keys).union(currentByBundle.keys)
            var nextSmoothed: [String: Double] = [:]
            nextSmoothed.reserveCapacity(allKeys.count)

            for key in allKeys {
                let curVal = currentByBundle[key]?.energyImpact ?? 0.0
                let prevVal = smoothedEnergyByBundle[key] ?? 0.0
                let blended = (Self.emaNewWeight * curVal) + (Self.emaPrevWeight * prevVal)
                if blended >= 0.25 {
                    nextSmoothed[key] = blended
                } else {
                    lastAppMetaByBundle.removeValue(forKey: key)
                }
            }
            smoothedEnergyByBundle = nextSmoothed
        }

        var visible: [TopConsumerApp] = []
        for (key, smoothedVal) in smoothedEnergyByBundle {
            let roundedScore = (smoothedVal * 10.0).rounded() / 10.0
            guard smoothedVal >= Self.minimumVisibleEnergyImpact,
                  roundedScore >= Self.minimumVisibleEnergyImpact,
                  let meta = lastAppMetaByBundle[key] else {
                continue
            }
            let currentlyPreventsSleep = currentByBundle[key]?.preventsSleep ?? false
            visible.append(
                TopConsumerApp(
                    name: meta.name,
                    energyImpact: roundedScore,
                    iconPath: meta.iconPath,
                    pid: meta.pid,
                    preventsSleep: currentlyPreventsSleep
                )
            )
        }

        // Her zaman gösterilen nihai Enerji Etkisi skoruna göre büyükten küçüğe sırala
        visible.sort { a, b in
            if a.energyImpact != b.energyImpact {
                return a.energyImpact > b.energyImpact
            }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        return Array(visible.prefix(5))
    }

    private static func readRUsageV4(pid: Int32) -> RUsageSnapshot? {
        var usage = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &usage) { usagePtr in
            usagePtr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { reboundPtr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, reboundPtr)
            }
        }
        guard rc == 0 else { return nil }
        return RUsageSnapshot(
            startAbstime: usage.ri_proc_start_abstime,
            cpuTicks: usage.ri_user_time &+ usage.ri_system_time,
            pkgIdleWakeups: usage.ri_pkg_idle_wkups,
            interruptWakeups: usage.ri_interrupt_wkups,
            diskBytes: usage.ri_diskio_bytesread &+ usage.ri_diskio_byteswritten
        )
    }

    private static func querySleepPreventingPIDs() -> Set<Int32> {
        var unmanagedDict: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanagedDict) == kIOReturnSuccess,
              let cfDict = unmanagedDict?.takeRetainedValue() else {
            return []
        }

        let sleepTypes: Set<String> = [
            "PreventUserIdleSystemSleep",
            "PreventUserIdleDisplaySleep",
            "NoIdleSleepAssertion",
            "NoDisplaySleepAssertion",
            "PreventSystemSleep"
        ]

        var result = Set<Int32>()
        let nsDict = cfDict as NSDictionary
        for (rawKey, rawValue) in nsDict {
            guard let pidNum = rawKey as? NSNumber else { continue }
            let pid = pidNum.int32Value
            guard pid > 1, let assertions = rawValue as? [[String: Any]] else { continue }
            for item in assertions {
                guard let type = item[kIOPMAssertionTypeKey as String] as? String,
                      sleepTypes.contains(type) else {
                    continue
                }
                let level = (item[kIOPMAssertionLevelKey as String] as? NSNumber)?.intValue ?? Int(kIOPMAssertionLevelOn)
                if level != Int(kIOPMAssertionLevelOff) {
                    result.insert(pid)
                    break
                }
            }
        }
        return result
    }

    private func resolvedExecutablePath(for identity: ProcessIdentity) -> String {
        if let cached = pathCache[identity] {
            return cached
        }
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = buffer.withUnsafeMutableBytes { rawBuf -> Int32 in
            guard let base = rawBuf.baseAddress else { return 0 }
            return proc_pidpath(identity.pid, base, UInt32(rawBuf.count))
        }
        let path = len > 0 ? String(decoding: buffer.prefix(Int(len)), as: UTF8.self) : ""
        pathCache[identity] = path
        return path
    }

    private static func listAllPIDs() -> [Int32] {
        let estimatedCount = max(512, Int(proc_listallpids(nil, 0)) + 64)
        var pids = [Int32](repeating: 0, count: estimatedCount)
        let actualCount = pids.withUnsafeMutableBytes { rawBuf -> Int32 in
            guard let base = rawBuf.baseAddress else { return 0 }
            return proc_listallpids(base, Int32(rawBuf.count))
        }
        guard actualCount > 0 else { return [] }
        return Array(pids.prefix(Int(actualCount)))
    }
}
