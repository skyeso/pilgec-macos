import AppKit
import PilgecCore
import Testing
@testable import Pilgec

@Suite("PowerUI şarj sınırı")
struct ChargeLimitTests {
    typealias Reading = SystemChargeLimit.Reading

    // Her testin kendi tercih alanı ve PowerUI benzetimi var. Donanıma yazılmaz.
    private final class Fixture {
        let domain = "PilgecTests.ChargeLimit." + UUID().uuidString
        let defaults: UserDefaults
        var state: Reading
        var savedAtStart: Int?
        var starts = 0
        var writes: [Int] = []
        var rejection: String?
        var actualTarget: Int?
        var delay = false
        var delayedState: Reading?

        init(limit: Int = 85) {
            defaults = UserDefaults(suiteName: domain)!
            state = Reading(manual: limit, rawMode: limit == 100 ? 0 : 1)
        }

        deinit { defaults.removePersistentDomain(forName: domain) }

        func makeStore() -> SystemChargeLimit {
            let client = SystemChargeLimit.Client(
                read: { self.state },
                start: { expected in
                    self.starts += 1
                    self.savedAtStart = self.makeStore().savedLimit
                    guard self.state.matches(expected) else { return "Sınır değişti" }
                    if let error = self.rejection { return error }
                    self.state = Reading(manual: 100, rawMode: 3)
                    return nil
                },
                set: { target, current, temporary in
                    #expect(self.state.limit == current)
                    #expect((self.state.mode == .temporary) == temporary)
                    self.writes.append(target)
                    if let error = self.rejection { return error }
                    let result = self.actualTarget ?? target
                    let next = Reading(manual: result, rawMode: result == 100 ? 0 : 1)
                    if self.delay { self.delayedState = next } else { self.state = next }
                    return nil
                },
                wait: { _ in
                    if let update = self.delayedState {
                        self.state = update
                        self.delayedState = nil
                    }
                }
            )
            return SystemChargeLimit(defaults: defaults, client: client)
        }
    }

    @Test("Geçici %100 öncesi sınır kaydedilir, yeni oturumda aynı sayıya dönülür", arguments: [80, 85, 90, 95])
    func restore(_ limit: Int) throws {
        let fixture = Fixture(limit: limit)
        let snapshot = BatterySnapshot(percentage: 79, externalConnected: true)
        let store = fixture.makeStore()
        var session = FullChargeSession()
        session.observe(store.read(onAC: true))
        let startRequest = session.begin(for: snapshot)
        let start = try #require(startRequest)
        let started = store.change(start, onAC: true)
        #expect(fixture.savedAtStart == limit)
        #expect(started.error == nil)
        #expect(started.reading.limit == 100)
        let startedConfirmed = session.complete(accepted: true, with: started.reading)
        #expect(startedConfirmed)
        let reopened = fixture.makeStore()
        #expect(reopened.savedLimit == limit)
        var resumed = FullChargeSession()
        resumed.observe(reopened.read(onAC: true))
        #expect(resumed.row(for: snapshot) == .active)
        let operationRequest = resumed.begin(for: snapshot)
        let operation = try #require(operationRequest)
        #expect(operation == .restore)
        fixture.delay = true
        let result = reopened.change(operation, onAC: true)
        #expect(result.error == nil)
        let resultConfirmed = resumed.complete(accepted: true, with: result.reading)
        #expect(resultConfirmed)
        #expect(fixture.writes == [limit])
        #expect(resumed.displayedLimit == limit)
        #expect(reopened.savedLimit == nil)
    }

    @Test("Fiş çekilince veya pil dolunca kaydedilen %85 geri yazılır", arguments: [true, false])
    func automatic(_ unplug: Bool) throws {
        let fixture = Fixture()
        let store = fixture.makeStore()
        let started = store.change(.start(85), onAC: true)
        var session = FullChargeSession()
        session.observe(started.reading)
        let end = BatterySnapshot(percentage: unplug ? 91 : 100, externalConnected: !unplug)
        if unplug {
            fixture.state = Reading(manual: 80, rawMode: 1)
            session.observe(store.read(onAC: false, finishing: session.shouldFinish(for: end)))
        }
        let operationRequest = session.finishIfNeeded(for: end)
        let operation = try #require(operationRequest)
        let result = store.change(operation, onAC: !unplug, automatic: true)
        #expect(result.error == nil)
        let resultConfirmed = session.complete(accepted: true, with: result.reading)
        #expect(resultConfirmed)
        #expect(fixture.writes == [85])
        #expect(session.finishIfNeeded(for: end) == nil)
        #expect(store.savedLimit == nil)
    }

    @Test("Seçici beş hedefi uygular, %100 kalıcı olarak sınırı kaldırır", arguments: [80, 85, 90, 95, 100])
    @MainActor func selection(_ target: Int) throws {
        let fixture = Fixture(limit: target == 85 ? 90 : 85)
        let store = fixture.makeStore()
        var session = FullChargeSession()
        session.observe(store.read(onAC: true))
        let operationRequest = session.select(target)
        let operation = try #require(operationRequest)
        #expect(session.displayedLimit == target)
        #expect(session.select(95) == nil)
        let result = store.change(operation, onAC: true)
        #expect(result.error == nil)
        let resultConfirmed = session.complete(accepted: true, with: result.reading)
        #expect(resultConfirmed)
        #expect(session.reading.matches(target))
        #expect(session.displayedLimit == target)
        #expect(session.select(target) == nil)
        #expect(fixture.writes == [target])
        let menu = ChargeLimitMenu(reading: session.reading, error: nil, selectLimit: { _ in }, openSettings: {})
        #expect(menu.items.prefix(5).map(\.title) == ["%80", "%85", "%90", "%95", "%100"])
        #expect(menu.items.filter { $0.state == .on }.map(\.tag) == [target])
        #expect(menu.items[5].isSeparatorItem)
        #expect(menu.items.last?.title == "Pil Ayarlarını Aç…")
    }

    @Test("Geçici %100 sırasında kalıcı seçim eski hedefe otomatik dönüşü iptal eder", arguments: [90, 100])
    func replaceTemporary(_ target: Int) throws {
        let fixture = Fixture()
        let store = fixture.makeStore()
        var session = FullChargeSession()
        session.observe(store.change(.start(85), onAC: true).reading)
        let operationRequest = session.select(target)
        let operation = try #require(operationRequest)
        let result = store.change(operation, onAC: true)
        let resultConfirmed = session.complete(accepted: true, with: result.reading)
        #expect(resultConfirmed)
        #expect(store.savedLimit == nil)
        #expect(fixture.writes == [target])
        #expect(session.finishIfNeeded(for: BatterySnapshot(percentage: 100, externalConnected: true)) == nil)
    }

    @Test("Yetki reddi ve yanlış %80 dönüşü başarı sayılmaz", arguments: [true, false])
    func failedRestore(_ denied: Bool) throws {
        let fixture = Fixture()
        let store = fixture.makeStore()
        var session = FullChargeSession()
        session.observe(store.change(.start(85), onAC: true).reading)
        if denied { fixture.rejection = "setMCLLimit:error: — izin yok" }
        else { fixture.actualTarget = 80 }
        let end = BatterySnapshot(percentage: 100, externalConnected: true)
        let operationRequest = session.finishIfNeeded(for: end)
        let operation = try #require(operationRequest)
        let result = store.change(operation, onAC: true, automatic: true)
        #expect(result.error != nil)
        if denied { #expect(result.error == fixture.rejection) }
        let resultConfirmed = session.complete(accepted: result.error == nil, with: result.reading)
        #expect(!resultConfirmed)
        #expect(session.displayedLimit == (denied ? 100 : 80))
        #expect(session.finishIfNeeded(for: end) == nil)
        #expect(fixture.writes == [85])
    }

    @Test("Sayısal seçim reddedilirse rozet ve çizgi doğrulanmış sınıra döner")
    func rejectedSelection() throws {
        let fixture = Fixture()
        fixture.rejection = "setMCLLimit:error: — izin yok"
        let store = fixture.makeStore()
        var session = FullChargeSession()
        session.observe(store.read(onAC: true))
        let request = session.select(95)
        let operation = try #require(request)
        #expect(session.displayedLimit == 95)
        let result = store.change(operation, onAC: true)
        #expect(result.error == fixture.rejection)
        let confirmed = session.complete(accepted: result.error == nil, with: result.reading)
        #expect(!confirmed)
        #expect(session.displayedLimit == 85)
        #expect(fixture.writes == [95])
    }

    @Test("Eski ölçüm, reddedilen başlangıç ve yabancı geçici işlem sayı yazdırmaz")
    func staleAndExternal() {
        let fixture = Fixture()
        let store = fixture.makeStore()
        #expect(store.change(.start(90), onAC: true).error != nil)
        #expect(store.change(.start(85), onAC: false).error != nil)
        #expect(store.change(.select(87), onAC: true).error != nil)
        #expect(fixture.starts == 0)
        fixture.rejection = "İzin yok"
        #expect(store.change(.start(85), onAC: true).error != nil)
        #expect(store.savedLimit == nil)
        fixture.state = Reading(manual: 100, rawMode: 3)
        #expect(store.change(.restore, onAC: true).error != nil)
        #expect(fixture.writes.isEmpty)
    }
}
