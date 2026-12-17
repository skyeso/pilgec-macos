import Foundation
import IOKit
import IOKit.ps

/// Olay güdümlü (IOPS + IOKit Interest) ve uyku-duyarlı, zamanlayıcı birleştirmeli (coalesced) güç izleyicisi.
public final class PowerMonitor {
    private let reader = BatteryReader()
    private let settings: AppSettings

    private var timer: DispatchSourceTimer?
    private var iopsRunLoopSource: Unmanaged<CFRunLoopSource>?
    private var notifyPort: IONotificationPortRef?
    private var interestNotification: io_object_t = IO_OBJECT_NULL

    private var isSleeping = false
    private var isInteractiveBoost = false

    public private(set) var latestSnapshot: BatterySnapshot
    public private(set) var history = PowerHistoryRingBuffer(capacity: 60)
    public let sleepTracker: SleepDrainTracker
    public var onPowerEvent: (() -> Void)?
    public var onUpdate: ((BatterySnapshot) -> Void)?

    public init(settings: AppSettings = .shared, sleepTracker: SleepDrainTracker = .shared) {
        self.settings = settings
        self.sleepTracker = sleepTracker
        self.latestSnapshot = BatterySnapshot()
    }

    deinit {
        stop()
    }

    public func start() {
        sampleNow()
        registerPowerNotifications()
        rebuildTimer()
    }

    public func stop() {
        cancelTimer()
        unregisterPowerNotifications()
    }

    public func reconfigure() {
        rebuildTimer()
        sampleNow()
    }

    /// Açılır panel görünürken akıcı 1.5s yenileme, kapanınca enerji tasarruflu birleştirilmiş moda geçiş.
    public func setInteractivePanelVisible(_ visible: Bool) {
        guard isInteractiveBoost != visible else { return }
        isInteractiveBoost = visible
        rebuildTimer()
        if visible {
            sampleNow()
        }
    }

    public func setSleeping(_ sleeping: Bool) {
        guard isSleeping != sleeping else { return }
        isSleeping = sleeping
        if sleeping {
            cancelTimer()
        } else {
            rebuildTimer()
            sampleNow()
        }
    }

    public func recordSystemWillSleep() {
        let snap = reader.readSnapshot()
        latestSnapshot = snap
        sleepTracker.recordWillSleep(snapshot: snap)
        isSleeping = true
        cancelTimer()
    }

    public func recordSystemDidWake() {
        isSleeping = false
        let snap = reader.readSnapshot()
        latestSnapshot = snap
        history.append(snap.primaryActiveWatts)
        sleepTracker.recordDidWake(snapshot: snap)
        rebuildTimer()
        onUpdate?(snap)
    }

    public func sampleNow() {
        let snap = reader.readSnapshot()
        latestSnapshot = snap
        history.append(snap.primaryActiveWatts)
        onUpdate?(snap)
    }

    private func rebuildTimer() {
        cancelTimer()
        guard !isSleeping else { return }

        let intervalSeconds: Double = isInteractiveBoost
            ? min(1.5, Double(settings.refreshInterval.rawValue))
            : Double(settings.refreshInterval.rawValue)

        let leewayMS = isInteractiveBoost ? 150 : max(400, Int(intervalSeconds * 250.0))

        let t = DispatchSource.makeTimerSource(flags: [], queue: .main)
        t.schedule(
            deadline: .now() + intervalSeconds,
            repeating: intervalSeconds,
            leeway: .milliseconds(leewayMS)
        )
        t.setEventHandler { [weak self] in
            self?.sampleNow()
        }
        t.resume()
        timer = t
    }

    private func cancelTimer() {
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
    }

    private func registerPowerNotifications() {
        unregisterPowerNotifications()

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        if let src = IOPSNotificationCreateRunLoopSource({ context in
            guard let context = context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.sampleNow()
            monitor.onPowerEvent?()
        }, selfPtr) {
            iopsRunLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src.takeUnretainedValue(), .commonModes)
        }

        let service = reader.serviceHandle
        if service != IO_OBJECT_NULL, let port = IONotificationPortCreate(kIOMainPortDefault) {
            notifyPort = port
            if let rlSrc = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
                CFRunLoopAddSource(CFRunLoopGetMain(), rlSrc, .commonModes)
            }
            IOServiceAddInterestNotification(
                port,
                service,
                kIOGeneralInterest,
                { refcon, _, _, _ in
                    guard let refcon = refcon else { return }
                    let monitor = Unmanaged<PowerMonitor>.fromOpaque(refcon).takeUnretainedValue()
                    monitor.sampleNow()
                    monitor.onPowerEvent?()
                },
                selfPtr,
                &interestNotification
            )
        }
    }

    private func unregisterPowerNotifications() {
        if let src = iopsRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src.takeUnretainedValue(), .commonModes)
            src.release()
            iopsRunLoopSource = nil
        }
        if interestNotification != IO_OBJECT_NULL {
            IOObjectRelease(interestNotification)
            interestNotification = IO_OBJECT_NULL
        }
        if let port = notifyPort {
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
    }
}
