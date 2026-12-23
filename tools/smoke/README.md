# Duman testleri

| Betik | Ne | Nerede |
| --- | --- | --- |
| `acilis-dumani.ps1` | Paketlenmiş exe'yi kurmadan açar, ana pencere dolu mu bakar (Sürüm 4 siyah gövde) | CI (`sense-build.yml`, Windows) |
| `ilk-kurulum-dumani.ps1` | Paketlenmiş **kurulum dosyasını** hiç kurulmamış bilgisayarda açar: sihirbaz mı açıldı; ardından rol varken güncelleme ekranı mı (Sürüm 14–19 ilk kurulum hatası) | CI (`sense-build.yml`, Windows) |
| `ilk-kurulum-dumani.sh` | Aynısı Mac için: dmg'deki uygulamayı /Applications'a kopyalayıp açar, sihirbaz bekler | CI (`sense-build.yml`, macos-sign) |
| `kurulum-yolu-dumani.ps1` | Gerçek **kurulum dosyasıyla** temiz sessiz kurulum, eksik paket (başarılı sayılmaz), önceki yayından güncelleme, bekçinin geri alması ve önceki sürüme dönüş. Önce sunuculara ve programa giden ağı kapatır, engeli dener | CI (`sense-build.yml`, Windows) |
| `cihaz-dumani.ps1` | **Q4:** 10 soğuk bağlantı döngüsü (aç → bağlan → kayıttan `ui/first_image` ≤1,5 sn → ekran değiştir → listeleri aç/kapat → Bitir) | Slayer (ekip cihazı), yayından önce; isteğe bağlı her birleşmeden sonra |

```
powershell -File tools/smoke/cihaz-dumani.ps1 -Exe "C:\Program Files\Sense Remote\SenseRemote.exe" `
    -Hedef <ID> -ParolaOrtam SENSE_SMOKE_PASSWORD -CihazEtiketi Slayer
powershell -File tools/smoke/cihaz-dumani.ps1 -OzDeneme     # ağ/uygulama gerekmez
```

- `ilk-kurulum-dumani.*` ekranı görüntüden değil, kurulum sayfasının yazdığı `{"c":"ui","k":"install_route","route":"wizard|upgrade|current"}` olayından okur (`sense_install_page.dart`). Olay gelmezse **kırmızı**, uyarıyla geçmez. Yalnız CI'da çalışır; `-OzDeneme` / `--oz-deneme` her yerde.
- Hedef ve parola **yalnız argüman / ortam değişkeni**; depoda ve çıktıda yok (çıktıda hedef maskeli). Parola şifre yöneticisinden alınır; Claude görmez.
- Çıktı: `smoke-out/cihaz-dumani.json` + `ozet.txt` (Türkçe). Bir döngü kalırsa çıkış kodu 1 (yayın yok); kullanım hatası 2.
- Kayıt olayı: `sense-events/*.jsonl` içinde `{"c":"ui","k":"first_image"}` (İnşa planı v2 §4.3; ÇK-0 ekler). Olay yoksa döngü "gelmedi" diye kalır. Kayıt klasörü varsayılanı `%APPDATA%\SenseRemote\log\sense-events` (`-KayitKlasoru` ile değişir).
- Ekran değiştir / liste / Bitir adımları Windows UI Automation ile **öğe adından** çalışır (`Ekranlar`, `Ekran 2`, `Görüntü`, `Klavye`, `Eylemler`, `Bitir`; `flutter/lib/sense/strings/session.dart`). Adlar `-EkranlarAdi`, `-EkranAdi`, `-Listeler`, `-BitirAdi` ile değiştirilebilir. **Slayer'da ilk gerçek koşuda adlar tutmayabilir** (Flutter erişilebilirlik ağacı cihazda denenmedi); tutmazsa yalnız bu adlar ayarlanır.
- Soğukluk için çalışan Sense Remote arayüz süreçlerini kapatır (`--server` / `--service` / `--cm` hariç).
