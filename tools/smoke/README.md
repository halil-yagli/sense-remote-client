# Duman testleri

| Betik | Ne | Nerede |
| --- | --- | --- |
| `acilis-dumani.ps1` | Paketlenmiş exe'yi kurmadan açar, ana pencere dolu mu bakar (Sürüm 4 siyah gövde) | CI (`sense-build.yml`, Windows) |
| `cihaz-dumani.ps1` | **Q4:** 10 soğuk bağlantı döngüsü (aç → bağlan → kayıttan `ui/first_image` ≤1,5 sn → ekran değiştir → listeleri aç/kapat → Bitir) | Slayer (ekip cihazı), yayından önce; isteğe bağlı her birleşmeden sonra |

```
powershell -File tools/smoke/cihaz-dumani.ps1 -Exe "C:\Program Files\Sense Remote\SenseRemote.exe" `
    -Hedef <ID> -ParolaOrtam SENSE_SMOKE_PASSWORD -CihazEtiketi Slayer
powershell -File tools/smoke/cihaz-dumani.ps1 -OzDeneme     # ağ/uygulama gerekmez
```

- Hedef ve parola **yalnız argüman / ortam değişkeni**; depoda ve çıktıda yok (çıktıda hedef maskeli). Parola şifre yöneticisinden alınır; Claude görmez.
- Çıktı: `smoke-out/cihaz-dumani.json` + `ozet.txt` (Türkçe). Bir döngü kalırsa çıkış kodu 1 (yayın yok); kullanım hatası 2.
- Kayıt olayı: `sense-events/*.jsonl` içinde `{"c":"ui","k":"first_image"}` (İnşa planı v2 §4.3; ÇK-0 ekler). Olay yoksa döngü "gelmedi" diye kalır. Kayıt klasörü varsayılanı `%APPDATA%\SenseRemote\log\sense-events` (`-KayitKlasoru` ile değişir).
- Ekran değiştir / liste / Bitir adımları Windows UI Automation ile **öğe adından** çalışır (`Ekranlar`, `Ekran 2`, `Görüntü`, `Klavye`, `Eylemler`, `Bitir`; `flutter/lib/sense/strings/session.dart`). Adlar `-EkranlarAdi`, `-EkranAdi`, `-Listeler`, `-BitirAdi` ile değiştirilebilir. **Slayer'da ilk gerçek koşuda adlar tutmayabilir** (Flutter erişilebilirlik ağacı cihazda denenmedi); tutmazsa yalnız bu adlar ayarlanır.
- Soğukluk için çalışan Sense Remote arayüz süreçlerini kapatır (`--server` / `--service` / `--cm` hariç).
