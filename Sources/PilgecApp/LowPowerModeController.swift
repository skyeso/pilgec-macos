import Foundation

/// Menü çubuğu ve panel için tek kaynak macOS'un bildirdiği durumdur.
final class LowPowerModeController {
    struct State: Equatable {
        let enabled: Bool
        var pending = false
        var failed = false
    }

    typealias Request = (Bool, @escaping (Bool) -> Void) -> Void
    private let center: NotificationCenter
    private let read: () -> Bool
    private let request: Request
    private var observer: NSObjectProtocol?
    var onChange: ((State) -> Void)?
    private(set) var state: State {
        didSet { if oldValue != state { onChange?(state) } }
    }

    init(center: NotificationCenter = .default,
         read: @escaping () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
         request: @escaping Request = LowPowerModeController.requestChange) {
        self.center = center
        self.read = read
        self.request = request
        state = State(enabled: read())
        observer = center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) {
            [weak self] _ in self?.refresh()
        }
    }

    deinit {
        if let observer { center.removeObserver(observer) }
    }

    func refresh() {
        let enabled = read()
        if enabled != state.enabled {
            state = State(enabled: enabled, pending: state.pending)
        }
    }

    func toggle() {
        guard !state.pending else { return }
        let current = read()
        state = State(enabled: current, pending: true)
        request(!current) { [weak self] success in
            guard let self else { return }
            // İptal veya geciken sistem bildirimi için tahmin yürütmeden yeniden oku.
            self.state = State(enabled: self.read(), failed: !success)
        }
    }

    private static func requestChange(_ enabled: Bool, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let success = LowPowerAuthorization.apply(enabled: enabled, username: NSUserName())
            DispatchQueue.main.async { completion(success) }
        }
    }
}
