import Foundation
import PilgecCore

private func assertTrue(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("TEST BAŞARISIZ: \(message)\n", stderr)
        exit(1)
    }
}

// 1) IOKit UInt64 ikinin tümleyeni işaretli mA/mW dönüşüm testi
let negativeBitPattern: UInt64 = 18446744073709548043 // -3573
let nsUnsigned = NSNumber(value: negativeBitPattern)
assertTrue(BatteryReader.signedInt64(nsUnsigned) == -3573, "UInt64 negatif bit deseni -3573 olarak çözülmeliydi")

let nsPositive = NSNumber(value: 5213)
assertTrue(BatteryReader.signedInt64(nsPositive) == 5213, "Pozitif NSNumber 5213 olmalıydı")

// 2) Sabit boyutlu halka tampon testi
var ring = PowerHistoryRingBuffer(capacity: 8)
for i in 1...10 {
    ring.append(Double(i))
}
assertTrue(ring.count == 8, "Halka tampon kapasitesi 8'de sabit kalmalı")
assertTrue(ring.chronologicalValues == [3, 4, 5, 6, 7, 8, 9, 10], "Kronolojik sıra [3..10] olmalı")

// 3) Üst bar görünüm biçimlendirme testleri
let chargingSnap = BatterySnapshot(
    percentage: 37,
    externalConnected: true,
    isCharging: true,
    adapterInputWatts: 67.71,
    batteryFlowWatts: 62.64,
    systemLoadWatts: 5.07,
    batteryVoltageV: 11.90,
    batteryAmperageA: 5.08,
    currentCapacityMAH: 2058,
    maxCapacityMAH: 6231,
    designCapacityMAH: 6249,
    cycleCount: 7,
    minutesRemaining: 108
)

assertTrue(chargingSnap.flowState == .charging, "Şarj durumu .charging olmalı")
assertTrue(
    BatteryFormatter.menuBarText(for: chargingSnap, mode: .wattAndPercent, showDecimal: true) == "67.7W · %37",
    "Watt + Yüzde metni '67.7W · %37' olmalıydı"
)
assertTrue(
    BatteryFormatter.menuBarText(for: chargingSnap, mode: .percentAndWatt, showDecimal: false) == "%37 · 68W",
    "Yüzde + Watt metni '%37 · 68W' olmalıydı"
)
assertTrue(
    BatteryFormatter.menuBarText(for: chargingSnap, mode: .signedBatteryWatt, showDecimal: true) == "+62.6W",
    "İşaretli pil akışı '+62.6W' olmalıydı"
)
assertTrue(
    BatteryFormatter.menuBarText(for: chargingSnap, mode: .wattAndTime, showDecimal: true) == "67.7W · 1s 48d",
    "Watt + süre metni '67.7W · 1s 48d' olmalıydı"
)
assertTrue(
    BatteryFormatter.menuBarText(for: chargingSnap, mode: .percentAndTime, showDecimal: true) == "%37 · 1s 48d",
    "Yüzde + süre metni '%37 · 1s 48d' olmalıydı"
)

var testCal = Calendar(identifier: .gregorian)
testCal.timeZone = .current
let refDate = testCal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 18, minute: 58))!
assertTrue(
    BatteryFormatter.longDuration(minutes: 45, flowState: .charging, now: refDate) == "Dolmasına 45 dk (~19:43)",
    "Bugün dolum tahmini '(~19:43)' içermeliydi"
)
assertTrue(
    BatteryFormatter.longDuration(minutes: 941, flowState: .discharging, now: refDate) == "Kalan ~15 sa 41 dk (Yarın 10:39)",
    "Ertesi gün bitiş tahmini '(Yarın 10:39)' içermeliydi"
)

// 4) İkon aç/kapat güvenlik testi
let tempSuite = UserDefaults(suiteName: "com.eso.pilgec.tests")!
tempSuite.removePersistentDomain(forName: "com.eso.pilgec.tests")
let testSettings = AppSettings(defaults: tempSuite)
testSettings.setDisplayMode(.iconOnly)
assertTrue(testSettings.showMenuBarIcon == true, "Sadece ikon modunda ikon açık olmalı")
testSettings.setShowMenuBarIcon(false)
assertTrue(testSettings.showMenuBarIcon == false, "İkon kapatılabilmeli")
assertTrue(testSettings.displayMode == .wattOnly, "İkon kapatıldığında görünmez kalmamak için Sadece Watt moduna geçmeli")

// 5) Canlı okuyucu testi
let liveReader = BatteryReader()
let liveSnap = liveReader.readSnapshot()
assertTrue(liveSnap.percentage >= 0 && liveSnap.percentage <= 100, "Yüzde 0..100 aralığında olmalı")

// 6) Uyku / Gece Pil Kaçağı Takibi testleri
let sleepSuite = UserDefaults(suiteName: "com.eso.pilgec.sleeptests")!
sleepSuite.removePersistentDomain(forName: "com.eso.pilgec.sleeptests")
let sleepTracker = SleepDrainTracker(defaults: sleepSuite)
assertTrue(sleepTracker.displaySummary == "Henüz kayıt yok", "Başlangıçta 'Henüz kayıt yok' dönmeli")

let preSleepSnap = BatterySnapshot(timestamp: 10_000, percentage: 84, externalConnected: false, currentCapacityMAH: 5200)
sleepTracker.recordWillSleep(snapshot: preSleepSnap, now: 10_000)

let postWakeDrainSnap = BatterySnapshot(timestamp: 10_000 + (7 * 3600 + 12 * 60), percentage: 81, externalConnected: false, currentCapacityMAH: 5015)
sleepTracker.recordDidWake(snapshot: postWakeDrainSnap, now: 10_000 + (7 * 3600 + 12 * 60))
assertTrue(sleepTracker.displaySummary == "-%3 · 7 sa 12 dk (-185 mAh)", "Uyku kaybı formatı '-%3 · 7 sa 12 dk (-185 mAh)' olmalı, alınan: \(sleepTracker.displaySummary)")

// Yeniden başlatma (UserDefaults kalıcılığı) testi
let reloadedSleepTracker = SleepDrainTracker(defaults: sleepSuite)
assertTrue(reloadedSleepTracker.displaySummary == "-%3 · 7 sa 12 dk (-185 mAh)", "UserDefaults üzerinden son uyku kaydı korunmalı")

// %0 kayıp testi
reloadedSleepTracker.recordWillSleep(snapshot: BatterySnapshot(timestamp: 50_000, percentage: 75, externalConnected: false, currentCapacityMAH: 4500), now: 50_000)
reloadedSleepTracker.recordDidWake(snapshot: BatterySnapshot(timestamp: 50_000 + (6 * 3600 + 40 * 60), percentage: 75, externalConnected: false, currentCapacityMAH: 4500), now: 50_000 + (6 * 3600 + 40 * 60))
assertTrue(reloadedSleepTracker.displaySummary == "%0 · 6 sa 40 dk", "Sıfır kayıp formatı '%0 · 6 sa 40 dk' olmalı")

// Uykuda şarj olma testi
reloadedSleepTracker.recordWillSleep(snapshot: BatterySnapshot(timestamp: 90_000, percentage: 40, externalConnected: false, currentCapacityMAH: 2400), now: 90_000)
reloadedSleepTracker.recordDidWake(snapshot: BatterySnapshot(timestamp: 95_000, percentage: 88, externalConnected: true, currentCapacityMAH: 5300), now: 95_000)
assertTrue(reloadedSleepTracker.displaySummary == "Uykuda Şarj Oldu (+%48)", "Uykuda şarj formatı 'Uykuda Şarj Oldu (+%48)' olmalı")
sleepSuite.removePersistentDomain(forName: "com.eso.pilgec.sleeptests")

print("Tüm Pilgeç testleri başarıyla geçti!")
