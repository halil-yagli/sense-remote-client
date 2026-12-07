# Kaynak ölçümü (R2)

Yol haritası R1 bütçesini ölçerek kanıtlar. Bir **faz** (`bosta` ya da `oturum`) `-Dakika` boyunca ölçülür; 30 dk boşta + 30 dk oturum için iki kez çalıştırılır. Hiçbir şey kurmaz/değiştirmez, yalnız okur.

| Platform | Betik |
| --- | --- |
| Windows | `powershell -File tools/olcum/olcum.ps1 -Senaryo S1 -Faz bosta -Dakika 30 -Cihaz Slayer` |
| Mac | `bash tools/olcum/olcum-mac.sh --senaryo S1 --faz bosta --dakika 30 --cihaz Mac-MBA` |
| Tablo | `powershell -File tools/olcum/olcum.ps1 -Tablo olcum-out\*.json` (iki platformun JSON'u aynı şema) |
| Öz deneme | `olcum.ps1 -OzDeneme` · `olcum-mac.sh --oz-deneme` (CI'da koşar) |

Senaryolar: S1 Host boşta (15. dk ekran kilidi) · S2 Controller görünür · S3 Controller gizli · S4 oturum (15 dk durağan + 15 dk video) · S5 S1 eski bilgisayarda. Kısaltılmış ölçüm (her yayında): S1 + S3, `-Dakika 10`.

Çıktı `olcum-out/olcum-<senaryo>-<faz>-<cihaz>.json` + bir tablo satırı. Ölçülemeyen hücre `olculmedi` (tahmin yazılmaz); her JSON'daki `sinirlar` alanı neyin yaklaşık olduğunu yazar (ağ baytı sistem geneli, TCP/alt süreç yoklamayla, kesin sayım Wireshark / Process Monitor / `eslogger`). Sonuç `Calisma/test/yayin-kaniti/<sürüm>.md` bölüm 3'e işlenir.

Doğrulama: Windows betiği geliştirme makinesinde başka bir süreç (`-ProcessAdi explorer`, 1 dk) üzerinde uçtan uca çalıştırıldı; Mac betiğinin yalnız hesap mantığı denendi (macOS'ta ilk koşu Mac turunda).
