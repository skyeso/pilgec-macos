import Foundation
import PilgecCore

/// Aynı aralıkta gözlenen tüm süreçler ve varsa CPU + GPU (+ ANE) gücü.
struct TopAppsSample {
    let apps: [TopConsumerApp]
    let totalImpact: Double
    let computeWatts: Double?

    init(processes: [ProcessEnergySample], runningApps: [RunningAppMetadata], selfPID: Int32,
         missingCPUImpact: Double, computeWatts: Double?) {
        // Filtre, ilk beş sınırı ve uygulama birleştirmesinden önce sistem ve Pilgeç dahil.
        totalImpact = processes.reduce(max(0, missingCPUImpact)) { $0 + max(0, $1.energyScore) }
        self.computeWatts = computeWatts
        apps = TopProcessGrouper.groupEnergySamples(
            processes, runningApps: runningApps, excludedPIDs: [selfPID],
            minimumEnergyImpact: 0.05, limit: .max
        )
    }
}

struct AppPowerEstimates {
    struct Row {
        let app: TopConsumerApp
        let smoothedImpact: Double
        var watts: Double

        func value(for metric: TopAppsMetric) -> Double {
            metric == .estimatedWatts ? watts : (smoothedImpact * 10).rounded() / 10
        }

        func text(for metric: TopAppsMetric) -> String {
            if metric == .energyImpact { return String(format: "%.1f", value(for: metric)) }
            return watts < 0.1 ? "<0.1 W" : String(format: "~%.1f W", watts)
        }
    }

    private var rows: [String: Row] = [:]
    private var previousPool: Double?
    private var computeWatts: Double?

    static func distributableWatts(systemWatts: Double, computeWatts: Double?) -> Double {
        guard systemWatts.isFinite, systemWatts > 0 else { return 0 }
        if let watts = computeWatts, watts.isFinite, watts >= 0, watts <= systemWatts {
            // Farklı örnekleme anları ve beş satırın ondalık yuvarlaması için pay bırak.
            return min(watts, max(0, systemWatts - 0.5))
        }
        // Paket ölçümü yoksa ekran, boşta tüketim ve çevre birimleri için
        // en az 3 W, yüksek yükte ise sistem gücünün en az dörtte birini ayır.
        return max(0, systemWatts - max(3, systemWatts * 0.25))
    }

    // Güç örneği süreç listesinden daha sık yenilenir. Düşüşleri hemen sınırla,
    // artışları ise yeni süreç ölçümüne kadar eski paylara dağıtma.
    private func scale(for pool: Double) -> Double {
        guard let previousPool, previousPool > 0 else { return 0 }
        return min(1, pool / previousPool)
    }

    mutating func update(_ sample: TopAppsSample, systemWatts: Double) {
        computeWatts = sample.computeWatts
        let pool = Self.distributableWatts(systemWatts: systemWatts, computeWatts: computeWatts)
        let hasActivity = sample.totalImpact.isFinite && sample.totalImpact > 0
        let carry = hasActivity ? scale(for: pool) : 0
        let alpha = previousPool == nil ? 1.0 : 0.55
        let current = Dictionary(uniqueKeysWithValues: sample.apps.map { ($0.iconPath, $0) })
        var next: [String: Row] = [:]
        for key in Set(rows.keys).union(current.keys) {
            let old = rows[key]
            let app = current[key]
            let impact = alpha * (app?.energyImpact ?? 0) + (1 - alpha) * (old?.smoothedImpact ?? 0)
            guard impact >= 0.25, let meta = app ?? old?.app else { continue }
            let share = hasActivity ? (app?.activityScore ?? 0) / sample.totalImpact : 0
            let watts = alpha * pool * share + (1 - alpha) * carry * (old?.watts ?? 0)
            // Eski örneğin uyku engelini sonraki aralığa taşıma.
            let info = app ?? TopConsumerApp(name: meta.name, energyImpact: 0, iconPath: key, pid: meta.pid)
            next[key] = Row(app: info, smoothedImpact: impact, watts: watts)
        }
        rows = next
        previousPool = pool
    }

    func visibleApps(systemWatts: Double, metric: TopAppsMetric) -> [Row] {
        let pool = Self.distributableWatts(systemWatts: systemWatts, computeWatts: computeWatts)
        let factor = scale(for: pool)
        var visible = rows.values.filter { $0.smoothedImpact >= TopProcessGrouper.defaultMinimumEnergyImpact }
        for i in visible.indices { visible[i].watts *= factor }
        visible.sort {
            let a = $0.value(for: metric), b = $1.value(for: metric)
            if a != b { return a > b }
            return $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending
        }
        return Array(visible.prefix(5))
    }
}
