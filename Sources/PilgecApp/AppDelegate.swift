import AppKit
import PilgecCore
import UserNotifications

public final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let showPanelNotification = Notification.Name("com.eso.pilgec.showPanel")

    private var statusItem: NSStatusItem?
    private var monitor: PowerMonitor?
    private var panelController: StatusPanelController?

    // Gereksiz NSStatusBarButton yeniden çizimlerini önleyen önbellek
    private var lastRenderedTitle: String?
    private var lastRenderedSymbol: String?
    private var lastRenderedShowIcon: Bool?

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
        SettingsMenuHandler.shared.onCopyReport = { [weak self] in
            self?.copyCurrentReport()
        }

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
        let copyItem = NSMenuItem(title: "Güç Raporunu Kopyala", action: #selector(copyCurrentReport), keyEquivalent: "c")
        copyItem.target = self
        appMenu.addItem(copyItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Pilgeç'ten Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(statusBarClicked(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseUp])
    }

    private func setupCallbacks() {
        monitor?.onUpdate = { [weak self] snapshot in
            let apply = {
                guard let self = self else { return }
                self.updateStatusBar(with: snapshot)
                self.evaluateThresholdAlerts(with: snapshot)
                self.panelController?.refreshIfVisible()
            }
            if Thread.isMainThread {
                apply()
            } else {
                DispatchQueue.main.async(execute: apply)
            }
        }

        AppSettings.shared.onChange = { [weak self] in
            guard let self = self else { return }
            self.lastRenderedTitle = nil
            self.lastRenderedSymbol = nil
            self.lastRenderedShowIcon = nil
            self.monitor?.reconfigure()
            self.panelController?.refreshIfVisible()
        }

        panelController?.onVisibilityChanged = { [weak self] visible in
            self?.statusItem?.button?.highlight(visible)
        }

        panelController?.onCopyRequested = { [weak self] in
            self?.copyCurrentReport()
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
        monitor?.recordSystemDidWake()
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
        guard let button = statusItem?.button else { return }
        let settings = AppSettings.shared

        let rawText = BatteryFormatter.menuBarText(
            for: snapshot,
            mode: settings.displayMode,
            showDecimal: settings.showDecimalWatts
        )
        let shouldShowIcon = settings.showMenuBarIcon || rawText.isEmpty
        let symbol = shouldShowIcon ? snapshot.menuBarSymbolName : ""

        if shouldShowIcon != lastRenderedShowIcon || symbol != lastRenderedSymbol {
            lastRenderedShowIcon = shouldShowIcon
            lastRenderedSymbol = symbol

            if shouldShowIcon, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Pilgeç") {
                let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
                let configured = img.withSymbolConfiguration(config) ?? img
                configured.isTemplate = true
                button.image = configured
            } else {
                button.image = nil
            }
        }

        let formattedTitle: String
        if rawText.isEmpty {
            formattedTitle = ""
        } else if shouldShowIcon {
            formattedTitle = " " + rawText
        } else {
            formattedTitle = rawText
        }

        if formattedTitle != lastRenderedTitle {
            lastRenderedTitle = formattedTitle

            if rawText.isEmpty {
                button.attributedTitle = NSAttributedString(string: "")
                button.imagePosition = .imageOnly
                statusItem?.length = NSStatusItem.squareLength
            } else {
                button.imagePosition = shouldShowIcon ? .imageLeading : .noImage
                statusItem?.length = NSStatusItem.variableLength
                let font = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .baselineOffset: -0.3
                ]
                button.attributedTitle = NSAttributedString(string: formattedTitle, attributes: attrs)
            }
        }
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
               snap.isCharging,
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

    @objc private func copyCurrentReport() {
        guard let monitor = monitor else { return }
        let report = BatteryFormatter.clipboardSummary(
            for: monitor.latestSnapshot,
            sleepSummary: monitor.sleepTracker.displaySummary
        )
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(report, forType: .string)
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
