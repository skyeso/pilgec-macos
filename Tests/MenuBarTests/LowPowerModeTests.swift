import Foundation
import Testing
@testable import Pilgec

@Suite("Düşük Güç Modu")
@MainActor
struct LowPowerModeTests {
    @Test("Sistem bildirimi düğme ve menü çubuğuna aynı durumu iletir")
    func externalChange() {
        let center = NotificationCenter()
        var enabled = true
        let controller = LowPowerModeController(center: center, read: { enabled }, request: { _, _ in
            Issue.record("Sistem bildirimi bir komut çalıştırmamalı")
        })
        #expect(controller.state.enabled)
        var fills: [BatteryIcon.Fill] = []
        controller.onChange = { state in
            fills.append(BatteryIcon(percentage: 70, charging: false, lowPower: state.enabled).fill)
        }
        for newValue in [false, false, true] {
            enabled = newValue
            center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
            #expect(controller.state.enabled == newValue)
        }
        #expect(fills == [.normal, .lowPower])
    }

    @Test("Onay beklerken tekrar istek gönderilmez, iptalde eski durum korunur", arguments: [false, true])
    func toggle(_ initial: Bool) throws {
        let center = NotificationCenter()
        var enabled = initial
        var requests: [Bool] = []
        var finish: ((Bool) -> Void)?
        let controller = LowPowerModeController(center: center, read: { enabled }) { target, completion in
            requests.append(target)
            finish = completion
        }
        controller.toggle()
        controller.toggle()
        #expect(requests == [!initial])
        #expect(controller.state == .init(enabled: initial, pending: true))
        // AppleScript iptali sessizce bitirir, sistemin bildirdiği değer değişmez.
        let cancel = try #require(finish)
        cancel(true)
        #expect(controller.state == .init(enabled: initial))

        controller.toggle()
        enabled.toggle()
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        #expect(controller.state == .init(enabled: !initial, pending: true))
        let success = try #require(finish)
        success(true)
        #expect(controller.state == .init(enabled: !initial))
        controller.toggle()
        #expect(requests == [!initial, !initial, initial])
        let failure = try #require(finish)
        failure(false)
        #expect(controller.state == .init(enabled: !initial, failed: true))
    }

    @Test("Yetki yalnızca tek kullanıcı ve iki sabit pmset komutuyla sınırlı")
    func rule() {
        #expect(LowPowerAuthorization.rule(for: "ada.test-2")
                == "ada.test-2 ALL=(root) NOPASSWD: /usr/bin/pmset -a lowpowermode 0, /usr/bin/pmset -a lowpowermode 1")
        for name in ["", "ALL", "ADMINS", "root", "a b", "a,b", "%admin", "#0", "-a", "a\n", "a\nb",
                     "anna'","ada\"", "a;", "a\\", "a:b", "a*", "a$(id)", "a/../b", "a\u{0}b"] {
            #expect(LowPowerAuthorization.rule(for: name) == nil)
            #expect(LowPowerAuthorization.installScript(enabled: true, username: name) == nil)
        }
    }

    @Test("sudo -n yetkiliyse yönetici penceresi açılmaz", arguments: [false, true])
    func authorized(_ enabled: Bool) {
        var calls = 0
        let success = LowPowerAuthorization.apply(enabled: enabled, username: "ada", ruleExists: { true }) { path, args in
            calls += 1
            #expect(path == "/usr/bin/sudo")
            #expect(args == ["-n", "/usr/bin/pmset", "-a", "lowpowermode", enabled ? "1" : "0"])
            return (0, "")
        }
        #expect(success && calls == 1)
    }

    @Test("İlk yetki hatasında doğrulama, izinler, kurulum ve ardından istenen ayar", arguments: [false, true])
    func firstUse(_ enabled: Bool) throws {
        var calls: [String] = []
        let success = LowPowerAuthorization.apply(enabled: enabled, username: "ada", ruleExists: { false }) { path, args in
            calls.append(path)
            if path == "/usr/bin/sudo" { return (1, "sudo: a password is required") }
            #expect(args.first == "-e")
            #expect(args.last == LowPowerAuthorization.installScript(enabled: enabled, username: "ada"))
            return (0, "")
        }
        #expect(success)
        #expect(calls == ["/usr/bin/sudo", "/usr/bin/osascript"])
        let script = try #require(LowPowerAuthorization.installScript(enabled: enabled, username: "ada"))
        #expect(script.contains("with administrator privileges"))
        #expect(script.contains("on error number -128"))
        #expect(script.contains("/etc/sudoers.d/pilgec-lowpowermode"))
        var tail = script[...]
        for token in ["/usr/bin/mktemp", "/usr/bin/printf", "/usr/sbin/visudo -cf", "/usr/sbin/chown root:wheel",
                      "/bin/chmod 0440", "/bin/mv -n", "/usr/bin/pmset -a lowpowermode \(enabled ? 1 : 0)"] {
            let range = try #require(tail.range(of: token))
            tail = tail[range.upperBound...]
        }
    }

    @Test("Komut hatası, mevcut kural veya geçersiz hesap için tekrar onay istenmez")
    func failure() {
        for (error, installed, name) in [("pmset failed", false, "ada"), ("sudo: a password is required", true, "ada"),
                                         ("sudo: a password is required", false, "ALL")] {
            let success = LowPowerAuthorization.apply(enabled: true, username: name, ruleExists: { installed }) { path, _ in
                #expect(path == "/usr/bin/sudo")
                return (1, error)
            }
            #expect(!success)
        }
    }
}
