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
    BatteryFormatter.watts(12.4, showDecimal: true) == "12.4W",
    "10W üzerindeki ondalıklı watt metni '12.4W' olmalıydı"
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
assertTrue(
    BatteryFormatter.widestMenuBarSample(mode: .wattOnly, showDecimal: true) == "99.9W" &&
    BatteryFormatter.widestMenuBarSample(mode: .wattAndPercent, showDecimal: true) == "99.9W · %99" &&
    BatteryFormatter.widestMenuBarSample(mode: .wattAndPercent, showDecimal: false) == "99W · %99",
    "Menü çubuğu sabit genişlik örnek metinleri doğru üretilmeli"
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

// 3a) Aktif şarj sınırı kalan süre tahminleri
let limitedChargingSnap = BatterySnapshot(
    percentage: 60,
    externalConnected: true,
    isCharging: true,
    batteryFlowWatts: 60,
    batteryVoltageV: 12,
    currentCapacityMAH: 3600,
    maxCapacityMAH: 6000,
    minutesRemaining: 100
)
assertTrue(
    BatteryFormatter.chargingStatusLine(for: limitedChargingSnap, activeChargeLimit: 85, now: refDate)
        == "Şarj Oluyor · %85'e 18 dk (~19:16)",
    "%60'tan %85 şarj sınırı pilin mevcut gücüyle hesaplanmalı"
)

let lowCurrentChargingSnap = BatterySnapshot(
    percentage: 60,
    externalConnected: true,
    isCharging: true,
    batteryFlowWatts: 0.2,
    batteryVoltageV: 12,
    batteryAmperageA: 0.01,
    currentCapacityMAH: 3600,
    maxCapacityMAH: 6000,
    minutesRemaining: 100
)
assertTrue(
    BatteryFormatter.chargingStatusLine(for: lowCurrentChargingSnap, activeChargeLimit: 85, now: refDate)
        == "Şarj Oluyor · %85'e 1 sa 3 dk (~20:01)",
    "Düşük şarj gücünde tam dolum süresi kalan yüzdeye göre ölçeklenmeli"
)

let atChargeLimitSnap = BatterySnapshot(
    percentage: 90,
    externalConnected: true,
    isCharging: true,
    batteryFlowWatts: 2.9,
    currentCapacityMAH: 5618,
    maxCapacityMAH: 6312,
    minutesRemaining: 850
)
assertTrue(
    atChargeLimitSnap.flowState(activeChargeLimit: 90) == .pluggedInNotCharging &&
    BatteryFormatter.displayedMinutesRemaining(for: atChargeLimitSnap, activeChargeLimit: 90) == nil &&
    BatteryFormatter.chargingStatusLine(for: atChargeLimitSnap, activeChargeLimit: 90, now: refDate)
        == "Prize Takılı · Şarj Beklemede · Harici güçte",
    "Görünen yüzde sınırdayken pozitif akım bekleme durumunu veya kalan süreyi değiştirmemeli"
)

let belowChargeLimitSnap = BatterySnapshot(
    percentage: 84,
    externalConnected: true,
    isCharging: true,
    batteryFlowWatts: 2.9,
    batteryVoltageV: 12,
    currentCapacityMAH: 5302,
    maxCapacityMAH: 6312,
    minutesRemaining: 850
)
assertTrue(
    belowChargeLimitSnap.flowState(activeChargeLimit: 90) == .charging &&
    BatteryFormatter.displayedMinutesRemaining(for: belowChargeLimitSnap, activeChargeLimit: 90) == 95 &&
    BatteryFormatter.chargingStatusLine(for: belowChargeLimitSnap, activeChargeLimit: 90, now: refDate)
        == "Şarj Oluyor · %90'e 1 sa 35 dk (~20:33)",
    "Görünen yüzde sınırın altındayken süre hedef sınıra göre hesaplanmalı"
)

assertTrue(
    BatteryFormatter.chargingStatusLine(for: limitedChargingSnap, activeChargeLimit: nil, now: refDate)
        == "Şarj Oluyor · Dolmasına 1 sa 40 dk (~20:38)" &&
    BatteryFormatter.chargingStatusLine(for: limitedChargingSnap, activeChargeLimit: 100, now: refDate)
        == "Şarj Oluyor · Dolmasına 1 sa 40 dk (~20:38)",
    "Şarj sınırı yokken veya %100 iken mevcut tam dolum tahmini korunmalı"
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

// 5) Canlı okuyucu ve AppleSMC ABI / kod çözme testleri
assertTrue(SMCReader.structSize == 80, "SMCKeyData boyutu tam 80 bayt olmalı, alınan: \(SMCReader.structSize)")
assertTrue(SMCReader.bytesOffset == 48, "SMCKeyData.bytes ofseti 48 olmalı, alınan: \(SMCReader.bytesOffset)")

let sampleFloat: Float = 14.25
let fltBytes = withUnsafeBytes(of: sampleFloat.bitPattern.littleEndian) { Array($0) }
if let decodedFlt = SMCReader.decodeValue(dataType: SMCReader.fourCharCode("flt "), dataSize: 4, bytes: fltBytes) {
    assertTrue(abs(decodedFlt - 14.25) < 0.001, "SMC 'flt ' 14.25 olarak çözülmeliydi")
} else {
    assertTrue(false, "SMC 'flt ' çözümlenemedi")
}
if let decodedSP78 = SMCReader.decodeValue(dataType: SMCReader.fourCharCode("sp78"), dataSize: 2, bytes: [0x0A, 0x80]) {
    assertTrue(abs(decodedSP78 - 10.5) < 0.001, "SMC 'sp78' 10.5 olarak çözülmeliydi")
} else {
    assertTrue(false, "SMC 'sp78' çözümlenemedi")
}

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

// 7) Enerji Etkisi (Energy Impact) formülü, alt süreç birleştirme ve sadece gerçek .app filtreleme testleri
// 2.0 sn pencerede: 0.20 sn CPU (%10 çekirdek = 10.0) + 200 wakeup (100/sn * 0.02 = 2.0) + 20 MB disk (10 MB/sn * 0.35 = 3.5) = 15.5
let singleScore = TopProcessGrouper.computeProcessEnergyScore(
    cpuDeltaSeconds: 0.20,
    deltaWakeups: 200,
    deltaDiskBytes: 20_000_000,
    elapsedSeconds: 2.0
)
assertTrue(abs(singleScore - 15.5) < 0.001, "Bileşik Enerji Etkisi 15.5 olmalıydı, alınan: \(singleScore)")

let mockEnergySamples: [ProcessEnergySample] = [
    // Brave ana + Renderer + GPU + uyku engeli: 4.2 + 8.5 + 2.0 + 1.5 (assertion) = 16.2
    ProcessEnergySample(pid: 101, ppid: 1, energyScore: 4.2, preventsSleep: true, executablePath: "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser"),
    ProcessEnergySample(pid: 102, ppid: 101, energyScore: 8.5, preventsSleep: true, executablePath: "/Applications/Brave Browser.app/Contents/Frameworks/Brave Browser Framework.framework/Helpers/Brave Browser Helper (Renderer).app/Contents/MacOS/Brave Browser Helper (Renderer)"),
    ProcessEnergySample(pid: 103, ppid: 1, energyScore: 2.0, preventsSleep: false, executablePath: "/Applications/Brave Browser.app/Contents/Frameworks/Brave Browser Framework.framework/Helpers/Brave Browser Helper (GPU).app/Contents/MacOS/Brave Browser Helper (GPU)"),
    // VS Code + alt node süreci: 8.4 + 3.1 = 11.5
    ProcessEnergySample(pid: 200, ppid: 1, energyScore: 8.4, executablePath: "/Applications/Visual Studio Code.app/Contents/MacOS/Electron"),
    ProcessEnergySample(pid: 201, ppid: 200, energyScore: 3.1, executablePath: "/usr/local/bin/node"),
    // LM Studio iç worker süreci: 6.4
    ProcessEnergySample(pid: 810, ppid: 800, energyScore: 6.4, executablePath: "/Applications/LM Studio.app/Contents/Resources/app/.webpack/utility/llmworker"),
    // Finder: 2.4
    ProcessEnergySample(pid: 400, ppid: 1, energyScore: 2.4, executablePath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"),
    // Eşik (< 2.0) altında kalan boşta kullanıcı uygulamaları (elenmeli)
    ProcessEnergySample(pid: 500, ppid: 1, energyScore: 0.6, executablePath: "/Applications/Slack.app/Contents/MacOS/Slack"),
    ProcessEnergySample(pid: 600, ppid: 1, energyScore: 0.0, executablePath: "/System/Applications/Notes.app/Contents/MacOS/Notes"),
    // Sistem arka plan daemon'ları — yüksek skoru olsa bile Apple pil menüsü gibi hariç tutulmalı
    ProcessEnergySample(pid: 150, ppid: 1, energyScore: 14.0, executablePath: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"),
    ProcessEnergySample(pid: 170, ppid: 1, energyScore: 9.0, executablePath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Support/mds_stores"),
    ProcessEnergySample(pid: 180, ppid: 1, energyScore: 5.5, executablePath: "/System/Library/CoreServices/NotificationCenter.app/Contents/MacOS/NotificationCenter"),
    ProcessEnergySample(pid: 181, ppid: 1, energyScore: 4.8, executablePath: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"),
    ProcessEnergySample(pid: 190, ppid: 1, energyScore: 3.9, executablePath: "/System/Library/CoreServices/iconservicesagent"),
    ProcessEnergySample(pid: 191, ppid: 1, energyScore: 3.2, executablePath: "/usr/sbin/cfprefsd")
]
let mockRunningApps: [RunningAppMetadata] = [
    RunningAppMetadata(pid: 101, bundlePath: "/Applications/Brave Browser.app", localizedName: "Brave Browser", isRegularApp: true),
    RunningAppMetadata(pid: 200, bundlePath: "/Applications/Visual Studio Code.app", localizedName: "Visual Studio Code", isRegularApp: true),
    RunningAppMetadata(pid: 800, bundlePath: "/Applications/LM Studio.app", localizedName: "LM Studio", isRegularApp: true),
    RunningAppMetadata(pid: 400, bundlePath: "/System/Library/CoreServices/Finder.app", localizedName: "Finder", isRegularApp: true),
    RunningAppMetadata(pid: 500, bundlePath: "/Applications/Slack.app", localizedName: "Slack", isRegularApp: true),
    RunningAppMetadata(pid: 600, bundlePath: "/System/Applications/Notes.app", localizedName: "Notes", isRegularApp: true),
    RunningAppMetadata(pid: 180, bundlePath: "/System/Library/CoreServices/NotificationCenter.app", localizedName: "Notification Center", isRegularApp: false),
    RunningAppMetadata(pid: 181, bundlePath: "/System/Library/CoreServices/ControlCenter.app", localizedName: "Control Center", isRegularApp: false)
]

let groupedTop = TopProcessGrouper.groupEnergySamples(mockEnergySamples, runningApps: mockRunningApps, limit: 5)
assertTrue(groupedTop.count == 4, "Yalnızca eşiği (>= 2.0) aşan 4 gerçek kullanıcı uygulaması dönmeli, sistem daemon'ları ve boşta olanlar elenmeli; alınan: \(groupedTop)")
assertTrue(groupedTop[0].name == "Brave Browser" && abs(groupedTop[0].energyImpact - 16.2) < 0.05 && groupedTop[0].preventsSleep, "Brave + helper + tekil uyku engeli 16.2 olmalı, alınan: \(groupedTop[0])")
assertTrue(groupedTop[1].name == "Visual Studio Code" && abs(groupedTop[1].energyImpact - 11.5) < 0.05, "VS Code + alt node süreci 11.5 olmalı")
assertTrue(groupedTop[2].name == "LM Studio" && abs(groupedTop[2].energyImpact - 6.4) < 0.05, "LM Studio alt worker süreci 6.4 olmalı")
assertTrue(groupedTop[3].name == "Finder" && abs(groupedTop[3].energyImpact - 2.4) < 0.05, "Finder gerçek kullanıcı uygulaması olarak 2.4 ile listelenmeli")

// 8) Türkçe Unicode (İ/ç/ş NFD & NFC) uygulama yolu ve büyükten küçüğe kesin sıralama testi
let turkishPathNFC = "/Users/eso/İndirilenler/Özel Uygulama.app/Contents/MacOS/Özel Uygulama"
let turkishPathNFD = "/Users/eso/I\u{0307}ndirilenler/Pilgec\u{0327}.app/Contents/MacOS/Pilgec"
assertTrue(
    TopProcessGrouper.extractRootAppBundlePath(from: turkishPathNFC) == "/Users/eso/İndirilenler/Özel Uygulama.app",
    "Türkçe NFC (İ/Ö) uygulama yolu güvenle ayrıştırılmalı"
)
assertTrue(
    TopProcessGrouper.extractRootAppBundlePath(from: turkishPathNFD) == "/Users/eso/I\u{0307}ndirilenler/Pilgec\u{0327}.app",
    "Türkçe NFD (I+dot / c+cedilla) uygulama yolu String.Index hatası olmadan ayrıştırılmalı"
)
let sortApps = [
    RunningAppMetadata(pid: 901, bundlePath: turkishPathNFD, localizedName: "Pilgeç", isRegularApp: false),
    RunningAppMetadata(pid: 902, bundlePath: "/Applications/İzleyici.app", localizedName: "İzleyici", isRegularApp: true),
    RunningAppMetadata(pid: 903, bundlePath: "/Applications/Rafgec.app", localizedName: "Rafgeç", isRegularApp: true)
]
let sortSamples = [
    ProcessEnergySample(pid: 901, ppid: 1, energyScore: 9.0, executablePath: turkishPathNFD),
    ProcessEnergySample(pid: 903, ppid: 1, energyScore: 3.74, executablePath: "/Applications/Rafgec.app/Contents/MacOS/Rafgec"),
    ProcessEnergySample(pid: 902, ppid: 1, energyScore: 3.76, executablePath: "/Applications/İzleyici.app/Contents/MacOS/İzleyici")
]
let sortedResult = TopProcessGrouper.groupEnergySamples(sortSamples, runningApps: sortApps, limit: 5)
assertTrue(
    sortedResult.count == 2 && sortedResult[0].name == "İzleyici" && sortedResult[1].name == "Rafgeç" && sortedResult[0].energyImpact > sortedResult[1].energyImpact,
    "Pilgeç kendi kendini hariç tutmalı ve İzleyici (3.8) > Rafgeç (3.7) sırası korunmalı; alınan: \(sortedResult)"
)

// 9) Tüm uygulamalar eşik (< 2.0) altındayken boş liste testi ("Önemli ölçüde enerji kullanan uygulama yok")
let allLow = TopProcessGrouper.groupEnergySamples(
    [ProcessEnergySample(pid: 600, ppid: 1, energyScore: 0.9, executablePath: "/System/Applications/Notes.app/Contents/MacOS/Notes")],
    runningApps: mockRunningApps,
    limit: 5
)
assertTrue(allLow.isEmpty, "Eşik altındaki uygulamalar boş liste döndürmeli")

print("Tüm Pilgeç testleri başarıyla geçti!")
