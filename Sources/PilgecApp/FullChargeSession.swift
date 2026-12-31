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
        case select(Int)

        func confirmed(by reading: Reading, restoring original: Int?) -> Bool {
            switch self {
            case .start: return reading.mode == .temporary && reading.limit == 100
            case .restore: return original.map { reading.matches($0) } ?? false
            case .select(let target): return reading.matches(target)
            }
        }
    }

    private(set) var reading = Reading()
    private(set) var pending: Operation?
    private var previousLimit: Int?
    private var failed = false

    var displayedLimit: Int? {
        if case .select(let target) = pending { return target }
        return reading.limit
    }

    mutating func observe(_ value: Reading) {
        if reading != value { failed = false }
        reading = value
        if value.verified { previousLimit = value.restoreLimit }
    }

    func row(for snapshot: BatterySnapshot) -> Row {
        guard snapshot.isInstalled, snapshot.externalConnected else { return .hidden }
        if let pending {
            if case .select = pending, reading.mode != .temporary,
               reading.mode != .limited || snapshot.percentage >= 100 { return .hidden }
            return .pending
        }
        if reading.mode == .temporary { return failed || previousLimit == nil ? .restoreSettings : .active }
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

    mutating func select(_ limit: Int) -> Operation? {
        guard pending == nil, SystemChargeLimit.valid.contains(limit), !reading.matches(limit) else { return nil }
        pending = .select(limit)
        return pending
    }

    func shouldFinish(for snapshot: BatterySnapshot) -> Bool {
        previousLimit != nil && pending == nil && !failed && snapshot.isInstalled &&
            (reading.mode == .temporary || reading.restoreLimit != nil) &&
            (!snapshot.externalConnected || snapshot.percentage >= 100)
    }

    mutating func finishIfNeeded(for snapshot: BatterySnapshot) -> Operation? {
        guard shouldFinish(for: snapshot) else { return nil }
        pending = .restore
        return pending
    }

    @discardableResult
    mutating func complete(accepted: Bool, with value: Reading) -> Bool {
        guard let operation = pending else { return false }
        let confirmed = accepted && operation.confirmed(by: value, restoring: previousLimit)
        pending = nil
        observe(value)
        if case .select = operation { return confirmed }
        failed = !confirmed
        if case .start(let limit) = operation { previousLimit = confirmed ? limit : nil }
        return confirmed
    }
}
