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
    static let topAppsRowStep: CGFloat = 21

    static func topAppsCardHeight(for itemCount: Int) -> CGFloat {
        let visibleRows = max(1, min(5, itemCount))
        return 35 + CGFloat(visibleRows) * topAppsRowStep
    }

    static func cards(width: CGFloat, topAppCount: Int) -> (power: NSRect, info: NSRect, apps: NSRect) {
        let cardWidth = width - 2 * pad
        let powerRect = NSRect(x: pad, y: pad + header + bar + 2 * gap, width: cardWidth, height: power)
        let infoRect = NSRect(x: pad, y: powerRect.maxY + gap, width: cardWidth, height: info)
        let appsRect = NSRect(x: pad, y: infoRect.maxY + gap, width: cardWidth, height: topAppsCardHeight(for: topAppCount))
        return (powerRect, infoRect, appsRect)
    }

    static func totalHeight(width: CGFloat = 364, topAppCount: Int) -> CGFloat {
        let layout = cards(width: width, topAppCount: topAppCount)
        return layout.apps.maxY + gap + action + pad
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

    private let monitor: PowerMonitor
    private let topAppsMonitor = TopAppsMonitor()
    private var latestTopApps: [TopConsumerApp] = []
    private var hasCompletedTopAppsSample = false

    private var panel: EphemeralHUDPanel?
    private weak var dashboardView: DashboardCanvasView?
    private weak var appsCardSurface: GraphiteSurface?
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

    private lazy var limitEvents = ChargeLimitEvents { [weak self] in self?.refreshLimit() }
    private let limitQueue = DispatchQueue(label: "com.eso.pilgec.chargeLimit")
    private var readingLimit = false
    private var pendingLimit = false
    private var systemLimit: Int?

    public init(monitor: PowerMonitor) {
        self.monitor = monitor
        _ = limitEvents
        self.topAppsMonitor.onUpdate = { [weak self] apps in
            guard let self = self else { return }
            self.latestTopApps = apps
            self.hasCompletedTopAppsSample = true
            guard self.isVisible, let view = self.dashboardView else { return }
            view.hasCompletedTopAppsSample = true
            view.topApps = apps
            self.updatePanelHeightIfNeeded()
            view.needsDisplay = true
        }
    }

    deinit {
        close()
    }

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

    public func toggleFromStatusBar(anchorButton: NSStatusBarButton?) {
        self.anchorStatusButton = anchorButton
        if isVisible {
            close(isAutoDismiss: false)
            return
        }
        if CFAbsoluteTimeGetCurrent() - lastAutoCloseTime < 0.20 {
            return
        }
        open(anchorButton: anchorButton)
    }

    public func open(anchorButton: NSStatusBarButton?) {
        closeGeneration &+= 1
        self.anchorStatusButton = anchorButton

        refreshLimit()
        if let existing = panel {
            latestTopApps = []
            hasCompletedTopAppsSample = false
            dashboardView?.chargeLimit = systemLimit
            updatePanelHeightIfNeeded(targetPanel: existing)
            positionPanel(existing, relativeTo: anchorButton)
            existing.makeKeyAndOrderFront(nil)
            installEventMonitors()
            monitor.setInteractivePanelVisible(true)
            topAppsMonitor.start()
            refreshIfVisible()
            onVisibilityChanged?(true)
            return
        }

        latestTopApps = []
        hasCompletedTopAppsSample = false
        let initialHeight = Graphite.totalHeight(width: Self.panelWidth, topAppCount: 0)
        let rect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: initialHeight)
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
        newPanel.allowsToolTipsWhenApplicationIsInactive = true
        newPanel.onEscape = { [weak self] in
            self?.close()
        }

        let container = GraphiteSurface(frame: rect, card: false)
        let cards = Graphite.cards(width: rect.width, topAppCount: 0)
        container.addSubview(GraphiteSurface(frame: cards.power, card: true))
        container.addSubview(GraphiteSurface(frame: cards.info, card: true))
        let appsSurface = GraphiteSurface(frame: cards.apps, card: true)
        container.addSubview(appsSurface)

        let canvas = DashboardCanvasView(frame: rect)
        canvas.wantsLayer = true
        canvas.chargeLimit = systemLimit
        canvas.snapshot = monitor.latestSnapshot
        canvas.historyValues = monitor.history.chronologicalValues
        canvas.sleepRecord = monitor.sleepTracker.lastRecord
        canvas.hasCompletedTopAppsSample = hasCompletedTopAppsSample
        canvas.topApps = latestTopApps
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
        self.appsCardSurface = appsSurface
        self.dashboardView = canvas

        positionPanel(newPanel, relativeTo: anchorButton)
        newPanel.makeKeyAndOrderFront(nil)
        newPanel.invalidateShadow()
        installEventMonitors()

        monitor.setInteractivePanelVisible(true)
        topAppsMonitor.start()
        onVisibilityChanged?(true)
    }

    public func close(isAutoDismiss: Bool = false) {
        topAppsMonitor.stop()
        latestTopApps = []
        hasCompletedTopAppsSample = false
        removeEventMonitors()
        guard let activePanel = panel else { return }

        if isAutoDismiss {
            lastAutoCloseTime = CFAbsoluteTimeGetCurrent()
        }

        monitor.setInteractivePanelVisible(false)
        onVisibilityChanged?(false)

        activePanel.orderOut(nil)
        self.dashboardView = nil
        self.appsCardSurface = nil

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
        view.chargeLimit = systemLimit
        view.snapshot = monitor.latestSnapshot
        view.historyValues = monitor.history.chronologicalValues
        view.sleepRecord = monitor.sleepTracker.lastRecord
        view.hasCompletedTopAppsSample = hasCompletedTopAppsSample
        view.topApps = latestTopApps
        updatePanelHeightIfNeeded()
        view.needsDisplay = true
    }

    private func updatePanelHeightIfNeeded(targetPanel: NSPanel? = nil) {
        guard let activePanel = targetPanel ?? panel else { return }
        let desiredHeight = Graphite.totalHeight(width: Self.panelWidth, topAppCount: latestTopApps.count)
        let cards = Graphite.cards(width: Self.panelWidth, topAppCount: latestTopApps.count)
        appsCardSurface?.frame = cards.apps
        guard abs(activePanel.frame.height - desiredHeight) > 0.5 else { return }
        let newSize = NSSize(width: Self.panelWidth, height: desiredHeight)
        activePanel.contentView?.frame = NSRect(origin: .zero, size: newSize)
        dashboardView?.frame = NSRect(origin: .zero, size: newSize)
        activePanel.setContentSize(newSize)
        activePanel.invalidateShadow()
        positionPanel(activePanel, relativeTo: anchorStatusButton)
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
    override var isOpaque: Bool { false }
    override var isFlipped: Bool { true }

    private enum Palette {
        static let primary = NSColor(calibratedWhite: 0.97, alpha: 1.0)
        static let secondary = NSColor(calibratedWhite: 0.84, alpha: 1.0)
        static let tertiary = NSColor(calibratedWhite: 0.70, alpha: 1.0)
    }

    var snapshot = BatterySnapshot()
    var historyValues: [Float] = []
    var sleepRecord: SleepDrainRecord?
    var chargeLimit: Int?
    var hasCompletedTopAppsSample = false
    var topApps: [TopConsumerApp] = [] {
        didSet {
            syncTopAppToolTips()
        }
    }

    private var appIconCache: [String: NSImage] = [:]
    private var toolTipRowByTag: [NSView.ToolTipTag: Int] = [:]
    private var registeredToolTipRowCount: Int = 0

    var onCopyClicked: (() -> Void)?
    var onSettingsClicked: ((NSRect, NSView) -> Void)?
    var onQuitClicked: (() -> Void)?

    private enum ActionButtonID {
        case limit, copy, settings, quit
    }

    private var limitRow: NSRect = .zero
    private var copyButtonRect: NSRect = .zero
    private var settingsButtonRect: NSRect = .zero
    private var quitButtonRect: NSRect = .zero
    private var hoveredButton: ActionButtonID?
    private var copiedFlash = false
    private var trackingAreaRef: NSTrackingArea?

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
        syncTopAppToolTips(forceRebuild: true)
    }

    private func topAppRowRect(at index: Int) -> NSRect {
        let cards = Graphite.cards(width: bounds.width, topAppCount: topApps.count)
        let appsCard = cards.apps
        let itemY = appsCard.minY + 31 + CGFloat(index) * Graphite.topAppsRowStep
        return NSRect(x: appsCard.minX + 8, y: itemY - 2, width: appsCard.width - 16, height: 20)
    }

    private func syncTopAppToolTips(forceRebuild: Bool = false) {
        let targetCount = min(5, topApps.count)
        guard forceRebuild || targetCount != registeredToolTipRowCount else {
            return
        }
        removeAllToolTips()
        toolTipRowByTag.removeAll(keepingCapacity: true)
        registeredToolTipRowCount = targetCount
        for idx in 0..<targetCount {
            let tag = addToolTip(topAppRowRect(at: idx), owner: self, userData: nil)
            toolTipRowByTag[tag] = idx
        }
    }

    @objc(view:stringForToolTip:point:userData:)
    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        guard let idx = toolTipRowByTag[tag], idx >= 0, idx < topApps.count else {
            return ""
        }
        return topApps[idx].toolTip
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
        if limitRow.contains(pt) { next = .limit }
        else if copyButtonRect.contains(pt) { next = .copy }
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
        } else if copyButtonRect.contains(pt) {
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
        let pad = Graphite.pad
        let inset = Graphite.inset
        let (powerCard, infoCard, appsCard) = Graphite.cards(width: w, topAppCount: topApps.count)

        // 1) ÜST BÖLÜM: Yüzde, Şarj Sınırı Rozeti, Watt ve Pil Çubuğu
        let pctString = "%\(snapshot.percentage)"
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .bold)
        pctString.draw(
            at: NSPoint(x: pad, y: pad),
            withAttributes: [.font: pctFont, .foregroundColor: Palette.primary]
        )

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

        // 4) EN ÇOK TÜKETENLER / ENERJİ ETKİSİ KARTI (dinamik yükseklik)
        drawTopAppsCard(in: appsCard, ctx: ctx)

        // 5) ALT ÇUBUK: Sağda Eylem Düğmeleri, Solda Pembe Mesaj
        let footY = appsCard.maxY + Graphite.gap
        let btnH = Graphite.action
        let quitW: CGFloat = 42
        let setW: CGFloat = 56
        let copyW: CGFloat = copiedFlash ? 64 : 52
        let gap: CGFloat = 5

        quitButtonRect = NSRect(x: w - pad - quitW, y: footY, width: quitW, height: btnH)
        settingsButtonRect = NSRect(x: quitButtonRect.minX - gap - setW, y: footY, width: setW, height: btnH)
        copyButtonRect = NSRect(x: settingsButtonRect.minX - gap - copyW, y: footY, width: copyW, height: btnH)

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
            at: NSPoint(x: pad, y: footY + (btnH - loveSize.height) * 0.5),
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

    private func drawTopAppsCard(in card: NSRect, ctx: CGContext) {
        let inset = Graphite.inset
        let leftX = card.minX + inset
        let rightX = card.maxX - inset

        let headerAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: Palette.secondary
        ]
        "En Çok Tüketenler".draw(at: NSPoint(x: leftX, y: card.minY + 7), withAttributes: headerAttrs)

        let subHeaderAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: Palette.tertiary
        ]
        let colLabel = "ENERJİ ETKİSİ"
        let colSize = colLabel.size(withAttributes: subHeaderAttrs)
        colLabel.draw(at: NSPoint(x: rightX - colSize.width, y: card.minY + 8), withAttributes: subHeaderAttrs)

        let divY = card.minY + 25
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.40).cgColor)
        ctx.setLineWidth(0.5)
        ctx.move(to: CGPoint(x: leftX, y: divY))
        ctx.addLine(to: CGPoint(x: rightX, y: divY))
        ctx.strokePath()
        ctx.restoreGState()

        guard !topApps.isEmpty else {
            let emptyAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.0, weight: .regular),
                .foregroundColor: Palette.tertiary
            ]
            let msg = hasCompletedTopAppsSample ? "Önemli ölçüde enerji kullanan uygulama yok" : "Ölçülüyor…"
            let mSize = msg.size(withAttributes: emptyAttrs)
            msg.draw(
                at: NSPoint(x: card.midX - mSize.width * 0.5, y: divY + (card.maxY - divY - mSize.height) * 0.5),
                withAttributes: emptyAttrs
            )
            return
        }

        let rowStep = Graphite.topAppsRowStep
        var itemY = card.minY + 31

        for item in topApps.prefix(5) {
            let icon = cachedAppIcon(for: item.iconPath)
            let iconRect = NSRect(x: leftX, y: itemY, width: 16, height: 16)
            icon.draw(
                in: iconRect,
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high]
            )

            let scoreStr = String(format: "%.1f", item.energyImpact)
            let scoreColor: NSColor
            if item.energyImpact >= 35.0 {
                scoreColor = .systemOrange
            } else if item.energyImpact >= 8.0 {
                scoreColor = Palette.primary
            } else {
                scoreColor = Palette.secondary
            }
            let scoreAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .medium),
                .foregroundColor: scoreColor
            ]
            let scoreSize = scoreStr.size(withAttributes: scoreAttrs)
            let pctX = rightX - scoreSize.width
            scoreStr.draw(
                at: NSPoint(x: pctX, y: itemY + (16.0 - scoreSize.height) * 0.5),
                withAttributes: scoreAttrs
            )

            let nameX = leftX + 22
            let maxNameWidth = max(60, pctX - nameX - 10)
            let nameAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .regular),
                .foregroundColor: Palette.primary
            ]
            var displayName = item.name
            if displayName.size(withAttributes: nameAttrs).width > maxNameWidth {
                while displayName.count > 4 && (displayName + "…").size(withAttributes: nameAttrs).width > maxNameWidth {
                    displayName.removeLast()
                }
                displayName += "…"
            }
            let nameSize = displayName.size(withAttributes: nameAttrs)
            displayName.draw(
                at: NSPoint(x: nameX, y: itemY + (16.0 - nameSize.height) * 0.5),
                withAttributes: nameAttrs
            )

            itemY += rowStep
        }
    }

    private func cachedAppIcon(for path: String) -> NSImage {
        let cacheKey = path.isEmpty ? "__fallback__" : path
        if let existing = appIconCache[cacheKey] {
            return existing
        }
        let resolved: NSImage
        if !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            let raw = NSWorkspace.shared.icon(forFile: path)
            resolved = (raw.copy() as? NSImage) ?? Self.makeFallbackProcessIcon()
        } else {
            resolved = Self.makeFallbackProcessIcon()
        }
        resolved.size = NSSize(width: 16, height: 16)
        appIconCache[cacheKey] = resolved
        return resolved
    }

    private static func makeFallbackProcessIcon() -> NSImage {
        if let sym = NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                .applying(.init(paletteColors: [NSColor(calibratedWhite: 0.75, alpha: 1.0)]))
            let img = sym.withSymbolConfiguration(cfg) ?? sym
            return (img.copy() as? NSImage) ?? img
        }
        return NSImage(size: NSSize(width: 16, height: 16))
    }

    private func drawPillButton(rect: NSRect, title: String, isHovered: Bool, highlight: Bool) {
        let fill: NSColor
        let border: NSColor
        if highlight {
            fill = NSColor.systemGreen.withAlphaComponent(0.22)
            border = NSColor.systemGreen.withAlphaComponent(0.50)
        } else {
            fill = isHovered ? Graphite.hover : Graphite.button
            border = Graphite.outline
        }
        drawSurface(rect, radius: 6, fill: fill, border: border)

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
