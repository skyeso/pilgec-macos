import AppKit

let showPanelNotification = Notification.Name("com.eso.pilgec.showPanel")
let currentPID = ProcessInfo.processInfo.processIdentifier

// Tekil örnek (single-instance) koruması: Zaten çalışıyorsa mevcut örneğin panelini aç ve çık.
if let bundleID = Bundle.main.bundleIdentifier {
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        .filter { $0.processIdentifier != currentPID }
    if let existing = others.first {
        DistributedNotificationCenter.default().postNotificationName(
            showPanelNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        existing.activate(options: [])
        exit(0)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
