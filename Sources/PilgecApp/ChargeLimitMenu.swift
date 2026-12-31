import AppKit

final class ChargeLimitMenu: NSMenu {
    private let selectLimit: (Int) -> Void
    private let openSettings: () -> Void

    init(reading: SystemChargeLimit.Reading, error: String?,
         selectLimit: @escaping (Int) -> Void, openSettings: @escaping () -> Void) {
        self.selectLimit = selectLimit
        self.openSettings = openSettings
        super.init(title: "Şarj Sınırı")
        autoenablesItems = false
        if error != nil || !reading.verified {
            let warning = NSMenuItem(title: error == nil ? "Sınır doğrulanamadı" : "Son değişiklik doğrulanamadı",
                                     action: nil, keyEquivalent: "")
            warning.isEnabled = false
            warning.toolTip = error
            addItem(warning)
            addItem(.separator())
        }
        for limit in SystemChargeLimit.valid {
            let item = NSMenuItem(title: "%\(limit)", action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.tag = limit
            item.state = reading.verified && reading.limit == limit ? .on : .off
            item.isEnabled = reading.verified
            if limit == 100 { item.toolTip = "Şarj sınırını kaldır" }
            addItem(item)
        }
        addItem(.separator())
        let settings = NSMenuItem(title: "Pil Ayarlarını Aç…", action: #selector(showSettings), keyEquivalent: "")
        settings.target = self
        addItem(settings)
    }

    required init(coder: NSCoder) { fatalError("Programmatic menu only") }

    @objc private func choose(_ sender: NSMenuItem) { selectLimit(sender.tag) }
    @objc private func showSettings() { openSettings() }
}
