import ChargeReader
import AppKit
import Darwin

final class ChargeLimitEvents {
    private var tokens: [Int32] = []
    private var observer: NSObjectProtocol?
    private var watches: [PreferenceWatch] = []

    init(_ changed: @escaping () -> Void) {
        for name in ["com.apple.system.powersources.source", "com.apple.system.powersources.percent",
                     "com.apple.powerui.smartchargestatuschanged", "com.apple.smartcharging.defaultschanged",
                     "com.apple.smartcharging.statechange", "com.apple.system.powersources.chargingtofulloverride"] {
            var token: Int32 = 0
            if notify_register_dispatch(name, &token, .main, { _ in changed() }) == 0 {
                tokens.append(token)
            }
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == "com.apple.systempreferences" { changed() }
        }
        watches = ["/Library/Preferences/com.apple.powerd.charging.plist",
                   NSHomeDirectory() + "/Library/Preferences/com.apple.batteryui.charging.mac.plist"]
            .map { PreferenceWatch($0, changed) }
    }

    deinit {
        for token in tokens { notify_cancel(token) }
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}

final class PreferenceWatch {
    private let path: String
    private let changed: () -> Void
    private var directory: DispatchSourceFileSystemObject?
    private var file: DispatchSourceFileSystemObject?
    private var inode: ino_t?

    init(_ path: String, _ changed: @escaping () -> Void) {
        self.path = path
        self.changed = changed
        // Parent events only rebind a replaced file. Ignore unrelated preference writes.
        directory = watch((path as NSString).deletingLastPathComponent) { [weak self] in
            self?.bind()
        }
        bind(initial: true)
    }

    private func bind(initial: Bool = false) {
        var info = stat()
        let current = stat(path, &info) == 0 ? info.st_ino : nil
        guard current != inode else { return }
        file?.cancel()
        inode = current
        file = current == nil ? nil : watch(path) { [weak self] in
            self?.bind(initial: true)
            self?.changed()
        }
        if !initial { changed() }
    }

    private func watch(_ path: String, _ handler: @escaping () -> Void) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler(handler: handler)
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    deinit { file?.cancel(); directory?.cancel() }
}
