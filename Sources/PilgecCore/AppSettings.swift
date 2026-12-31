import Foundation
import ServiceManagement

public enum MenuBarStyle: Int, CaseIterable, Sendable {
    case classic = 0
    case batteryLight = 1 // Önceki tek pil içi seçimi açık kutuyla başlar.
    case batteryDark = 2

    @available(*, deprecated, renamed: "batteryLight")
    public static var batteryPercentage: Self { .batteryLight }

    public var label: String {
        switch self {
        case .classic:      return "Klasik"
        case .batteryLight: return "Pil İçi (Açık Kutu / Siyah Rakam)"
        case .batteryDark:  return "Pil İçi (Koyu Zemin / Beyaz Rakam)"
        }
    }
}

public enum PluggedInIndicator: Int, CaseIterable, Sendable {
    case insideBolt = 5
    case neutral = 0
    case blueTip = 2 // Eski fiş tercihi artık aynı konumdaki mavi kutbu seçer.
    case blueOutline = 1
    case underline = 3
    case coloredWatt = 4

    public var label: String {
        switch self {
        case .insideBolt:  return "Pil İçi Şimşek"
        case .neutral:     return "Sade (Nötr)"
        case .blueTip:     return "Mavi Kutup"
        case .blueOutline: return "Mavi Çerçeve"
        case .underline:   return "Alt Gösterge Çizgisi"
        case .coloredWatt: return "Renkli Watt"
        }
    }
}

public enum MenuBarDisplayMode: Int, CaseIterable, Sendable {
    case wattAndPercent = 0         // 67.8W · %46
    case wattOnly = 1               // 67.8W
    case percentAndWatt = 2         // %46 · 67.8W
    case signedBatteryWatt = 3      // +60.4W / -7.4W
    case wattAndTime = 4            // 67.8W · 1s 36d
    case percentAndTime = 5         // %46 · 1s 36d
    case percentOnly = 6            // %46
    case iconOnly = 7               // Sadece ikon (yazı yok)

    public var label: String {
        switch self {
        case .wattAndPercent:    return "Watt + Pil Yüzdesi"
        case .wattOnly:          return "Sadece Anlık Watt"
        case .percentAndWatt:    return "Pil Yüzdesi + Watt"
        case .signedBatteryWatt: return "Pile Giren / Çıkan Watt (+/-)"
        case .wattAndTime:       return "Watt + Kalan Süre"
        case .percentAndTime:    return "Pil Yüzdesi + Kalan Süre"
        case .percentOnly:       return "Sadece Pil Yüzdesi"
        case .iconOnly:          return "Yazı Yok (Sadece İkon)"
        }
    }
}

public enum TopAppsMetric: Int, CaseIterable, Sendable {
    case estimatedWatts = 0
    case energyImpact = 1

    public var label: String {
        switch self {
        case .estimatedWatts: return "Tahmini Watt (~W)"
        case .energyImpact:   return "Enerji Etkisi"
        }
    }
}

public enum RefreshIntervalPreset: Int, CaseIterable, Sendable {
    case fast1s = 1
    case balanced2s = 2
    case eco3s = 3
    case ultraEco5s = 5
    case minimal10s = 10

    public var title: String {
        switch self {
        case .fast1s:     return "1 saniye (Anlık)"
        case .balanced2s: return "2 saniye (Dengeli - Önerilen)"
        case .eco3s:      return "3 saniye (Tüy Modu)"
        case .ultraEco5s: return "5 saniye (Tasarruf)"
        case .minimal10s: return "10 saniye (En Az Uyanma)"
        }
    }
}

public final class AppSettings {
    public static let shared = AppSettings()

    private enum Keys {
        static let menuBarStyle = "pilgec.menuBarStyle"
        static let pluggedInIndicator = "pilgec.pluggedInIndicator"
        static let displayMode = "pilgec.displayMode.v2"
        static let topAppsMetric = "pilgec.topAppsMetric"
        static let showMenuBarIcon = "pilgec.showMenuBarIcon"
        static let refreshInterval = "pilgec.refreshInterval"
        static let notifyAt80 = "pilgec.notifyAt80"
        static let notifyFull = "pilgec.notifyFull"
        static let notifyLow20 = "pilgec.notifyLow20"
        static let showDecimalWatts = "pilgec.showDecimal"
    }

    private let defaults: UserDefaults
    public var onChange: (() -> Void)?

    public private(set) var menuBarStyle: MenuBarStyle
    public private(set) var pluggedInIndicator: PluggedInIndicator
    public private(set) var displayMode: MenuBarDisplayMode
    public private(set) var topAppsMetric: TopAppsMetric
    public private(set) var showMenuBarIcon: Bool
    public private(set) var refreshInterval: RefreshIntervalPreset
    public private(set) var notifyAt80Percent: Bool
    public private(set) var notifyWhenFull: Bool
    public private(set) var notifyLow20Percent: Bool
    public private(set) var showDecimalWatts: Bool

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let style = defaults.object(forKey: Keys.menuBarStyle) as? Int
        self.menuBarStyle = style.flatMap(MenuBarStyle.init(rawValue:)) ?? .batteryLight
        let indicator = defaults.object(forKey: Keys.pluggedInIndicator) as? Int
        self.pluggedInIndicator = indicator.flatMap(PluggedInIndicator.init(rawValue:)) ?? .insideBolt
        let rawMode = defaults.object(forKey: Keys.displayMode) as? Int ?? MenuBarDisplayMode.wattAndPercent.rawValue
        self.displayMode = MenuBarDisplayMode(rawValue: rawMode) ?? .wattAndPercent
        self.topAppsMetric = TopAppsMetric(rawValue: defaults.integer(forKey: Keys.topAppsMetric)) ?? .estimatedWatts

        if defaults.object(forKey: Keys.showMenuBarIcon) == nil {
            self.showMenuBarIcon = true
        } else {
            self.showMenuBarIcon = defaults.bool(forKey: Keys.showMenuBarIcon)
        }

        let rawRefresh = defaults.object(forKey: Keys.refreshInterval) as? Int ?? RefreshIntervalPreset.balanced2s.rawValue
        self.refreshInterval = RefreshIntervalPreset(rawValue: rawRefresh) ?? .balanced2s

        self.notifyAt80Percent = defaults.bool(forKey: Keys.notifyAt80)
        self.notifyWhenFull = defaults.bool(forKey: Keys.notifyFull)
        self.notifyLow20Percent = defaults.bool(forKey: Keys.notifyLow20)

        if defaults.object(forKey: Keys.showDecimalWatts) == nil {
            self.showDecimalWatts = true
        } else {
            self.showDecimalWatts = defaults.bool(forKey: Keys.showDecimalWatts)
        }

        // Güvenlik: hem ikon kapalı hem "Sadece İkon" seçili kalmasın
        if !self.showMenuBarIcon && self.displayMode == .iconOnly {
            self.displayMode = .wattOnly
        }
    }

    public func setMenuBarStyle(_ style: MenuBarStyle) {
        guard style != menuBarStyle else { return }
        menuBarStyle = style
        defaults.set(style.rawValue, forKey: Keys.menuBarStyle)
        onChange?()
    }

    public func setPluggedInIndicator(_ indicator: PluggedInIndicator) {
        guard indicator != pluggedInIndicator else { return }
        pluggedInIndicator = indicator
        defaults.set(indicator.rawValue, forKey: Keys.pluggedInIndicator)
        onChange?()
    }

    public func setDisplayMode(_ mode: MenuBarDisplayMode) {
        displayMode = mode
        defaults.set(mode.rawValue, forKey: Keys.displayMode)
        if mode == .iconOnly && !showMenuBarIcon {
            showMenuBarIcon = true
            defaults.set(true, forKey: Keys.showMenuBarIcon)
        }
        onChange?()
    }

    public func setShowMenuBarIcon(_ show: Bool) {
        showMenuBarIcon = show
        defaults.set(show, forKey: Keys.showMenuBarIcon)
        if !show && displayMode == .iconOnly {
            displayMode = .wattOnly
            defaults.set(displayMode.rawValue, forKey: Keys.displayMode)
        }
        onChange?()
    }

    public func setTopAppsMetric(_ metric: TopAppsMetric) {
        guard metric != topAppsMetric else { return }
        topAppsMetric = metric
        defaults.set(metric.rawValue, forKey: Keys.topAppsMetric)
        onChange?()
    }

    public func setRefreshInterval(_ preset: RefreshIntervalPreset) {
        guard refreshInterval != preset else { return }
        refreshInterval = preset
        defaults.set(preset.rawValue, forKey: Keys.refreshInterval)
        onChange?()
    }

    public func setNotifyAt80Percent(_ enabled: Bool) {
        notifyAt80Percent = enabled
        defaults.set(enabled, forKey: Keys.notifyAt80)
        onChange?()
    }

    public func setNotifyWhenFull(_ enabled: Bool) {
        notifyWhenFull = enabled
        defaults.set(enabled, forKey: Keys.notifyFull)
        onChange?()
    }

    public func setNotifyLow20Percent(_ enabled: Bool) {
        notifyLow20Percent = enabled
        defaults.set(enabled, forKey: Keys.notifyLow20)
        onChange?()
    }

    public func setShowDecimalWatts(_ enabled: Bool) {
        showDecimalWatts = enabled
        defaults.set(enabled, forKey: Keys.showDecimalWatts)
        onChange?()
    }

    public var isLaunchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    public func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            onChange?()
            return true
        } catch {
            return false
        }
    }
}
