import AppKit
import PilgecCore
import UserNotifications

public final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let showPanelNotification = Notification.Name("com.eso.pilgec.showPanel")
    private static let menuBarFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
    private static let menuBarSymbolConfig = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
    private static let statusItemHorizontalPadding: CGFloat = 0.0
    private static let iconToTitleSpacing: CGFloat = 2.0

    private struct MenuBarAppearanceKey: Equatable {
        let displayMode: MenuBarDisplayMode
        let showIcon: Bool
        let showDecimal: Bool
        let iconWidth: CGFloat
    }

    private var statusItem: NSStatusItem?
    private var monitor: PowerMonitor?
    private var panelController: StatusPanelController?

    // Yalnızca görünüm ayarı değiştiğinde yeniden hesaplanan sabit genişlik ve metin öznitelikleri
    private var appliedAppearanceKey: MenuBarAppearanceKey?
    private var cachedTextAttributes: [NSAttributedString.Key: Any] = [:]
    private var baseStatusItemLength: CGFloat = NSStatusItem.squareLength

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
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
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

    private static func measureWidth(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: menuBarFont]).width
    }

    /// Sabit genişliği yalnızca aktif görünüm formatı ve görünür ikon durumuna göre sıkı biçimde hesaplar.
    private func recalculateMenuBarLayoutIfNeeded(settings: AppSettings, activeIconWidth: CGFloat) {
        let shouldShowIcon = settings.showMenuBarIcon || settings.displayMode == .iconOnly
        let nextKey = MenuBarAppearanceKey(
            displayMode: settings.displayMode,
            showIcon: shouldShowIcon,
            showDecimal: settings.showDecimalWatts,
            iconWidth: shouldShowIcon ? activeIconWidth : 0
        )
        guard nextKey != appliedAppearanceKey else { return }
        appliedAppearanceKey = nextKey
        lastRenderedTitle = nil

        guard nextKey.displayMode != .iconOnly else {
            cachedTextAttributes = [:]
            statusItem?.button?.attributedTitle = NSAttributedString(string: "")
            statusItem?.button?.imagePosition = .imageOnly
            baseStatusItemLength = NSStatusItem.squareLength
            statusItem?.length = baseStatusItemLength
            return
        }

        let widestSample = BatteryFormatter.widestMenuBarSample(
            mode: nextKey.displayMode,
            showDecimal: nextKey.showDecimal
        )
        let widestRenderedText = nextKey.showIcon ? (" " + widestSample) : widestSample
        let maxTextWidth = ceil(Self.measureWidth(widestRenderedText))

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center

        cachedTextAttributes = [
            .font: Self.menuBarFont,
            .baselineOffset: -0.3,
            .paragraphStyle: paragraphStyle
        ]

        let iconBlockWidth: CGFloat = (nextKey.showIcon && nextKey.iconWidth > 0)
            ? (nextKey.iconWidth + Self.iconToTitleSpacing)
            : 0.0

        statusItem?.button?.alignment = .center
        statusItem?.button?.imagePosition = nextKey.showIcon ? .imageLeading : .noImage
        baseStatusItemLength = ceil(maxTextWidth + iconBlockWidth + Self.statusItemHorizontalPadding)
        statusItem?.length = baseStatusItemLength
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
        let formattedTitle = rawText.isEmpty ? "" : (shouldShowIcon ? (" " + rawText) : rawText)
        let symbol = shouldShowIcon ? snapshot.menuBarSymbolName : ""

        if shouldShowIcon != lastRenderedShowIcon || symbol != lastRenderedSymbol {
            lastRenderedShowIcon = shouldShowIcon
            lastRenderedSymbol = symbol

            if shouldShowIcon, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Pilgeç") {
                let configured = img.withSymbolConfiguration(Self.menuBarSymbolConfig) ?? img
                configured.isTemplate = true
                button.image = configured
            } else {
                button.image = nil
            }
        }

        let activeIconWidth = shouldShowIcon ? ceil(button.image?.size.width ?? 0) : 0
        recalculateMenuBarLayoutIfNeeded(settings: settings, activeIconWidth: activeIconWidth)
        let actualTextWidth = Self.measureWidth(formattedTitle)
        let iconBlockWidth: CGFloat = (shouldShowIcon && !formattedTitle.isEmpty && activeIconWidth > 0)
            ? (activeIconWidth + Self.iconToTitleSpacing)
            : 0.0
        statusItem?.length = max(baseStatusItemLength, ceil(actualTextWidth + iconBlockWidth))

        if formattedTitle != lastRenderedTitle {
            lastRenderedTitle = formattedTitle

            if formattedTitle.isEmpty {
                button.attributedTitle = NSAttributedString(string: "")
            } else {
                button.attributedTitle = NSAttributedString(string: formattedTitle, attributes: cachedTextAttributes)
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
