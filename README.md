# Pilgeç — Ultra Hafif macOS Pil & Canlı Güç (Watt) İzleyici ⚡

> **Sürüm 1.3.1**

**Pilgeç**, macOS menü çubuğunda pil düzeyini ve anlık güç tüketimini gösterir. Hazır paketler Apple Silicon işlemcili Mac’ler içindir.

## Öne Çıkan Özellikler

- **Menü Çubuğu Stili** altında Klasik, Pil İçi (Açık Kutu / Siyah Rakam) ve Pil İçi (Koyu Zemin / Beyaz Rakam) seçenekleri bulunur. Varsayılan açık kutudur. İki pil içi stil arasında geçiş yaptığınızda Watt ve prizde bekleme tercihleriniz korunur.
- **Şarj durumu** ölçülen akıma ve güce göre belirlenir. Pil yüzdesi sınıra ulaşsa bile anlamlı pozitif akış iki saniye sürerse hem panel hem simge aktif şarjı gösterir.
- **Düşük Güç Modu** kartı sistem ayarıyla eşzamanlı çalışır. Gerekirse ilk kullanımda yönetici onayıyla `/etc/sudoers.d/pilgec-lowpowermode` kuralı oluşturulur. Bu kural, hesabınızdaki tüm işlemlere yalnızca `/usr/bin/pmset -a lowpowermode 0` ve `/usr/bin/pmset -a lowpowermode 1` komutlarını parolasız çalıştırma yetkisi verir. Uygulamayı kaldırmak kuralı silmez.
- **Şarj Sınırı** satırından %80, %85, %90, %95 veya %100 seçebilirsiniz. %100 seçimi sınırı kaldırır. Pilgeç değişikliği macOS’un PowerUI arayüzünden doğrular. İşlem reddedilirse menüdeki **Pil Ayarlarını Aç…** seçeneğini kullanabilirsiniz.
- **Şimdi Tam Şarj Et** geçerli sınırı kaydeder ve adaptör takılıyken geçici olarak %100 şarja izin verir. **Sınıra dön** kaydedilen yüzdeyi geri uygular. Pilgeç başlattığı geçici şarjı pil dolduğunda veya adaptör çıkarıldığında da sonlandırmayı dener.
- **Üçlü Canlı Watt Ölçümü (Doğrudan Çekirdek IOKit):**
  - **Adaptör Girişi:** USB-C PD / MagSafe üzerinden Mac'e giren toplam güç (`W`, `V`, `A`).
  - **Pil Akışı:** Pile giren şarj gücü (`+W`) veya pilden çekilen deşarj gücü (`-W`), anlık voltaj ve amper ile.
  - **Sistem Yükü:** MacBook'un o an harcadığı saf sistem gücü (`W`).
- **En Çok Tüketenler** panel açıkken uygulamaların tahmini anlık gücünü gösterir. Pilgeç, IOReport üzerinden CPU, GPU ve varsa ANE gücünü okur. Bu veriler eksikse ekran ve diğer sabit tüketimler için 3 W ile sistem yükünün %25’inden hangisi büyükse onu ayırır. Uygulama paylarını hesaplarken sistem süreçlerini de hesaba katar. Puan görünümüne **Ayarlar → En Çok Tüketenler → Enerji Etkisi** ile dönebilirsiniz.
- **Pil ölçümü** doğrudan IOKit üzerinden yapılır.
  - Düzenli ölçümler için `ioreg` veya `pmset` çalıştırılmaz.
  - **Geçici (Ephemeral) Pencere:** Açılır panel yalnızca menü çubuğuna tıkladığınızda oluşturulur; kapattığınız anda `NSPanel` ve CoreGraphics katmanı bellekten tamamen silinir (`panel = nil`).
  - `SwiftUI`, `Combine`, `WebKit` veya üçüncü parti hiçbir kütüphane içermez.
- **Pil Sağlığı & Sıcaklık:**
  - Ham `mAh` ve `Wh` kapasite (`AppleRawCurrentCapacity` / `AppleRawMaxCapacity` / `DesignCapacity`), şarj döngüsü (`CycleCount`), pil sıcaklığı (`°C` + ömür boyu min/maks) ve adaptör PD bilgileri.
- **Akıllı Pil Uyarıları:** İsteğe bağlı `%80 Şarj Hatırlatıcısı`, `%100 Tam Dolum` ve `%20 Düşük Pil` bildirimleri.
- **Tahmini Bitiş & Doluş Saati:** Kalan pil veya dolum süresinin yanında 24 saatlik hedef saati (`(~22:15)` / `(Yarın 10:39)`) gösterir.

---

## Kurulum

### Yöntem 1: Hazır DMG Paketi ile Kurulum
1. Bu deponun **Releases** sayfasından en güncel `pilgec-v1.3.1.dmg` (veya `.zip`) dosyasını indirin.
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
