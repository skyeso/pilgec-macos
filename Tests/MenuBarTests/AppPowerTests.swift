import Foundation
import PilgecCore
import Testing
@testable import Pilgec

@Suite("En Çok Tüketenler")
struct AppPowerTests {
    private func sample(_ scores: [Double], systemImpact: Double = 0, missingCPU: Double = 0,
                        compute: Double? = nil, assertion: Bool = false) -> TopAppsSample {
        var apps: [RunningAppMetadata] = []
        var processes: [ProcessEnergySample] = []
        for (index, score) in scores.enumerated() {
            let pid = Int32(10 + index)
            let name = "App\(index)"
            let path = "/tmp/\(name).app"
            apps.append(RunningAppMetadata(pid: pid, bundlePath: path, localizedName: name, isRegularApp: true))
            processes.append(ProcessEnergySample(pid: pid, ppid: 1, energyScore: score,
                                                 preventsSleep: assertion && index == 0,
                                                 executablePath: path + "/Contents/MacOS/" + name))
        }
        processes.append(ProcessEnergySample(pid: 2, ppid: 1, energyScore: systemImpact, executablePath: "/usr/libexec/daemon"))
        return TopAppsSample(processes: processes, runningApps: apps, selfPID: 3,
                             missingCPUImpact: missingCPU, computeWatts: compute)
    }

    @Test("Sistem, arka plan ve izin verilmeyen süreçler de paydaya girer")
    func allProcesses() throws {
        var estimates = AppPowerEstimates()
        let input = sample([25], systemImpact: 55, missingCPU: 20, compute: 4, assertion: true)
        #expect(input.totalImpact == 100)
        estimates.update(input, systemWatts: 9.9)
        let row = try #require(estimates.visibleApps(systemWatts: 9.9, metric: .estimatedWatts).first)
        #expect(row.watts == 1)
        #expect(row.text(for: .energyImpact) == "26.5")
        #expect(row.text(for: .estimatedWatts) == "~1.0 W")
    }

    @Test("Tek uygulama sistem gücünün tamamını alamaz")
    func fallback() throws {
        var estimates = AppPowerEstimates()
        estimates.update(sample([50]), systemWatts: 9.9)
        let row = try #require(estimates.visibleApps(systemWatts: 9.9, metric: .estimatedWatts).first)
        #expect(abs(row.watts - 6.9) < 0.0001)
        #expect(AppPowerEstimates.distributableWatts(systemWatts: 40, computeWatts: nil) == 30)
        #expect(AppPowerEstimates.distributableWatts(systemWatts: 10, computeWatts: 3.4) == 3.4)
    }

    @Test("Görünmeyen uygulamalar, alt süreçler ve Pilgeç yalnızca birer kez sayılır")
    func grouping() throws {
        var estimates = AppPowerEstimates()
        let app = RunningAppMetadata(pid: 20, bundlePath: "/tmp/Editor.app", localizedName: "Editor", isRegularApp: true)
        let processes = [
            ProcessEnergySample(pid: 20, ppid: 1, energyScore: 10, executablePath: "/tmp/Editor.app/Contents/MacOS/Editor"),
            ProcessEnergySample(pid: 21, ppid: 20, energyScore: 15, executablePath: "/tmp/worker"),
            ProcessEnergySample(pid: 22, ppid: 1, energyScore: 75, executablePath: "/tmp/Editor.app/Contents/MacOS/Test")
        ]
        estimates.update(TopAppsSample(processes: processes, runningApps: [app], selfPID: 22,
                                       missingCPUImpact: 0, computeWatts: nil), systemWatts: 11)
        let rows = estimates.visibleApps(systemWatts: 11, metric: .estimatedWatts)
        #expect(rows.count == 1)
        #expect(rows.first?.watts == 2)

        estimates = AppPowerEstimates()
        estimates.update(sample([10, 10, 10, 10, 10, 10], systemImpact: 40, compute: 5), systemWatts: 10)
        let top = estimates.visibleApps(systemWatts: 10, metric: .estimatedWatts)
        #expect(top.count == 5)
        #expect(top.reduce(0) { $0 + $1.watts } == 2.5)
    }

    @Test("EMA sıçramayı yumuşatır, daha düşük sistem ölçümü anında uygulanır")
    func smoothing() throws {
        var estimates = AppPowerEstimates()
        estimates.update(sample([20], compute: 1), systemWatts: 15)
        estimates.update(sample([20], compute: 9), systemWatts: 15)
        let watts = try #require(estimates.visibleApps(systemWatts: 15, metric: .estimatedWatts).first?.watts)
        #expect(watts > 1 && watts < 9)
        let afterDrop = try #require(estimates.visibleApps(systemWatts: 3.5, metric: .estimatedWatts).first)
        #expect(afterDrop.watts <= 0.5)
        estimates.update(sample([20], compute: 0.2), systemWatts: 5)
        let afterSample = try #require(estimates.visibleApps(systemWatts: 5, metric: .estimatedWatts).first)
        #expect(afterSample.watts <= 0.2)
        estimates.update(sample([]), systemWatts: 5)
        #expect(estimates.visibleApps(systemWatts: 5, metric: .estimatedWatts).allSatisfy { $0.watts == 0 })
    }

    @Test("Sıfır, boşta, eksik ve tutarsız ölçümlerde toplam sistem gücünü aşmaz")
    func bounds() {
        var estimates = AppPowerEstimates()
        estimates.update(sample([]), systemWatts: 0)
        #expect(estimates.visibleApps(systemWatts: 0, metric: .estimatedWatts).isEmpty)
        for system in [40.0, 9.9, 3.0, 0.0, 0.05, 1.5, 30, 3.1, -1, .nan, .infinity] {
            for compute: Double? in [nil, 0, 0.01, 2, 25.9, 200, -1, .nan, .infinity, system] {
                estimates.update(sample([10, 20, 30, 40, 50, 60], compute: compute), systemWatts: system)
                let rows = estimates.visibleApps(systemWatts: system, metric: .estimatedWatts)
                let cap = system.isFinite ? max(0, system) : 0
                #expect(rows.allSatisfy { $0.watts.isFinite && $0.watts >= 0 && $0.watts <= cap })
                let total = rows.reduce(0) { $0 + $1.watts }
                #expect(cap > 0 ? total < cap : total == 0)
                let rounded = rows.reduce(0) { $0 + ($1.watts * 10).rounded() / 10 }
                #expect(rounded <= cap)
            }
        }
        #expect(AppPowerEstimates.distributableWatts(systemWatts: 2.9, computeWatts: nil) == 0)
    }

    @Test("Ondalık Watt, çok küçük tüketim ve göstergeye göre sıralama")
    func formatting() {
        var estimates = AppPowerEstimates()
        estimates.update(sample([2, 3, 34], systemImpact: 61, compute: 10, assertion: true), systemWatts: 15)
        let rows = estimates.visibleApps(systemWatts: 15, metric: .estimatedWatts)
        #expect(rows.map { $0.text(for: .estimatedWatts) } == ["~3.4 W", "~0.3 W", "~0.2 W"])
        #expect(estimates.visibleApps(systemWatts: 15, metric: .energyImpact).map(\.app.name) == ["App2", "App0", "App1"])
        #expect(estimates.visibleApps(systemWatts: 3.1, metric: .estimatedWatts).first?.text(for: .estimatedWatts) == "<0.1 W")
        estimates = AppPowerEstimates()
        estimates.update(sample([10, 9.9], systemImpact: 80.1, compute: 1), systemWatts: 8)
        let small = estimates.visibleApps(systemWatts: 8, metric: .estimatedWatts)
        #expect(small.map { $0.text(for: .estimatedWatts) } == ["~0.1 W", "<0.1 W"])
    }

    @Test("Watt varsayılandır ve eski gösterge seçimi saklanır")
    func settings() throws {
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.topAppsMetric == .estimatedWatts)
        settings.setTopAppsMetric(.energyImpact)
        #expect(AppSettings(defaults: defaults).topAppsMetric == .energyImpact)
        settings.setTopAppsMetric(.estimatedWatts)
        #expect(AppSettings(defaults: defaults).topAppsMetric == .estimatedWatts)
    }

    @Test("IOReport birimleri dönüşür, GPU tek başına veya durmuş CPU ile paket sayılmaz")
    func computeChannels() {
        var energy = ComputePowerReader.Energy()
        energy.add(name: "GPU Energy", unit: "nJ", delta: 1_000_000_000)
        #expect(energy.watts(elapsedSeconds: 2) == nil)
        energy.add(name: "CPU Energy", unit: "mJ", delta: 0)
        #expect(energy.watts(elapsedSeconds: 2) == nil)
        energy.add(name: "CPU Energy", unit: "mJ", delta: 4_000)
        energy.add(name: "DIE_0_CPU Energy", unit: "mJ", delta: 4_000)
        energy.add(name: "ANE0", unit: "uJ", delta: 1_000_000)
        energy.add(name: "DRAM0", unit: "J", delta: 9)
        #expect(energy.watts(elapsedSeconds: 2) == 3)
        #expect(energy.watts(elapsedSeconds: 0) == nil)
        var dual = ComputePowerReader.Energy()
        dual.add(name: "DIE_0_CPU Energy", unit: "mJ", delta: 2_000)
        dual.add(name: "DIE_1_CPU Energy", unit: "mJ", delta: 1_000)
        dual.add(name: "GPU Energy", unit: "nJ", delta: 0)
        #expect(dual.watts(elapsedSeconds: 1) == 3)
    }
}
