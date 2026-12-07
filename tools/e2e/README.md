# tools/e2e — Sürüm 14 uçtan uca araçları (TS14)

Yalnız ekibin kendi cihazlarında, ekip testi için. Müşteri bilgisayarında çalıştırılmaz.
Her betiğin `-OzDeneme` / `oz-deneme` kipi cihaz, yönetici ya da ağ istemez; CI'da çalışır
(`sense-e2e.yml` → `arac-oz-deneme`).

| Dosya | Ne yapar | Nerede çalışır |
| --- | --- | --- |
| `kisma-profilleri.json` | Ağ kısma profilleri (gecikme, kayıp, bant, aktarma, beklenen kamera profili). Rust testi (`video_call/uyum_tests.rs`) aynı dosyadan beklenen profili hesaplar. | ortak veri |
| `ag-kisma.ps1` | Windows: yalnız **bant** sınırı (NetQoS, yönetici). Gecikme/kayıp için Mac betiğini gösterir. Politika her durumda kaldırılır. | Slayer, Sedat-4090 |
| `ag-kisma-mac.sh` | macOS: dummynet ile **gecikme + kayıp + bant**. Süre dolunca ya da Ctrl+C'de kendiliğinden geri alır. | Mac |
| `geri-donus-kuru.ps1` | D13-1 / TK14-4: etiket kapısı (`ROLLBACK_FLOOR >= 14`), güncelleme öncesi/sonrası ölçüm, eski kurucunun v14 üzerine yazıp yazmadığı. | Slayer |

Kullanım örnekleri:

```
tools\e2e\ag-kisma.ps1 -Liste
tools\e2e\ag-kisma.ps1 -Profil wifi-zayif -Sure 120          (yönetici)
tools\e2e\geri-donus-kuru.ps1 -Asama Etiket -IstemciDepo <src\sense> -PanelDepo <packages\shared\src>
tools\e2e\geri-donus-kuru.ps1 -Asama Oncesi
tools\e2e\geri-donus-kuru.ps1 -Asama Sonrasi -Beklenen 14 -Zaman 600
sudo tools/e2e/ag-kisma-mac.sh uygula mobil-kotu 180
```

Sınırlar (dürüst):
- Windows'ta gecikme ve paket kaybı yerleşik olarak yapılamaz; üçüncü taraf araç onaysız indirilmez.
  Bu ölçümler Mac betiğiyle ya da yönlendirici üzerinden yapılır.
- `ag-kisma-mac.sh` ve `ag-kisma.ps1` ağ kısma adımları bu bilgisayarda çalıştırılmadı; yalnız saf
  işlevler ve sözdizimi sınandı. Cihazda ilk çalıştırma `Calisma/test/yayin-kaniti/14.md` listesindedir.
- Gecikme "ölçüldü" yalnız uygulamanın gösterdiği değer kayda geçince yazılır; profildeki `rtt_ms` hedeftir.
