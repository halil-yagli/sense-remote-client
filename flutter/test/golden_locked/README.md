# Kilitli golden'lar (Q3)

Onaylı ekranların görüntüleri (oturum çubuğu, Bilgisayar durumu popup düzeni, bağlantı kartları, ana ekran, Ayarlar, Host kartı). **Liste: `LOCKED.txt`** (ad | düzenli ifade, depo köküne göre).

- Listedeki yollardan biri bir PR'da değişirse (ekleme, değişme, silme) `sense-locked-golden.yml` işi **"kilitli golden kapisi"** kırmızı olur ("kilitli golden değişti"), önce/sonra görüntüleri `locked-golden-onsonra` yapıtı olarak yüklenir.
- Birleşme için Halil yapıtı inceler ve PR'a **`kilitli-onay`** etiketini ekler: etiket yalnız depo sahibince eklenmişse ve son commit'ten sonraysa geçerlidir. Ajanlar etiketi eklemez.
- Kilit listesi PR'ın **taban** dalından okunur; `LOCKED.txt`'nin kendisi de kilitlidir. Yeni onaylı ekran = listeye satır ekle.
- Dal korumasında "kilitli golden kapisi" zorunlu kontrol olmalıdır (Halil'in GitHub ayarı; iş değişiklik yoksa saniyede yeşil).
- Yerel deneme: `bash .github/scripts/sense-locked-golden-gate.test.sh` (sahte değişiklikler, geçici depo).
- `locked_manifest_test.dart` listenin bozulmadığını ve her satırın var olan görüntüye uyduğunu denetler.
- Görüntüler `flutter/test/goldens/**` altında kalır (üretimi `sense-golden.yml`); bu klasöre ileride kopyalanacak onaylı görüntüler de kilitlidir. Sürüm 14'te değişecekler (O1 çubuk, O11 görüşme, K8) kapıdan geçerek onaylanır.
