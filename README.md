# Pilgeç — Ultra Hafif macOS Pil & Canlı Güç (Watt) İzleyici ⚡

> **Alpha Sürüm 0.1** · *Ensar Gemici katkılarıyla*

**Pilgeç**, Apple Silicon ve Intel MacBook'lar için **saf Swift + AppKit + IOKit** ile geliştirilmiş **tüy kadar hafif** (`~100 KB` ikili boyut, `%0.0` boşta CPU, `0 MB` arka plan pencere belleği) yerel bir macOS menü çubuğu pil ve anlık güç (Watt) izleme uygulamasıdır.

## Öne Çıkan Özellikler

- **Üçlü Canlı Watt Ölçümü (Doğrudan Çekirdek IOKit):**
  - **Adaptör Girişi:** USB-C PD / MagSafe üzerinden Mac'e giren toplam güç (`W`, `V`, `A`).
  - **Pil Akışı:** Pile giren şarj gücü (`+W`) veya pilden çekilen deşarj gücü (`-W`), anlık voltaj ve amper ile.
  - **Sistem Yükü:** MacBook'un o an harcadığı saf sistem gücü (`W`).
- **Sıfır Alt Süreç & Tüy Mimari:**
  - `ioreg` veya `pmset` gibi harici komutlar **çalıştırmaz**; doğrudan `IOServiceGetMatchingService("AppleSmartBattery")` + `AppleSmartBatteryPack` + `IOPowerSources` C API'lerinden `~35 µs` içinde okur.
  - **Geçici (Ephemeral) Pencere:** Açılır panel yalnızca menü çubuğuna tıkladığınızda oluşturulur; kapattığınız anda `NSPanel` ve CoreGraphics katmanı bellekten tamamen silinir (`panel = nil`).
  - `SwiftUI`, `Combine`, `WebKit` veya üçüncü parti hiçbir kütüphane içermez.
- **Pil Sağlığı & Sıcaklık:**
  - Ham `mAh` ve `Wh` kapasite (`AppleRawCurrentCapacity` / `AppleRawMaxCapacity` / `DesignCapacity`), şarj döngüsü (`CycleCount`), pil sıcaklığı (`°C` + ömür boyu min/maks) ve adaptör PD bilgileri.
- **Akıllı Pil Uyarıları:** İsteğe bağlı `%80 Şarj Hatırlatıcısı`, `%100 Tam Dolum` ve `%20 Düşük Pil` bildirimleri.
- **Tahmini Bitiş & Doluş Saati:** Kalan pil veya dolum süresinin yanında 24 saatlik hedef saati (`(~22:15)` / `(Yarın 10:39)`) gösterir.

---

## Kurulum

### Yöntem 1: Hazır DMG Paketi ile Kurulum
1. Bu deponun **Releases** sayfasından en güncel `pilgec-v1.0.2.dmg` (veya `.zip`) dosyasını indirin.
2. `.dmg` dosyasını açıp **Pilgeç** simgesini **Applications (Uygulamalar)** klasörüne sürükleyin.
3. İlk açılışta Gatekeeper uyarısı çıkarsa Terminal'de bir kez şu komutu çalıştırın:

```bash
xattr -cr "/Applications/Pilgeç.app"
open "/Applications/Pilgeç.app"
```

### Yöntem 2: Kaynak Koddan Tek Komutla Kurulum
Xcode Command Line Tools (`xcode-select --install`) kurulu bir Mac'te:

```bash
git clone https://github.com/skyeso/pilgec-macos.git
cd pilgec-macos
chmod +x build.sh install.sh
./install.sh
```

`./install.sh` uygulamayı otomatik derler, `/Applications/Pilgeç.app` konumuna kopyalar ve başlatır.
