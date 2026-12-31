import AppKit
import PilgecCore
import UserNotifications

public final class AppDelegate: NSObject, NSApplicationDelegate {
    static let showPanelNotification = Notification.Name("\(Bundle.main.bundleIdentifier ?? "com.eso.pilgec").showPanel")

    private var statusItem: NSStatusItem?
    private var monitor: PowerMonitor?
    private var panelController: StatusPanelController?

    private struct MenuBarRenderKey: Equatable {
        let content: MenuBarContent
        let dark: Bool
        let scale: CGFloat
    }

    private var lastMenuBarRender: MenuBarRenderKey?
    private let iconCache = MenuBarContent.IconCache()
    private var appearanceRefreshPending = false
    private var appearanceObservation: NSKeyValueObservation?

    // Bildirim eşik takibi
    private var notified80InCurrentChargeCycle = false
    private var notifiedFullInCurrentChargeCycle = false
    private var notifiedLow20InCurrentDischargeCycle = false

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()

        let powerMonitor = PowerMonitor(settings: .shared)
        monitor = powerMonitor
        panelController = StatusPanelController(monitor: powerMonitor)

        SettingsMenuHandler.shared.monitor = powerMonitor

        setupStatusBarItem()
        setupCallbacks()
        setupSleepWakeObservers()

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExternalOpenRequest),
            name: Self.showPanelNotification,
            object: nil
        )

        powerMonitor.onPowerEvent = { [weak self] in self?.panelController?.refreshLimit() }
        powerMonitor.start()
        panelController?.refreshLimit()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panelController?.open(anchorButton: statusItem?.button)
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        monitor?.stop()
    }

    @objc private func handleExternalOpenRequest() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.panelController?.open(anchorButton: self.statusItem?.button)
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Pilgeç'ten Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        guard let button = item.button else { return }
        button.title = ""
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.target = self
        button.action = #selector(statusBarClicked(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseUp])

        appearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
            self?.scheduleMenuBarRefresh()
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(statusBarBackingChanged(_:)),
            name: NSWindow.didChangeBackingPropertiesNotification, object: nil
        )
    }

    private func setupCallbacks() {
        monitor?.onUpdate = { [weak self] snapshot in
            let apply = {
                guard let self = self else { return }
                self.updateStatusBar(with: snapshot)
                self.evaluateThresholdAlerts(with: snapshot)
                self.panelController?.powerSampleChanged()
            }
            if Thread.isMainThread {
                apply()
            } else {
                DispatchQueue.main.async(execute: apply)
            }
        }

        var interval = AppSettings.shared.refreshInterval
        AppSettings.shared.onChange = { [weak self] in
            guard let self, let monitor = self.monitor else { return }
            if interval != AppSettings.shared.refreshInterval {
                interval = AppSettings.shared.refreshInterval
                monitor.reconfigure()
            } else {
                self.updateStatusBar(with: monitor.latestSnapshot)
                self.panelController?.refreshIfVisible()
            }
        }

        panelController?.onVisibilityChanged = { [weak self] visible in
            self?.statusItem?.button?.highlight(visible)
        }
        panelController?.onPowerStateChanged = { [weak self] in
            guard let self, let snapshot = self.monitor?.latestSnapshot else { return }
            self.updateStatusBar(with: snapshot)
        }
    }

    private func setupSleepWakeObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(handleSystemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleSystemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleScreenDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleScreenDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    @objc private func handleSystemWillSleep() {
        panelController?.close()
        monitor?.recordSystemWillSleep()
    }

    @objc private func handleSystemDidWake() {
        panelController?.lowPowerMode.refresh()
        monitor?.recordSystemDidWake()
        panelController?.refreshLimit()
        panelController?.refreshIfVisible()
    }

    @objc private func handleScreenDidSleep() {
        panelController?.close()
        monitor?.setSleeping(true)
    }

    @objc private func handleScreenDidWake() {
        monitor?.setSleeping(false)
    }

    private func updateStatusBar(with snapshot: BatterySnapshot) {
        guard let panelController else { return }
        let lowPower = panelController.lowPowerMode.state.enabled
        drawMenuBarContent(MenuBarContent(snapshot: snapshot, settings: .shared, lowPower: lowPower))
    }

    @objc private func statusBarBackingChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === statusItem?.button?.window else { return }
        scheduleMenuBarRefresh()
    }

    // AppKit, menü çubuğu görüntüsünü alırken görünümü geçici olarak değiştirip geri yükler.
    // Aynı turdaki bildirimleri birleştir ve son görünümü bir sonraki turda oku.
    private func scheduleMenuBarRefresh() {
        guard !appearanceRefreshPending else { return }
        appearanceRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.appearanceRefreshPending = false
            guard let content = self.lastMenuBarRender?.content else { return }
            self.drawMenuBarContent(content)
        }
    }

    private func drawMenuBarContent(_ content: MenuBarContent) {
        guard let item = statusItem, let button = item.button else { return }
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        let key = MenuBarRenderKey(content: content, dark: dark, scale: scale)
        guard key != lastMenuBarRender else { return }
        guard let image = content.makeImage(dark: dark, scale: scale, iconCache: iconCache) else { return }
        lastMenuBarRender = key
        if item.length != image.size.width { item.length = image.size.width }
        button.image = image
        button.setAccessibilityLabel(image.accessibilityDescription)
    }

    private func evaluateThresholdAlerts(with snap: BatterySnapshot) {
        let settings = AppSettings.shared

        if snap.externalConnected {
            notifiedLow20InCurrentDischargeCycle = false

            if snap.percentage < 78 {
                notified80InCurrentChargeCycle = false
            }
            if snap.percentage < 98 {
                notifiedFullInCurrentChargeCycle = false
            }

            if settings.notifyAt80Percent,
               !notified80InCurrentChargeCycle,
               snap.flowState == .charging,
               snap.percentage >= 80,
               snap.percentage < 99 {
                notified80InCurrentChargeCycle = true
                deliverUserAlert(title: "Pil %80 Seviyesine Ulaştı", body: "Pil ömrünü korumak isterseniz şarjdan çıkarabilirsiniz.")
            }

            if settings.notifyWhenFull,
               !notifiedFullInCurrentChargeCycle,
               (snap.isFullyCharged || snap.percentage >= 100) {
                notifiedFullInCurrentChargeCycle = true
                deliverUserAlert(title: "Pil Tamamen Doldu (%100)", body: "MacBook şu an doğrudan adaptör gücünü kullanıyor.")
            }
        } else {
            notified80InCurrentChargeCycle = false
            notifiedFullInCurrentChargeCycle = false

            if snap.percentage > 23 {
                notifiedLow20InCurrentDischargeCycle = false
            }
            if settings.notifyLow20Percent,
               !notifiedLow20InCurrentDischargeCycle,
               snap.percentage <= 20 {
                notifiedLow20InCurrentDischargeCycle = true
                deliverUserAlert(
                    title: "Düşük Pil (%\(snap.percentage))",
                    body: String(format: "Anlık tüketim %.1f W. Şarja takmanız önerilir.", snap.primaryActiveWatts)
                )
            }
        }
    }

    private func deliverUserAlert(title: String, body: String) {
        NSSound(named: NSSound.Name("Glass"))?.play()
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            center.add(req)
        }
    }

    @objc private func statusBarClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            panelController?.toggleFromStatusBar(anchorButton: sender)
            return
        }

        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            if panelController?.isVisible == true {
                panelController?.close()
            }
            let menu = SettingsMenuHandler.shared.buildMenu()
            statusItem?.menu = menu
            sender.performClick(nil)
            statusItem?.menu = nil
        } else {
            panelController?.toggleFromStatusBar(anchorButton: sender)
        }
    }
}
