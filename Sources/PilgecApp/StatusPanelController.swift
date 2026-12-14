import AppKit
import PilgecCore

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
    private static let panelHeight: CGFloat = 434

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

    public func open(anchorButton: NSStatusBarButton?) {
        closeGeneration &+= 1
        self.anchorStatusButton = anchorButton

        if let existing = panel {
            positionPanel(existing, relativeTo: anchorButton)
            existing.makeKeyAndOrderFront(nil)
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
        // Sabit açık renkli metin paleti kullanıldığı için panel her zaman koyu görünmeli;
        // aksi halde açık görünümde açık bir materyal üzerinde beyaz yazı okunmaz olurdu.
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

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let container: NSView
        if reduceTransparency {
            let solid = NSView(frame: rect)
            solid.wantsLayer = true
            solid.layer?.cornerRadius = 14
            solid.layer?.masksToBounds = true
            solid.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
            container = solid
        } else {
            let effect = NSVisualEffectView(frame: rect)
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 14
            effect.layer?.masksToBounds = true
            container = effect
        }

        let canvas = DashboardCanvasView(frame: rect)
        canvas.snapshot = monitor.latestSnapshot
        canvas.historyValues = monitor.history.chronologicalValues
        canvas.onCopyClicked = { [weak self] in
            self?.onCopyRequested?()
        }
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
        let y = buttonOnScreen.minY - size.height - 6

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
                self?.dashboardView?.flashCopiedState()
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
    /// Panel, `.popover` + `.behindWindow` materyali ile arkasındaki masaüstünü örneklediği için
    /// arka plan sistem görünümünden bağımsız olarak koyu olabilir. Dinamik (labelColor vb.) renkler
    /// açık görünümde siyaha yakın çözüldüğünden okunmuyordu; bu yüzden sabit, yüksek kontrastlı
    /// açık tonlar kullanıyoruz.
    private enum Palette {
        static let primary = NSColor(calibratedWhite: 0.97, alpha: 1.0)
        static let secondary = NSColor(calibratedWhite: 0.84, alpha: 1.0)
        static let tertiary = NSColor(calibratedWhite: 0.70, alpha: 1.0)
        static let cardFill = NSColor(calibratedWhite: 0.0, alpha: 0.22)
    }

    var snapshot = BatterySnapshot()
    var historyValues: [Float] = []

    var onCopyClicked: (() -> Void)?
    var onSettingsClicked: ((NSRect, NSView) -> Void)?
    var onQuitClicked: (() -> Void)?

    private enum ActionButtonID {
        case copy, settings, quit
    }

    private var copyButtonRect: NSRect = .zero
    private var settingsButtonRect: NSRect = .zero
    private var quitButtonRect: NSRect = .zero
    private var hoveredButton: ActionButtonID?
    private var copiedFlash = false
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

    func flashCopiedState() {
        copiedFlash = true
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.copiedFlash = false
            self?.needsDisplay = true
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let next: ActionButtonID?
        if copyButtonRect.contains(pt) { next = .copy }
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
        if copyButtonRect.contains(pt) {
            onCopyClicked?()
            flashCopiedState()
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
        let pad: CGFloat = 14

        // Dış ince çerçeve
        let outerPath = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        NSColor.separatorColor.withAlphaComponent(0.55).setStroke()
        outerPath.lineWidth = 1.0
        outerPath.stroke()

        // 1) ÜST BÖLÜM: Yüzde, Durum ve Pil Çubuğu (y: 14..80)
        let pctString = "%\(snapshot.percentage)"
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .bold)
        pctString.draw(
            at: NSPoint(x: pad, y: 12),
            withAttributes: [.font: pctFont, .foregroundColor: Palette.primary]
        )

        // Sağ üstte ana anlık Watt rozeti
        let heroWattStr = BatteryFormatter.wattsSpaced(snapshot.primaryActiveWatts, signed: false)
        let heroSubLabel = snapshot.externalConnected ? "Adaptörden Çekilen" : "Anlık Pil Tüketimi"
        let heroFont = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .semibold)
        let accentColor = accentColorForState(snapshot.flowState, pct: snapshot.percentage)

        let heroSize = heroWattStr.size(withAttributes: [.font: heroFont])
        heroWattStr.draw(
            at: NSPoint(x: w - pad - heroSize.width, y: 15),
            withAttributes: [.font: heroFont, .foregroundColor: accentColor]
        )

        let subFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        let subSize = heroSubLabel.size(withAttributes: [.font: subFont])
        heroSubLabel.draw(
            at: NSPoint(x: w - pad - subSize.width, y: 39),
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
            at: NSPoint(x: pad, y: 50 + (11.5 - statusFontSize) * 0.5),
            withAttributes: statusAttrs
        )

        // İnce pil doluluk çubuğu (y: 73)
        let barRect = NSRect(x: pad, y: 73, width: w - pad * 2, height: 7)
        let barTrack = NSBezierPath(roundedRect: barRect, xRadius: 3.5, yRadius: 3.5)
        NSColor(calibratedWhite: 1.0, alpha: 0.16).setFill()
        barTrack.fill()

        let fillRatio = CGFloat(max(2, min(100, snapshot.percentage))) / 100.0
        let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: barRect.width * fillRatio, height: barRect.height)
        let barFill = NSBezierPath(roundedRect: fillRect, xRadius: 3.5, yRadius: 3.5)
        accentColor.setFill()
        barFill.fill()

        // 2) CANLI WATT KIRILIMI + MİNİ GRAFİK KARTI (y: 92..234)
        let powerCard = NSRect(x: pad, y: 92, width: w - pad * 2, height: 142)
        drawCardBackground(powerCard)

        let colW = (powerCard.width - 20) / 3.0
        let colY = powerCard.minY + 10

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
            in: NSRect(x: powerCard.minX + 10, y: colY, width: colW, height: 54),
            title: "ADAPTÖR",
            value: adapterVal,
            detail: adapterDetail,
            valueColor: Palette.primary
        )
        drawMetricColumn(
            in: NSRect(x: powerCard.minX + 10 + colW, y: colY, width: colW, height: 54),
            title: "PİL AKIŞI",
            value: battVal,
            detail: battDetail,
            valueColor: battColor
        )
        drawMetricColumn(
            in: NSRect(x: powerCard.minX + 10 + colW * 2, y: colY, width: colW, height: 54),
            title: "SİSTEM",
            value: sysVal,
            detail: sysDetail,
            valueColor: .systemBlue
        )

        let dividerY = powerCard.minY + 68
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(0.5)
        ctx.move(to: CGPoint(x: powerCard.minX + 10, y: dividerY))
        ctx.addLine(to: CGPoint(x: powerCard.maxX - 10, y: dividerY))
        ctx.strokePath()
        ctx.restoreGState()

        let sparkRect = NSRect(x: powerCard.minX + 10, y: dividerY + 20, width: powerCard.width - 20, height: 44)
        drawSparkline(in: sparkRect, values: historyValues, color: accentColor, ctx: ctx)

        // 3) PİL SAĞLIĞI VE DONANIM KARTI (y: 244..388)
        let infoCard = NSRect(x: pad, y: 244, width: w - pad * 2, height: 144)
        drawCardBackground(infoCard)

        var rowY = infoCard.minY + 10
        let rowStep: CGFloat = 25

        let healthStr = String(format: "%%%.1f (%d / %d mAh)", snapshot.healthPercent, snapshot.maxCapacityMAH, snapshot.designCapacityMAH)
        drawInfoRow(y: rowY, leftX: infoCard.minX + 12, rightX: infoCard.maxX - 12, label: "Pil Sağlığı", value: healthStr)
        rowY += rowStep

        let capStr = String(format: "%d mAh (~%.1f / %.1f Wh)", snapshot.currentCapacityMAH, snapshot.estimatedCurrentEnergyWh, snapshot.estimatedMaxEnergyWh)
        drawInfoRow(y: rowY, leftX: infoCard.minX + 12, rightX: infoCard.maxX - 12, label: "Doluluk Miktarı", value: capStr)
        rowY += rowStep

        let cycleStr = "\(snapshot.cycleCount) / \(snapshot.designCycleCount) döngü"
        drawInfoRow(y: rowY, leftX: infoCard.minX + 12, rightX: infoCard.maxX - 12, label: "Şarj Döngüsü", value: cycleStr)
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
        drawInfoRow(y: rowY, leftX: infoCard.minX + 12, rightX: infoCard.maxX - 12, label: "Pil Sıcaklığı", value: tempText, valueColor: tempColor)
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
        drawInfoRow(y: rowY, leftX: infoCard.minX + 12, rightX: infoCard.maxX - 12, label: "Güç Kaynağı", value: adapterSummary)

        // 4) ALT ÇUBUK: Sağda Eylem Düğmeleri, Solda Pembe Mesaj (y: 400..422)
        let footY: CGFloat = 400
        let btnH: CGFloat = 22
        let quitW: CGFloat = 42
        let setW: CGFloat = 56
        let copyW: CGFloat = copiedFlash ? 64 : 52
        let gap: CGFloat = 5

        quitButtonRect = NSRect(x: w - pad - quitW, y: footY, width: quitW, height: btnH)
        settingsButtonRect = NSRect(x: quitButtonRect.minX - gap - setW, y: footY, width: setW, height: btnH)
        copyButtonRect = NSRect(x: settingsButtonRect.minX - gap - copyW, y: footY, width: copyW, height: btnH)

        // Pembe yazı: tam sığacak şekilde dinamik font ölçümü
        let loveText = "Ensar Sudeyi çok seviyor."
        let pinkColor = NSColor(calibratedRed: 1.0, green: 0.36, blue: 0.64, alpha: 1.0)
        let maxTextWidth = max(80, copyButtonRect.minX - pad - 10)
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
            at: NSPoint(x: pad + 2, y: footY + (btnH - loveSize.height) * 0.5),
            withAttributes: loveAttrs
        )

        drawPillButton(rect: copyButtonRect, title: copiedFlash ? "Kopyalandı" : "Kopyala", isHovered: hoveredButton == .copy, highlight: copiedFlash)
        drawPillButton(rect: settingsButtonRect, title: "Ayarlar ▾", isHovered: hoveredButton == .settings, highlight: false)
        drawPillButton(rect: quitButtonRect, title: "Çıkış", isHovered: hoveredButton == .quit, highlight: false)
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

    private func drawCardBackground(_ rect: NSRect) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        Palette.cardFill.setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(0.4).setStroke()
        path.lineWidth = 0.75
        path.stroke()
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
        let maxValWidth = max(80, rightX - leftX - 96)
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

    private func drawPillButton(rect: NSRect, title: String, isHovered: Bool, highlight: Bool) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        if highlight {
            NSColor.systemGreen.withAlphaComponent(0.22).setFill()
        } else if isHovered {
            NSColor.white.withAlphaComponent(0.20).setFill()
        } else {
            NSColor.white.withAlphaComponent(0.10).setFill()
        }
        path.fill()

        let textColor: NSColor = highlight ? .systemGreen : (isHovered ? Palette.primary : Palette.secondary)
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
