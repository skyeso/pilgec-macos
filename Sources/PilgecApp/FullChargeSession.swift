import PilgecCore

/// Şarj akışı ve geçici hedef ayrı tutulur. Sınır civarındaki akım, tek başına
/// geçici tam şarjı etkinleştirmez.
struct FullChargeSession {
    typealias Reading = SystemChargeLimit.Reading

    enum Row: Equatable {
        case hidden, start, pending, settings, active, restoreSettings
    }

    enum Operation: Equatable {
        case start(Int)
        case restore

        var expectedLimit: Int {
            switch self {
            case .start(let limit): return limit
            case .restore: return 100
            }
        }

        func confirmed(by reading: Reading) -> Bool {
            switch self {
            case .start: return reading.mode == .temporary
            case .restore: return reading.mode == .limited
            }
        }
    }

    private(set) var reading = Reading()
    private(set) var pending: Operation?
    private var previousLimit: Int?
    private var failed = false

    mutating func observe(_ value: Reading) {
        if reading != value { failed = false }
        reading = value
        if value.mode == .limited || value.mode == .settings { previousLimit = nil }
    }

    func row(for snapshot: BatterySnapshot) -> Row {
        guard snapshot.isInstalled, snapshot.externalConnected else { return .hidden }
        if pending != nil { return .pending }
        if reading.mode == .temporary { return failed ? .restoreSettings : .active }
        guard let limit = reading.limit, (80..<100).contains(limit),
              reading.mode != .cached, snapshot.percentage < 100 else { return .hidden }
        return failed || reading.mode == .settings ? .settings : .start
    }

    mutating func begin(for snapshot: BatterySnapshot) -> Operation? {
        switch row(for: snapshot) {
        case .start:
            guard let limit = reading.limit else { return nil }
            pending = .start(limit)
        case .active: pending = .restore
        default: return nil
        }
        return pending
    }

    // Yalnızca bu oturumda başlatılan ve hâlâ geçerli olan istisnayı sonlandır.
    // Başka bir uygulamadan veya macOS menüsünden başlatılan işlemlere dokunma.
    mutating func finishIfNeeded(for snapshot: BatterySnapshot) -> Operation? {
        guard previousLimit != nil, pending == nil, reading.mode == .temporary, snapshot.isInstalled,
              !snapshot.externalConnected || snapshot.percentage >= 100 else { return nil }
        pending = .restore
        return pending
    }

    @discardableResult
    mutating func complete(accepted: Bool, with value: Reading) -> Bool {
        guard let operation = pending else { return false }
        let original = previousLimit
        pending = nil
        observe(value)
        failed = !operation.confirmed(by: value)
        switch operation {
        case .start(let limit):
            // Başka bir istemcinin eşzamanlı isteğini sahiplenme.
            previousLimit = accepted && !failed ? limit : nil
        case .restore:
            if let original, value.limit != original { failed = true }
            previousLimit = nil
        }
        return !failed
    }
}
