import AppKit
import PilgecCore

private enum Graphite {
    static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    static let background = rgb(0x15171C)
    static let frame = NSColor.white.withAlphaComponent(0.09)
    static let card = rgb(0x1E2128)
    static let edge = rgb(0x2C303A)
    static let button = rgb(0x252932)
    static let hover = rgb(0x2E333E)
    static let outline = rgb(0x343946)
    static let pad: CGFloat = 16, gap: CGFloat = 12, inset: CGFloat = 14
    static let header: CGFloat = 54, bar: CGFloat = 7, power: CGFloat = 150
    static let info: CGFloat = 192, action: CGFloat = 24
    static let height = 2 * pad + header + bar + power + info + action + 4 * gap

    static func cards(width: CGFloat) -> (power: NSRect, info: NSRect) {
        let first = NSRect(x: pad, y: pad + header + bar + 2 * gap, width: width - 2 * pad, height: power)
        return (first, NSRect(x: pad, y: first.maxY + gap, width: first.width, height: info))
    }
}

private final class GraphiteSurface: NSView {
    override var isFlipped: Bool { true }

    init(frame: NSRect, card: Bool) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = (card ? Graphite.card : Graphite.background).cgColor
        layer?.cornerRadius = card ? 12 : 16
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderColor = (card ? Graphite.edge : Graphite.frame).cgColor
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view only") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBorder()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBorder()
    }

    private func updateBorder() {
        layer?.borderWidth = 1 / (window?.backingScaleFactor ?? 1)
    }
}

private final class EphemeralHUDPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Kapandığında bellekten tamamen silinen (0 MB pencere/katman izi) saf AppKit + CoreGraphics durum paneli.
public final class StatusPanelController {
    private static let panelWidth: CGFloat = 364
    private static let panelHeight = Graphite.height

    private let monitor: PowerMonitor
    private var panel: EphemeralHUDPanel?
    private weak var dashboardView: DashboardCanvasView?
    private weak var anchorStatusButton: NSStatusBarButton?

    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var closeGeneration: UInt64 = 0
    private var lastAutoCloseTime: CFAbsoluteTime = 0
    private var isShowingSubmenu = false

    public var onVisibilityChanged: ((Bool) -> Void)?
    public var onCopyRequested: (() -> Void)?

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public init(monitor: PowerMonitor) {
        self.monitor = monitor
        _ = limitEvents
    }

    deinit {
        close()
    }

    public func toggleFromStatusBar(anchorButton: NSStatusBarButton?) {
        self.anchorStatusButton = anchorButton
        if isVisible {
            close(isAutoDismiss: false)
            return
        }
        // Dış tıklama kaynaklı otomatik kapanma ile aynı tıklama döngüsünde tekrar açılmasını engelle
        if CFAbsoluteTimeGetCurrent() - lastAutoCloseTime < 0.20 {
            return
        }
        open(anchorButton: anchorButton)
    }

    private lazy var limitEvents = ChargeLimitEvents { [weak self] in self?.refreshLimit() }
    private let limitQueue = DispatchQueue(label: "com.eso.pilgec.chargeLimit")
    private var readingLimit = false
    private var pendingLimit = false
    private var systemLimit: Int?

    func refreshLimit() {
        guard !readingLimit else { pendingLimit = true; return }
        readingLimit = true
        let onAC = monitor.latestSnapshot.externalConnected
        limitQueue.async { [weak self] in
            let value = SystemChargeLimit.read(onAC: onAC)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readingLimit = false
                if self.systemLimit != value {
                    self.systemLimit = value
                    self.dashboardView?.chargeLimit = value
                    self.dashboardView?.needsDisplay = true
                }
                if self.pendingLimit {
                    self.pendingLimit = false
                    self.refreshLimit()
                }
            }
        }
    }

    public func open(anchorButton: NSStatusBarButton?) {
        closeGeneration &+= 1
        self.anchorStatusButton = anchorButton

        refreshLimit()
        if let existing = panel {
            dashboardView?.chargeLimit = systemLimit
            positionPanel(existing, relativeTo: anchorButton)
            existing.makeKeyAndOrderFront(nil)
            installEventMonitors()
            monitor.setInteractivePanelVisible(true)
            refreshIfVisible()
            onVisibilityChanged?(true)
            return
        }

        let rect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight)
        let newPanel = EphemeralHUDPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isReleasedWhenClosed = false
        newPanel.isOpaque = false
        newPanel.appearance = NSAppearance(named: .darkAqua)
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.level = .popUpMenu
        newPanel.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        newPanel.isMovable = false
        newPanel.hidesOnDeactivate = false
        newPanel.acceptsMouseMovedEvents = true
        newPanel.onEscape = { [weak self] in
            self?.close()
        }

        let container = GraphiteSurface(frame: rect, card: false)
        let cards = Graphite.cards(width: rect.width)
        container.addSubview(GraphiteSurface(frame: cards.power, card: true))
        container.addSubview(GraphiteSurface(frame: cards.info, card: true))

        let canvas = DashboardCanvasView(frame: rect)
        canvas.wantsLayer = true
        canvas.chargeLimit = systemLimit
        canvas.snapshot = monitor.latestSnapshot
        canvas.historyValues = monitor.history.chronologicalValues
        canvas.sleepRecord = monitor.sleepTracker.lastRecord
        canvas.onSettingsClicked = { [weak self] anchorRect, hostView in
            guard let self = self else { return }
            self.isShowingSubmenu = true
            let menu = SettingsMenuHandler.shared.buildMenu()
            menu.popUp(positioning: nil, at: NSPoint(x: anchorRect.minX, y: anchorRect.maxY + 4), in: hostView)
            self.isShowingSubmenu = false
            self.refreshIfVisible()
        }
        canvas.onQuitClicked = {
            NSApp.terminate(nil)
        }

        container.addSubview(canvas)
        newPanel.contentView = container

        self.panel = newPanel
        self.dashboardView = canvas

        positionPanel(newPanel, relativeTo: anchorButton)
        newPanel.makeKeyAndOrderFront(nil)
        newPanel.invalidateShadow()
        installEventMonitors()

        monitor.setInteractivePanelVisible(true)
        onVisibilityChanged?(true)
    }

    public func close(isAutoDismiss: Bool = false) {
        removeEventMonitors()
        guard let activePanel = panel else { return }

        if isAutoDismiss {
            lastAutoCloseTime = CFAbsoluteTimeGetCurrent()
        }

        monitor.setInteractivePanelVisible(false)
        onVisibilityChanged?(false)

        activePanel.orderOut(nil)
        self.dashboardView = nil

        let expectedGen = closeGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self = self,
                  self.closeGeneration == expectedGen,
                  !(self.panel?.isVisible ?? false) else {
                return
            }
            self.panel = nil
        }
    }

    public func refreshIfVisible() {
        guard isVisible, let view = dashboardView else { return }
        view.snapshot = monitor.latestSnapshot
        view.historyValues = monitor.history.chronologicalValues
        view.sleepRecord = monitor.sleepTracker.lastRecord
        view.needsDisplay = true
    }

    private func positionPanel(_ targetPanel: NSPanel, relativeTo button: NSStatusBarButton?) {
        let size = targetPanel.frame.size
        guard let button = button, let btnWindow = button.window else {
            if let screen = NSScreen.main {
                let vf = screen.visibleFrame
                let origin = NSPoint(x: vf.maxX - size.width - 16, y: vf.maxY - size.height - 8)
                targetPanel.setFrameOrigin(origin)
            }
            return
        }

        let buttonInWindow = button.convert(button.bounds, to: nil)
        let buttonOnScreen = btnWindow.convertToScreen(buttonInWindow)
        let screen = btnWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var x = round(buttonOnScreen.midX - size.width * 0.5)
        x = max(visible.minX + 8, min(x, visible.maxX - size.width - 8))
        let y = max(visible.minY + 8, buttonOnScreen.minY - size.height - 6)

        targetPanel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func isMouseOnStatusButton(_ screenPoint: NSPoint) -> Bool {
        guard let btn = anchorStatusButton, let btnWindow = btn.window else {
            return false
        }
        let rectInWindow = btn.convert(btn.bounds, to: nil)
        let rectOnScreen = btnWindow.convertToScreen(rectInWindow).insetBy(dx: -4, dy: -4)
        return rectOnScreen.contains(screenPoint)
    }

    private func installEventMonitors() {
        removeEventMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self = self, !self.isShowingSubmenu else { return }
            let mouseScreen = NSEvent.mouseLocation
            // Üst menü çubuğundaki kendi düğmemize tıklandıysa burada kapatma; statusBarClicked temizce toggle yapacak!
            if self.isMouseOnStatusButton(mouseScreen) {
                return
            }
            if let activePanel = self.panel, activePanel.frame.contains(mouseScreen) {
                return
            }
            self.close(isAutoDismiss: true)
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.close()
                return nil
            }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" {
                self?.onCopyRequested?()
                return nil
            }
            return event
        }
    }

    private func removeEventMonitors() {
        if let gm = globalClickMonitor {
            NSEvent.removeMonitor(gm)
            globalClickMonitor = nil
        }
        if let lm = localKeyMonitor {
            NSEvent.removeMonitor(lm)
            localKeyMonitor = nil
        }
    }
}

// MARK: - Saf CoreGraphics Çizim Tuvali (AutoLayout yok, alt görünüm ağacı yok)

private final class DashboardCanvasView: NSView {
    override var isOpaque: Bool { false }
    private enum Palette {
        static let primary = NSColor(calibratedWhite: 0.97, alpha: 1.0)
        static let secondary = NSColor(calibratedWhite: 0.84, alpha: 1.0)
        static let tertiary = NSColor(calibratedWhite: 0.70, alpha: 1.0)
    }

    var snapshot = BatterySnapshot()
    var historyValues: [Float] = []
    var sleepRecord: SleepDrainRecord?
    var chargeLimit: Int?
    private var limitRow = NSRect.zero
    var onSettingsClicked: ((NSRect, NSView) -> Void)?
    var onQuitClicked: (() -> Void)?

    private enum ActionButtonID {
        case limit, settings, quit
    }

    private var settingsButtonRect: NSRect = .zero
    private var quitButtonRect: NSRect = .zero
    private var hoveredButton: ActionButtonID?
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef {
            removeTrackingArea(old)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let next: ActionButtonID?
        if limitRow.contains(pt) { next = .limit }
        else if settingsButtonRect.contains(pt) { next = .settings }
        else if quitButtonRect.contains(pt) { next = .quit }
        else { next = nil }

        if next != hoveredButton {
            hoveredButton = next
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredButton != nil {
            hoveredButton = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if limitRow.contains(pt) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        } else if settingsButtonRect.contains(pt) {
            onSettingsClicked?(settingsButtonRect, self)
        } else if quitButtonRect.contains(pt) {
            onQuitClicked?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            drawDashboard()
        }
    }

    private func drawDashboard() {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width
        let pad = Graphite.pad
        let inset = Graphite.inset
        let (powerCard, infoCard) = Graphite.cards(width: w)

        let pctString = "%\(snapshot.percentage)"
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .bold)
        pctString.draw(
            at: NSPoint(x: pad, y: pad),
            withAttributes: [.font: pctFont, .foregroundColor: Palette.primary]
        )

        // Sağ üstte ana anlık Watt rozeti
        let heroWattStr = BatteryFormatter.wattsSpaced(snapshot.primaryActiveWatts, signed: false)
        let heroSubLabel = snapshot.externalConnected ? "Adaptörden Çekilen" : "Anlık Pil Tüketimi"
        let heroFont = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .semibold)
        let accentColor = accentColorForState(snapshot.flowState, pct: snapshot.percentage)

        let limit = chargeLimit.flatMap { $0 < 100 ? $0 : nil }
        if let target = limit {
            let label = "Sınır %\(target)"
            let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            let size = label.size(withAttributes: [.font: font])
            let x = pad + pctString.size(withAttributes: [.font: pctFont]).width + 8
            let pill = NSRect(x: x, y: pad + 8, width: ceil(size.width) + 14, height: 20)
            accentColor.withAlphaComponent(0.15).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 10, yRadius: 10).fill()
            label.draw(at: NSPoint(x: pill.minX + 7, y: pill.midY - size.height / 2),
                       withAttributes: [.font: font, .foregroundColor: Palette.primary])
        }

        let heroSize = heroWattStr.size(withAttributes: [.font: heroFont])
        heroWattStr.draw(
            at: NSPoint(x: w - pad - heroSize.width, y: pad + 2),
            withAttributes: [.font: heroFont, .foregroundColor: accentColor]
        )

        let subFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        let subSize = heroSubLabel.size(withAttributes: [.font: subFont])
        heroSubLabel.draw(
            at: NSPoint(x: w - pad - subSize.width, y: pad + 26),
            withAttributes: [.font: subFont, .foregroundColor: Palette.secondary]
        )

        // Durum ve süre satırı (tek satıra sığması için dinamik font ölçekleme)
        let durationStr = BatteryFormatter.longDuration(minutes: snapshot.minutesRemaining, flowState: snapshot.flowState)
        let statusLine = "\(snapshot.flowState.statusTitle) · \(durationStr)"
        let maxStatusWidth = w - pad * 2
        var statusFontSize: CGFloat = 11.5
        var statusAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: statusFontSize, weight: .medium),
            .foregroundColor: Palette.secondary
        ]
        while statusFontSize > 9.0 && statusLine.size(withAttributes: statusAttrs).width > maxStatusWidth {
            statusFontSize -= 0.25
            statusAttrs[.font] = NSFont.systemFont(ofSize: statusFontSize, weight: .medium)
        }
        statusLine.draw(
            at: NSPoint(x: pad, y: pad + 39 + (11.5 - statusFontSize) * 0.5),
            withAttributes: statusAttrs
        )

        // İnce pil doluluk çubuğu
        let barRect = NSRect(x: pad, y: pad + Graphite.header + Graphite.gap, width: w - pad * 2, height: Graphite.bar)
        let barTrack = NSBezierPath(roundedRect: barRect, xRadius: 3.5, yRadius: 3.5)
        NSColor(calibratedWhite: 1.0, alpha: 0.16).setFill()
        barTrack.fill()

        let fillRatio = CGFloat(max(2, min(100, snapshot.percentage))) / 100.0
        let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: barRect.width * fillRatio, height: barRect.height)
        let barFill = NSBezierPath(roundedRect: fillRect, xRadius: 3.5, yRadius: 3.5)
        accentColor.setFill()
        barFill.fill()
        if let target = limit {
            let x = (barRect.minX + barRect.width * CGFloat(target) / 100).rounded()
            let tick = NSRect(x: x - 1, y: barRect.minY - 2, width: 2, height: barRect.height + 4)
            Palette.primary.setFill()
            NSBezierPath(roundedRect: tick, xRadius: 1, yRadius: 1).fill()
        }

        // 2) CANLI WATT KIRILIMI + MİNİ GRAFİK KARTI

        let colW = (powerCard.width - 2 * inset) / 3.0
        let colY = powerCard.minY + inset

        let adapterVal = snapshot.externalConnected
            ? BatteryFormatter.wattsSpaced(snapshot.adapterInputWatts, signed: false)
            : "—"
        let adapterDetail = snapshot.externalConnected && snapshot.adapterVoltageV > 0.1
            ? String(format: "%.1fV · %.2fA", snapshot.adapterVoltageV, snapshot.adapterCurrentA)
            : "Takılı Değil"

        let battVal = BatteryFormatter.wattsSpaced(snapshot.batteryFlowWatts, signed: true)
        let battDetail = String(format: "%.2fV · %+.2fA", snapshot.batteryVoltageV, snapshot.batteryAmperageA)
        let battColor: NSColor = snapshot.batteryFlowWatts > 0.25
            ? .systemGreen
            : (snapshot.batteryFlowWatts < -0.25 ? .systemOrange : Palette.primary)

        let sysVal = BatteryFormatter.wattsSpaced(snapshot.systemLoadWatts, signed: false)
        let sysDetail = "Mac Yükü"

        drawMetricColumn(
            in: NSRect(x: powerCard.minX + inset, y: colY, width: colW, height: 54),
            title: "ADAPTÖR",
            value: adapterVal,
            detail: adapterDetail,
            valueColor: Palette.primary
        )
        drawMetricColumn(
            in: NSRect(x: powerCard.minX + inset + colW, y: colY, width: colW, height: 54),
            title: "PİL AKIŞI",
            value: battVal,
            detail: battDetail,
            valueColor: battColor
        )
        drawMetricColumn(
            in: NSRect(x: powerCard.minX + inset + colW * 2, y: colY, width: colW, height: 54),
            title: "SİSTEM",
            value: sysVal,
            detail: sysDetail,
            valueColor: .systemBlue
        )

        let dividerY = colY + 58
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(0.5)
        ctx.move(to: CGPoint(x: powerCard.minX + inset, y: dividerY))
        ctx.addLine(to: CGPoint(x: powerCard.maxX - inset, y: dividerY))
        ctx.strokePath()
        ctx.restoreGState()

        let sparkRect = NSRect(x: powerCard.minX + inset, y: dividerY + 20, width: powerCard.width - 2 * inset, height: 44)
        drawSparkline(in: sparkRect, values: historyValues, color: accentColor, ctx: ctx)

        // 3) PİL SAĞLIĞI VE DONANIM KARTI

        var rowY = infoCard.minY + inset
        let rowStep: CGFloat = 25

        let healthStr = String(format: "%%%.1f (%d / %d mAh)", snapshot.healthPercent, snapshot.maxCapacityMAH, snapshot.designCapacityMAH)
        drawInfoRow(y: rowY, leftX: infoCard.minX + inset, rightX: infoCard.maxX - inset, label: "Pil Sağlığı", value: healthStr)
        rowY += rowStep

        let capStr = String(format: "%d mAh (~%.1f / %.1f Wh)", snapshot.currentCapacityMAH, snapshot.estimatedCurrentEnergyWh, snapshot.estimatedMaxEnergyWh)
        drawInfoRow(y: rowY, leftX: infoCard.minX + inset, rightX: infoCard.maxX - inset, label: "Doluluk Miktarı", value: capStr)
        rowY += rowStep

        let cycleStr = "\(snapshot.cycleCount) / \(snapshot.designCycleCount) döngü"
        drawInfoRow(y: rowY, leftX: infoCard.minX + inset, rightX: infoCard.maxX - inset, label: "Şarj Döngüsü", value: cycleStr)
        rowY += rowStep

        let tempText: String
        let tempColor: NSColor
        if let t = snapshot.temperatureC {
            if let minT = snapshot.minTemperatureC, let maxT = snapshot.maxTemperatureC {
                tempText = String(format: "%.1f °C  (Min %.0f° · Maks %.0f°)", t, minT, maxT)
            } else {
                tempText = String(format: "%.1f °C", t)
            }
            if t >= 42.0 { tempColor = .systemRed }
            else if t >= 37.0 { tempColor = .systemOrange }
            else { tempColor = Palette.primary }
        } else {
            tempText = "—"
            tempColor = Palette.secondary
        }
        drawInfoRow(y: rowY, leftX: infoCard.minX + inset, rightX: infoCard.maxX - inset, label: "Pil Sıcaklığı", value: tempText, valueColor: tempColor)
        rowY += rowStep

        let adapterSummary: String
        if snapshot.externalConnected {
            let name = snapshot.adapterName ?? "Harici Güç Adaptörü"
            if let rated = snapshot.adapterRatedWatts {
                adapterSummary = "\(name) (\(rated)W)"
            } else {
                adapterSummary = name
            }
        } else {
            adapterSummary = "Adaptör Takılı Değil"
        }
        drawInfoRow(y: rowY, leftX: infoCard.minX + inset, rightX: infoCard.maxX - inset, label: "Güç Kaynağı", value: adapterSummary)
        rowY += rowStep
        limitRow = NSRect(x: infoCard.minX + 8, y: rowY - 5, width: infoCard.width - 16, height: rowStep)
        let limitText = chargeLimit.map { $0 == 100 ? "Kapalı (%100)" : "%\($0)" } ?? "Okunamadı"
        drawInfoRow(y: rowY, leftX: infoCard.minX + inset, rightX: infoCard.maxX - inset,
                    label: "Şarj Sınırı ↗", value: limitText,
                    valueColor: hoveredButton == .limit ? accentColor : Palette.primary)
        rowY += rowStep

        let sleepText: String
        let sleepColor: NSColor
        if let rec = sleepRecord {
            sleepText = rec.formattedSummary
            if rec.chargedDuringSleep {
                sleepColor = .systemTeal
            } else {
                let loss = rec.startPercentage - rec.endPercentage
                if loss >= 5 { sleepColor = .systemOrange }
                else if loss == 0 { sleepColor = .systemGreen }
                else { sleepColor = Palette.primary }
            }
        } else {
            sleepText = "Henüz kayıt yok"
            sleepColor = Palette.tertiary
        }
        drawInfoRow(y: rowY, leftX: infoCard.minX + inset, rightX: infoCard.maxX - inset, label: "Son Uyku Kaçağı", value: sleepText, valueColor: sleepColor)

        // 4) ALT ÇUBUK: Sağda Eylem Düğmeleri, Solda Pembe Mesaj
        let footY = infoCard.maxY + Graphite.gap
        let btnH = Graphite.action
        let quitW: CGFloat = 42
        let setW: CGFloat = 56
        let gap: CGFloat = 5

        quitButtonRect = NSRect(x: w - pad - quitW, y: footY, width: quitW, height: btnH)
        settingsButtonRect = NSRect(x: quitButtonRect.minX - gap - setW, y: footY, width: setW, height: btnH)

        // Pembe yazı: tam sığacak şekilde dinamik font ölçümü
        let loveText = "Ensar Sudeyi çok seviyor."
        let pinkColor = NSColor(calibratedRed: 1.0, green: 0.36, blue: 0.64, alpha: 1.0)
        let maxTextWidth = max(80, settingsButtonRect.minX - pad - 10)
        var fontSize: CGFloat = 11.5
        var loveAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: pinkColor
        ]
        while fontSize > 9.0 && loveText.size(withAttributes: loveAttrs).width > maxTextWidth {
            fontSize -= 0.25
            loveAttrs[.font] = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        }
        let loveSize = loveText.size(withAttributes: loveAttrs)
        loveText.draw(
            at: NSPoint(x: pad, y: footY + (btnH - loveSize.height) * 0.5),
            withAttributes: loveAttrs
        )

        drawPillButton(rect: settingsButtonRect, title: "Ayarlar ▾", isHovered: hoveredButton == .settings)
        drawPillButton(rect: quitButtonRect, title: "Çıkış", isHovered: hoveredButton == .quit)
    }

    private func accentColorForState(_ state: PowerFlowState, pct: Int) -> NSColor {
        switch state {
        case .charging:
            return .systemGreen
        case .pluggedInFull, .pluggedInNotCharging:
            return .systemTeal
        case .discharging:
            if pct <= 20 { return .systemRed }
            if pct <= 35 { return .systemOrange }
            return .systemBlue
        }
    }

    private func drawSurface(_ rect: NSRect, radius: CGFloat, fill: NSColor, border: NSColor) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        border.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        fill.setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: pixel, dy: pixel),
                     xRadius: radius - pixel, yRadius: radius - pixel).fill()
    }

    private func drawMetricColumn(in rect: NSRect, title: String, value: String, detail: String, valueColor: NSColor) {
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: Palette.tertiary
        ]
        title.draw(at: NSPoint(x: rect.minX, y: rect.minY), withAttributes: titleAttrs)

        let valAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 14.5, weight: .semibold),
            .foregroundColor: valueColor
        ]
        value.draw(at: NSPoint(x: rect.minX, y: rect.minY + 15), withAttributes: valAttrs)

        let detAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: Palette.secondary
        ]
        detail.draw(at: NSPoint(x: rect.minX, y: rect.minY + 35), withAttributes: detAttrs)
    }

    private func drawSparkline(in rect: NSRect, values: [Float], color: NSColor, ctx: CGContext) {
        let count = values.count
        let peak = max(values.max() ?? 1.0, 5.0)
        let minVal = values.min() ?? 0.0

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: Palette.tertiary
        ]
        "Son Ölçümler".draw(at: NSPoint(x: rect.minX, y: rect.minY - 15), withAttributes: labelAttrs)

        let rangeStr = String(format: "Min %.1fW · Tepe %.1fW", minVal, peak)
        let rSize = rangeStr.size(withAttributes: labelAttrs)
        rangeStr.draw(at: NSPoint(x: rect.maxX - rSize.width, y: rect.minY - 15), withAttributes: labelAttrs)

        ctx.saveGState()
        ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.18).cgColor)
        ctx.setLineWidth(0.6)
        ctx.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        ctx.strokePath()

        guard count >= 1 else {
            ctx.restoreGState()
            return
        }

        let ceiling = max(peak * 1.15, 10.0)
        var points: [CGPoint] = []
        points.reserveCapacity(max(2, count))

        if count == 1 {
            let norm = CGFloat(max(0, min(1, values[0] / ceiling)))
            let y = rect.maxY - norm * (rect.height - 4) - 2
            points.append(CGPoint(x: rect.minX, y: y))
            points.append(CGPoint(x: rect.maxX, y: y))
        } else {
            let stepX = rect.width / CGFloat(count - 1)
            for i in 0..<count {
                let norm = CGFloat(max(0, min(1, values[i] / ceiling)))
                let x = rect.minX + CGFloat(i) * stepX
                let y = rect.maxY - norm * (rect.height - 4) - 2
                points.append(CGPoint(x: x, y: y))
            }
        }

        let fillPath = CGMutablePath()
        fillPath.move(to: CGPoint(x: points[0].x, y: rect.maxY))
        for p in points {
            fillPath.addLine(to: p)
        }
        fillPath.addLine(to: CGPoint(x: points[points.count - 1].x, y: rect.maxY))
        fillPath.closeSubpath()

        ctx.addPath(fillPath)
        ctx.setFillColor(color.withAlphaComponent(0.16).cgColor)
        ctx.fillPath()

        let strokePath = CGMutablePath()
        strokePath.move(to: points[0])
        for i in 1..<points.count {
            strokePath.addLine(to: points[i])
        }
        ctx.addPath(strokePath)
        ctx.setStrokeColor(color.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1.6)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()

        ctx.restoreGState()
    }

    private func drawInfoRow(
        y: CGFloat,
        leftX: CGFloat,
        rightX: CGFloat,
        label: String,
        value: String,
        valueColor: NSColor = Palette.primary
    ) {
        let lblAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: Palette.secondary
        ]
        label.draw(at: NSPoint(x: leftX, y: y), withAttributes: lblAttrs)

        let valAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: valueColor
        ]
        let labelWidth = label.size(withAttributes: lblAttrs).width
        let maxValWidth = max(80, rightX - leftX - labelWidth - 12)
        var displayVal = value
        if displayVal.size(withAttributes: valAttrs).width > maxValWidth {
            while displayVal.count > 6 && (displayVal + "…").size(withAttributes: valAttrs).width > maxValWidth {
                displayVal.removeLast()
            }
            displayVal += "…"
        }
        let vSize = displayVal.size(withAttributes: valAttrs)
        displayVal.draw(at: NSPoint(x: rightX - vSize.width, y: y), withAttributes: valAttrs)
    }

    private func drawPillButton(rect: NSRect, title: String, isHovered: Bool) {
        drawSurface(rect, radius: 6, fill: isHovered ? Graphite.hover : Graphite.button,
                    border: Graphite.outline)

        let textColor: NSColor = isHovered ? Palette.primary : Palette.secondary
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: textColor
        ]
        let tSize = title.size(withAttributes: attrs)
        title.draw(
            at: NSPoint(x: rect.midX - tSize.width * 0.5, y: rect.midY - tSize.height * 0.5),
            withAttributes: attrs
        )
    }
}
