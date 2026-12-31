import AppKit
import PilgecCore

public final class SettingsMenuHandler: NSObject {
    public static let shared = SettingsMenuHandler()

    public weak var monitor: PowerMonitor?

    public func buildMenu() -> NSMenu {
        let menu = NSMenu(title: "Pilgeç Ayarları")
        let settings = AppSettings.shared

        let styleHeader = NSMenuItem(title: "Menü Çubuğu Stili", action: nil, keyEquivalent: "")
        styleHeader.isEnabled = false
        menu.addItem(styleHeader)
        for style in MenuBarStyle.allCases {
            let item = NSMenuItem(title: style.label, action: #selector(selectStyle(_:)), keyEquivalent: "")
            item.target = self
            item.tag = style.rawValue
            item.state = settings.menuBarStyle == style ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())

        switch settings.menuBarStyle {
        case .classic:
            addIconToggle(to: menu, settings: settings)
            addDecimalToggle(to: menu, settings: settings)
            addClassicModes(to: menu, settings: settings)
        case .batteryLight, .batteryDark:
            addPluggedInIndicator(to: menu, settings: settings)
            addDecimalToggle(to: menu, settings: settings)
            addBatteryModes(to: menu, settings: settings)
        }

        addGeneralOptions(to: menu, settings: settings)
        return menu
    }

    private func addIconToggle(to menu: NSMenu, settings: AppSettings) {
        let iconToggleItem = NSMenuItem(
            title: "Üst Barda Şarj / Pil İkonu Göster",
            action: #selector(toggleShowIcon(_:)),
            keyEquivalent: ""
        )
        iconToggleItem.target = self
        iconToggleItem.state = settings.showMenuBarIcon ? .on : .off
        menu.addItem(iconToggleItem)
    }

    private func addPluggedInIndicator(to menu: NSMenu, settings: AppSettings) {
        let root = NSMenuItem(title: "Prizde Bekleme Göstergesi", action: nil, keyEquivalent: "")
        let options = NSMenu()
        for indicator in PluggedInIndicator.allCases {
            let item = NSMenuItem(title: indicator.label, action: #selector(selectPluggedInIndicator(_:)), keyEquivalent: "")
            item.target = self
            item.tag = indicator.rawValue
            item.state = indicator == settings.pluggedInIndicator ? .on : .off
            options.addItem(item)
        }
        root.submenu = options
        menu.addItem(root)
    }

    private func addDecimalToggle(to menu: NSMenu, settings: AppSettings) {
        let decimalItem = NSMenuItem(
            title: "Watt Küsuratını Göster (örn. 67.8W / 68W)",
            action: #selector(toggleDecimal(_:)),
            keyEquivalent: ""
        )
        decimalItem.target = self
        decimalItem.state = settings.showDecimalWatts ? .on : .off
        menu.addItem(decimalItem)

        menu.addItem(.separator())
    }

    private func addClassicModes(to menu: NSMenu, settings: AppSettings) {
        let snap = monitor?.latestSnapshot ?? BatterySnapshot(percentage: 75, externalConnected: true, isCharging: true, adapterInputWatts: 65.0, batteryFlowWatts: 55.0, systemLoadWatts: 10.0, minutesRemaining: 45)
        let modeHeader = NSMenuItem(title: "Üst Barda Hangi Bilgi Yazsın?", action: nil, keyEquivalent: "")
        modeHeader.isEnabled = false
        menu.addItem(modeHeader)

        for mode in MenuBarDisplayMode.allCases {
            let preview = BatteryFormatter.menuBarText(for: snap, mode: mode, showDecimal: settings.showDecimalWatts)
            let fullTitle = preview.isEmpty ? mode.label : "\(mode.label)   (\(preview))"
            addMode(mode, title: fullTitle, selected: settings.displayMode, to: menu)
        }

        menu.addItem(.separator())
    }

    private func addBatteryModes(to menu: NSMenu, settings: AppSettings) {
        let header = NSMenuItem(title: "Watt Gösterimi", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let selected = settings.displayMode.batteryMode
        addMode(.wattAndPercent, title: "Anlık Watt + Pil", selected: selected, to: menu)
        addMode(.percentAndWatt, title: "Pil + Anlık Watt", selected: selected, to: menu)
        addMode(.signedBatteryWatt, title: "Pile Giren / Çıkan Watt (+/−) + Pil", selected: selected, to: menu)
        addMode(.percentOnly, title: "Sadece Pil", selected: selected, to: menu)
        menu.addItem(.separator())
    }

    private func addMode(_ mode: MenuBarDisplayMode, title: String, selected: MenuBarDisplayMode, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: #selector(selectDisplayMode(_:)), keyEquivalent: "")
        item.target = self
        item.tag = mode.rawValue
        item.state = selected == mode ? .on : .off
        menu.addItem(item)
    }

    private func addGeneralOptions(to menu: NSMenu, settings: AppSettings) {
        let topApps = NSMenuItem(title: "En Çok Tüketenler", action: nil, keyEquivalent: "")
        let metrics = NSMenu()
        for metric in TopAppsMetric.allCases {
            let item = NSMenuItem(title: metric.label, action: #selector(selectTopAppsMetric(_:)), keyEquivalent: "")
            item.target = self
            item.tag = metric.rawValue
            item.state = metric == settings.topAppsMetric ? .on : .off
            metrics.addItem(item)
        }
        topApps.submenu = metrics
        menu.addItem(topApps)

        let refreshRoot = NSMenuItem(title: "Yenileme Sıklığı", action: nil, keyEquivalent: "")
        let refreshSub = NSMenu()
        for preset in RefreshIntervalPreset.allCases {
            let item = NSMenuItem(title: preset.title, action: #selector(selectRefreshInterval(_:)), keyEquivalent: "")
            item.target = self
            item.tag = preset.rawValue
            item.state = (settings.refreshInterval == preset) ? .on : .off
            refreshSub.addItem(item)
        }
        refreshRoot.submenu = refreshSub
        menu.addItem(refreshRoot)

        let alertRoot = NSMenuItem(title: "Pil Uyarıları", action: nil, keyEquivalent: "")
        let alertSub = NSMenu()

        let item80 = NSMenuItem(title: "%80 Şarj Hatırlatıcısı", action: #selector(toggleNotify80(_:)), keyEquivalent: "")
        item80.target = self
        item80.state = settings.notifyAt80Percent ? .on : .off
        alertSub.addItem(item80)

        let itemFull = NSMenuItem(title: "%100 Tam Dolum Bildirimi", action: #selector(toggleNotifyFull(_:)), keyEquivalent: "")
        itemFull.target = self
        itemFull.state = settings.notifyWhenFull ? .on : .off
        alertSub.addItem(itemFull)

        let itemLow = NSMenuItem(title: "%20 Düşük Pil Uyarısı", action: #selector(toggleNotifyLow20(_:)), keyEquivalent: "")
        itemLow.target = self
        itemLow.state = settings.notifyLow20Percent ? .on : .off
        alertSub.addItem(itemLow)

        alertRoot.submenu = alertSub
        menu.addItem(alertRoot)

        let loginItem = NSMenuItem(title: "Mac Açılışında Başlat", action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = settings.isLaunchAtLoginEnabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let refreshNowItem = NSMenuItem(title: "Şimdi Yenile", action: #selector(refreshNow), keyEquivalent: "r")
        refreshNowItem.target = self
        menu.addItem(refreshNowItem)

        let quitItem = NSMenuItem(title: "Pilgeç'ten Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
    }

    @objc private func selectStyle(_ sender: NSMenuItem) {
        guard let style = MenuBarStyle(rawValue: sender.tag) else { return }
        AppSettings.shared.setMenuBarStyle(style)
    }

    @objc private func selectPluggedInIndicator(_ sender: NSMenuItem) {
        guard let indicator = PluggedInIndicator(rawValue: sender.tag) else { return }
        AppSettings.shared.setPluggedInIndicator(indicator)
    }

    @objc private func toggleShowIcon(_ sender: NSMenuItem) {
        AppSettings.shared.setShowMenuBarIcon(!AppSettings.shared.showMenuBarIcon)
    }

    @objc private func toggleDecimal(_ sender: NSMenuItem) {
        AppSettings.shared.setShowDecimalWatts(!AppSettings.shared.showDecimalWatts)
    }

    @objc private func selectDisplayMode(_ sender: NSMenuItem) {
        guard let mode = MenuBarDisplayMode(rawValue: sender.tag) else { return }
        AppSettings.shared.setDisplayMode(mode)
    }

    @objc private func selectTopAppsMetric(_ sender: NSMenuItem) {
        guard let metric = TopAppsMetric(rawValue: sender.tag) else { return }
        AppSettings.shared.setTopAppsMetric(metric)
    }

    @objc private func selectRefreshInterval(_ sender: NSMenuItem) {
        guard let preset = RefreshIntervalPreset(rawValue: sender.tag) else { return }
        AppSettings.shared.setRefreshInterval(preset)
    }

    @objc private func toggleNotify80(_ sender: NSMenuItem) {
        AppSettings.shared.setNotifyAt80Percent(!AppSettings.shared.notifyAt80Percent)
    }

    @objc private func toggleNotifyFull(_ sender: NSMenuItem) {
        AppSettings.shared.setNotifyWhenFull(!AppSettings.shared.notifyWhenFull)
    }

    @objc private func toggleNotifyLow20(_ sender: NSMenuItem) {
        AppSettings.shared.setNotifyLow20Percent(!AppSettings.shared.notifyLow20Percent)
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let next = !AppSettings.shared.isLaunchAtLoginEnabled
        _ = AppSettings.shared.setLaunchAtLogin(next)
    }

    @objc private func refreshNow() {
        monitor?.sampleNow()
    }
}
