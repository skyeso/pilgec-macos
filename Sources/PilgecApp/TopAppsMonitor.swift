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
    private var computePower: ComputePowerReader?
    private var previousHostCPU: HostCPU?
    private var previousMachTime: UInt64 = 0

    var onUpdate: ((TopAppsSample) -> Void)?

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
            self.computePower = nil
            self.previousHostCPU = nil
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
                guard self.isActive, self.generation == expectedGeneration else { return }
                self.isSamplingInFlight = false
                if let topApps { self.onUpdate?(topApps) }
            }
        }
    }

    private func captureBaselineOnQueue() {
        previousUsageByPID.removeAll(keepingCapacity: true)
        let pids = Self.listAllPIDs()
        computePower = ComputePowerReader()
        previousHostCPU = HostCPU()
        let nowMach = mach_absolute_time()

        for pid in pids where pid > 0 {
            if let snap = Self.readRUsageV4(pid: pid) {
                previousUsageByPID[pid] = snap
            }
        }
        previousMachTime = nowMach
    }

    private func sampleEnergyDeltaOnQueue(
        runningApps: [RunningAppMetadata],
        selfPID: Int32
    ) -> TopAppsSample? {
        let pids = Self.listAllPIDs()
        let nowMach = mach_absolute_time()
        let prevMach = previousMachTime
        let elapsedMach = nowMach > prevMach ? (nowMach - prevMach) : 0
        let elapsedSeconds = Double(elapsedMach) * Self.ticksToSeconds

        let hostCPU = HostCPU()
        let hostImpact = previousHostCPU.flatMap { hostCPU?.impact(since: $0) } ?? 0
        previousHostCPU = hostCPU
        let computeWatts = computePower?.sample(elapsedSeconds: elapsedSeconds)
        var observedCPUSeconds = 0.0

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
                observedCPUSeconds += cpuDeltaSeconds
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

        guard elapsedSeconds > 0.05 else { return nil }
        let observedImpact = 100 * observedCPUSeconds / elapsedSeconds
        return TopAppsSample(
            processes: samples, runningApps: runningApps, selfPID: selfPID,
            missingCPUImpact: max(0, hostImpact - observedImpact), computeWatts: computeWatts
        )
    }

    /// Bazı sistem süreçlerinde rusage izni yoktur. Yalnızca eksik CPU payını
    /// eklemek için tüm çekirdeklerdeki etkin süreyi aynı ölçeğe çevir.
    private struct HostCPU {
        let user, system, idle, nice: UInt32

        init?() {
            var load = host_cpu_load_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: load) / MemoryLayout<integer_t>.size)
            let host = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, host) }
            let result = withUnsafeMutablePointer(to: &load) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
                }
            }
            guard result == KERN_SUCCESS else { return nil }
            (user, system, idle, nice) = load.cpu_ticks
        }

        func impact(since previous: HostCPU) -> Double? {
            let busy = Double(user &- previous.user) + Double(system &- previous.system) + Double(nice &- previous.nice)
            let total = busy + Double(idle &- previous.idle)
            guard total > 0 else { return nil }
            return 100 * Double(ProcessInfo.processInfo.activeProcessorCount) * busy / total
        }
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
