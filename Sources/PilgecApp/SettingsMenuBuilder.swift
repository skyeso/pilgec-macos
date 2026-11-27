import AppKit
import PilgecCore

public final class SettingsMenuHandler: NSObject {
    public static let shared = SettingsMenuHandler()

    public weak var monitor: PowerMonitor?
    public var onCopyReport: (() -> Void)?

    public func buildMenu() -> NSMenu {
        let menu = NSMenu(title: "Pilgeç Ayarları")
        let settings = AppSettings.shared
        let snap = monitor?.latestSnapshot ?? BatterySnapshot(percentage: 75, externalConnected: true, isCharging: true, adapterInputWatts: 65.0, batteryFlowWatts: 55.0, systemLoadWatts: 10.0, minutesRemaining: 45)

        // 1) İkon ve küsurat tercihleri (en sık kullanılan net ayarlar)
        let styleHeader = NSMenuItem(title: "Üst Bar Biçimi", action: nil, keyEquivalent: "")
        styleHeader.isEnabled = false
        menu.addItem(styleHeader)

        let iconToggleItem = NSMenuItem(
            title: "Üst Barda Şarj / Pil İkonu Göster",
            action: #selector(toggleShowIcon(_:)),
            keyEquivalent: ""
        )
        iconToggleItem.target = self
        iconToggleItem.state = settings.showMenuBarIcon ? .on : .off
        menu.addItem(iconToggleItem)

        let decimalItem = NSMenuItem(
            title: "Watt Küsuratını Göster (örn. 67.8W / 68W)",
            action: #selector(toggleDecimal(_:)),
            keyEquivalent: ""
        )
        decimalItem.target = self
        decimalItem.state = settings.showDecimalWatts ? .on : .off
        menu.addItem(decimalItem)

        menu.addItem(.separator())

        // 2) Üst çubukta yazacak bilgi (canlı önizlemeli, açık ve anlaşılır seçenekler)
        let modeHeader = NSMenuItem(title: "Üst Barda Hangi Bilgi Yazsın?", action: nil, keyEquivalent: "")
        modeHeader.isEnabled = false
        menu.addItem(modeHeader)

        for mode in MenuBarDisplayMode.allCases {
            let preview = BatteryFormatter.menuBarText(for: snap, mode: mode, showDecimal: settings.showDecimalWatts)
            let fullTitle = preview.isEmpty ? mode.label : "\(mode.label)   (\(preview))"
            let item = NSMenuItem(title: fullTitle, action: #selector(selectDisplayMode(_:)), keyEquivalent: "")
            item.target = self
            item.tag = mode.rawValue
            item.state = (settings.displayMode == mode) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        // 3) Yenileme sıklığı alt menüsü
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

        // 4) Bildirimler alt menüsü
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

        let copyItem = NSMenuItem(title: "Güç Raporunu Kopyala", action: #selector(copyReport), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Pilgeç'ten Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        return menu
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

    @objc private func copyReport() {
        onCopyReport?()
    }
}
