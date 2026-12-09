# Sense Remote: kod imzalama (macOS Developer ID + notarization)

Bu belge Sense ekibi içindir (Halil). Sürüm 15'ten itibaren macOS paketi Apple "Developer ID
Application" sertifikasıyla imzalanır, Apple'a notarize ettirilir ve zımbalanır; Gatekeeper
uyarı vermeden açar. İş akışı hazırdır (`.github/workflows/sense-build.yml`, betik
`.github/scripts/sense-macos-package.sh`); bu belgedeki sırları ve değişkenleri siz oluşturursunuz.

**Kural:** sır değerleri terminale, sohbete, depoya ya da rapora yazılmaz. Aşağıdaki bütün
komutlar değeri **dosyadan** okur; ekranda yalnız komutun kendisi görünür.

## 1. Ön koşullar

- Apple Developer Program üyeliği (ücretli, yıllık). Bu ücretsiz kuralın istisnasıdır; ekip
  kararı (2026-12-08) kaydedilmiştir.
- "Developer ID Application" sertifikasını yalnız hesabın **Account Holder**'ı oluşturabilir.
- GitHub CLI (`gh`) giriş yapmış olmalı (`gh auth status`) ve depo yazma yetkiniz olmalı.
- Depo: `halil-yagli/sense-remote-client`. Sırlar `imza` **ortamının** sırlarıdır (yalnız
  `master` ve `v*` etiketi derlemeleri erişir).

## 2. Developer ID Application sertifikasını p12 olarak çıkarma (Mac'te)

1. Keychain Access › menü *Certificate Assistant* › *Request a Certificate From a Certificate
   Authority…* › e-posta ve ad yazın, *Saved to disk* › `CertificateSigningRequest.certSigningRequest`
   dosyası oluşur. (Bu işlemi **imzalama için kullanacağınız Mac'te** yapın: özel anahtar bu Mac'te
   oluşur.)
2. developer.apple.com › Account › Certificates, IDs & Profiles › Certificates › **+** ›
   *Developer ID Application* (profil türü *G2 Sub-CA*) › CSR dosyasını yükleyin › `.cer` dosyasını
   indirip çift tıklayın (Keychain'e girer).
3. Keychain Access › *login* › *My Certificates* › `Developer ID Application: <Ad> (<TAKIM KİMLİĞİ>)`
   satırı, altında özel anahtarla birlikte görünmeli. Sertifika satırına sağ tık › **Export…** ›
   biçim *Personal Information Exchange (.p12)* › `sense-developer-id.p12` olarak kaydedin ›
   güçlü bir parola belirleyin (şifre yöneticisinde saklayın; ad: `Sense Remote — Developer ID p12`).
   Yalnız sertifikayı değil, **özel anahtarlı kimliği** dışa aktardığınızdan emin olun (p12 olarak
   verilebiliyorsa anahtar içeridedir).
4. Terminalde (dosyaların olduğu klasörde) base64'e çevirin. Bu komut değeri ekrana yazmaz:

   ```bash
   base64 -i sense-developer-id.p12 | tr -d '\n' > sense-developer-id.p12.b64
   ```

5. Parolayı **yalnız bir metin dosyasına** yazın: TextEdit (Düz Metin) ya da başka editörle
   `p12-parola.txt` oluşturup parolayı yapıştırın, kaydedin. (Sondaki satır sonu sorun olmaz;
   aşağıdaki komutlar temizler.)

## 3. Notarization kimliği (iki yoldan biri)

### Yol A: App Store Connect API anahtarı (önerilen)

1. appstoreconnect.apple.com › Users and Access › **Integrations** › *App Store Connect API* ›
   *Team Keys* › **+** › ad: `sense-remote-notary`, erişim: *Developer* (yeterli) › oluşturun.
2. **Download API Key**: `AuthKey_<ANAHTAR_KİMLİĞİ>.p8`. **Yalnız bir kez indirilebilir**; şifre
   yöneticisine de ekleyin (ad: `Sense Remote — notary API anahtarı`).
3. Aynı sayfada üstte **Issuer ID** (UUID), tabloda **Key ID** görünür. İkisini birer metin
   dosyasına yazın: `notary-key-id.txt`, `notary-issuer-id.txt`.
4. p8'i base64'e çevirin:

   ```bash
   base64 -i AuthKey_XXXXXXXXXX.p8 | tr -d '\n' > notary-key.p8.b64
   ```

### Yol B: Apple ID + uygulamaya özel parola (yedek yol)

> Dikkat: `notarytool` bu yolda parolayı **komut satırı argümanı** olarak alır; koşucudaki süreç
> listesinde görünebilir (günlükte maskelenir, ama süreç listesinde değil). Bu yüzden Yol A
> (API anahtarı) önerilir; Yol B yalnız API anahtarı alınamıyorsa kullanılmalıdır.

1. appleid.apple.com › Sign-In and Security › **App-Specific Passwords** › yeni parola
   (ad: `sense-remote-notary`). Metin dosyasına yazın: `notary-parola.txt`.
2. Apple ID e-postasını `notary-apple-id.txt` dosyasına yazın.
3. Takım kimliği (10 karakter): developer.apple.com › Account › Membership details › *Team ID*.
   `notary-team-id.txt` dosyasına yazın.

İkisini birden vermeyin; ikisi de varsa API anahtarı yolu kullanılır.

## 4. GitHub'a yazma (değer terminalde görünmez)

Hepsi depoya karşı `imza` ortamına yazar. Önce ortam yoksa oluşturun (mevcut kurulumda vardır):
Settings › Environments › `imza` (deployment branches: `master` ve `v*`).

Aşağıda `tr -d '\r\n'` yalnız satır sonu karakterlerini siler; değer dosyadan akar:

```bash
REPO=halil-yagli/sense-remote-client

# Developer ID p12 ve parolası (ayrı adlar; eski SENSE_MAC_CERT_* sırlarına dokunulmaz)
gh secret set SENSE_MAC_DEVID_P12     --env imza --repo $REPO < sense-developer-id.p12.b64
tr -d '\r\n' < p12-parola.txt | gh secret set SENSE_MAC_DEVID_PASSWORD --env imza --repo $REPO

# Yol A: API anahtarı
gh secret set SENSE_NOTARY_KEY_P8     --env imza --repo $REPO < notary-key.p8.b64
tr -d '\r\n' < notary-key-id.txt    | gh secret set SENSE_NOTARY_KEY_ID    --env imza --repo $REPO
tr -d '\r\n' < notary-issuer-id.txt | gh secret set SENSE_NOTARY_ISSUER_ID --env imza --repo $REPO

# Yol B (A yerine): Apple ID
tr -d '\r\n' < notary-apple-id.txt | gh secret set SENSE_NOTARY_APPLE_ID --env imza --repo $REPO
tr -d '\r\n' < notary-parola.txt   | gh secret set SENSE_NOTARY_PASSWORD --env imza --repo $REPO
tr -d '\r\n' < notary-team-id.txt  | gh secret set SENSE_NOTARY_TEAM_ID  --env imza --repo $REPO
```

Windows PowerShell'de `tr` yoktur; Git Bash kullanın ya da PowerShell'de
`(Get-Content -Raw .\p12-parola.txt).Trim() | gh secret set ...` biçimini kullanın
(`Get-Content` değeri ekrana yazmaz).

### Depo değişkenleri (gizli değil; elle yazılabilir)

```bash
# SENSE_MAC_CERT_SHA1 (eski kendinden imzalı) silinmez; developer_id modunda hiç okunmaz.

# EN SON: modu açar. Sırlar yerindeyken yapın (aşağıdaki "Sıra" bölümüne bakın).
gh variable set SENSE_MAC_SIGN --body developer_id --repo $REPO
```

İsterseniz parmak izini sabitlemek için `SENSE_MAC_DEVID_SHA1` değişkenine Developer ID
sertifikasının SHA-1 parmak izini (40 hex) yazabilirsiniz (`security find-identity -v -p codesigning`
çıktısındaki 40 karakter). Yazarsanız sırdaki sertifikayla eşleşmezse derleme düşer; boşsa yalnız Team ID ve Developer ID
kontrolü yapılır.

### Sırların listesi

| Ad | Tür | Nerede | Ne |
| --- | --- | --- | --- |
| `SENSE_MAC_DEVID_P12` | sır | ortam `imza` | Developer ID p12, base64 (`developer_id` modunda kullanılır) |
| `SENSE_MAC_DEVID_PASSWORD` | sır | ortam `imza` | Developer ID p12 parolası |
| `SENSE_MAC_CERT_P12` / `SENSE_MAC_CERT_PASSWORD` | sır | ortam `imza` | eski kendinden imzalı sertifika (`cert` modu); değişmez |
| `SENSE_NOTARY_KEY_P8` | sır | ortam `imza` | Yol A: API anahtarı `.p8`, base64 |
| `SENSE_NOTARY_KEY_ID` | sır | ortam `imza` | Yol A: Key ID |
| `SENSE_NOTARY_ISSUER_ID` | sır | ortam `imza` | Yol A: Issuer ID |
| `SENSE_NOTARY_APPLE_ID` | sır | ortam `imza` | Yol B: Apple ID e-postası |
| `SENSE_NOTARY_PASSWORD` | sır | ortam `imza` | Yol B: uygulamaya özel parola |
| `SENSE_NOTARY_TEAM_ID` | sır | ortam `imza` | Yol B: Team ID |
| `SENSE_MAC_SIGN` | değişken | depo | `developer_id` (geri dönmek için `cert` ya da `adhoc`) |
| `SENSE_MAC_DEVID_SHA1` | değişken | depo | isteğe bağlı: Developer ID parmak izi (40 hex) |
| `SENSE_MAC_CERT_SHA1` | değişken | depo | eski kendinden imzalı parmak izi (`cert` modu); değişmez |

## 5. Sıra ve ilk deneme

1. Geçiş sırası: sırları yazın (bölüm 4) → PR birleşir → `SENSE_MAC_SIGN=developer_id` değişkenini ayarlayın.
   Geri alma: `SENSE_MAC_SIGN=cert`.
   Mod açık ama sırlar eksikse `master` ve `v*` derlemesi bilerek **düşer** (sessizce imzasız çıkmaz);
   dal derlemeleri `imza` ortamına erişemez ve uyarıyla ad-hoc imzaya düşer.
2. Yerel dosyaları silin; yedekler şifre yöneticisinde kalır:

   ```bash
   rm -P sense-developer-id.p12 sense-developer-id.p12.b64 p12-parola.txt AuthKey_*.p8 \
     notary-*.txt notary-key.p8.b64
   ```

3. `master`'da elle deneme (etiket atmadan):

   ```bash
   gh workflow run sense-build.yml --ref master -f only_macos=true --repo halil-yagli/sense-remote-client
   ```

   Çalışırken `macos-aarch64 sign and package` işinde şu adımlar geçmeli: *Sign the app*, *Package (dmg)
   and verify*, *Sign, notarize and staple the dmg* (Apple'ın yanıtına göre birkaç dakikadan bir
   saate), *Verify the notarized dmg* (`stapler validate`, `spctl -a -vvv -t install` →
   `source=Notarized Developer ID`, `codesign --verify --deep --strict`).
4. İndirilen dmg'yi Mac'te elle de doğrulayın:

   ```bash
   spctl -a -vvv -t install SenseRemote-<n>.dmg
   xcrun stapler validate SenseRemote-<n>.dmg
   ```

### Önerilen GitHub korumaları (D3)

Sırları tutan `imza` ortamı Apple hesabınız adına imza atar; çalınması ağır sonuç doğurur:

- Settings › Environments › `imza` › **Required reviewers**: Halil'i ekleyin. `master` ve `v*` derlemesi
  `macos-notarize` işinde sizin onayınızı bekler (sırlar onaydan önce hiçbir işe verilmez).
- Aynı ortamda **Deployment branches and tags**: yalnız `master` ve `v*`.
- Settings › Rules › Rulesets: `v*` etiketlerini **koruyun** (yalnız yöneticiler oluşturabilsin; silme
  ve güncelleme kapalı). Etiket atabilen kişi, onay gelmeden de imzalı sürüm tetikleyebilir.
- `master` için: PR zorunlu, zorunlu `PR kontrolu` denetimi, doğrudan push kapalı.

## 6. Bilinmesi gerekenler

- **İzinler bir kez düşer.** Kendinden imzalı sertifikadan Developer ID'ye geçiş Mac'lerde
  Ekran Kaydı ve Erişilebilirlik izinlerini bir kez sıfırlar (belirlenmiş gereksinim değişir);
  sonraki güncellemelerde aynı kalır (`anchor apple generic` + paket kimliği + takım kimliği).
  İzinlerin korunması cihazda sınanmadan kesin sayılmaz.
- **Hardened runtime + zaman damgası.** Uygulamadaki her ikili (çerçeveler, yardımcı ikili, Rust
  kitaplığı) içten dışa imzalanır; Apple zaman damgası sunucusuna ağ erişimi gerekir (GitHub
  koşucusunda vardır).
- **Yetkiler (entitlements).** `flutter/macos/Runner/Release.entitlements` dosyası değişmez
  (kamera, mikrofon, ağ, JIT). Ekran Kaydı ve Erişilebilirlik entitlement değil, kullanıcı
  izinleridir (TCC): kurulumda her Mac'te bir kez onaylanır. İmzaya betik ayrıca
  `disable-library-validation` ekler (Flutter çerçeveleri için); `allow-dyld-environment-variables`
  asla eklenmez.
- **Notarization dmg'ye uygulanır.** Ticket dmg'ye zımbalanır; dmg'den çıkarılıp kopyalanan
  uygulama çevrimiçi Gatekeeper kontrolüne dayanır.
- **Sır güvenliği ve iş ayrımı.** Derlenmiş kod sırlarla aynı işte ve aynı koşucuda çalışmaz:
  - `macos` işi: derler, sırsızdır.
  - `macos-sign` işi: yalnız **uygulama imzası** için p12'yi (yalnız imza adımında) alır; notarization
    kimliği bu işe verilmez. Sonra dmg'yi üretir ve derlenmiş uygulamayı `--version` ile çalıştırır
    (sırsız adımlar); dmg'yi imzalamaz ve notarize etmez.
  - `macos-notarize` işi (yalnız `developer_id`): **yeni, temiz koşucu**. Yalnız bu iş (uygulama imzasından
    sonra) p12 ve notarization kimliğini birlikte görür. `checkout` kimlik bilgisi bırakmaz, sırsız işin
    yüklediği dmg'yi indirir, depodaki betik ve sistem araçlarıyla (`codesign`, `security`, `notarytool`,
    `stapler`) dmg'yi imzalar, notarize eder, zımbalar ve yükler. dmg'yi bağlamaz, uygulamayı çalıştırmaz.
  - `macos-verify` işi: sırsız; `stapler validate`, `spctl`, `codesign --verify` ve nihai artifact yüklemesi.
  p12 geçici, rastgele parolalı anahtar zincirine alınır ve imzadan hemen sonra silinir. Günlüklerde
  değerler maskelenir.
- **Geri dönüş.** `SENSE_MAC_SIGN` değişkenini `cert` ya da `adhoc` yapmak yeter; sırlara dokunmayın.
  Eski kendinden imzalı sırlar (`SENSE_MAC_CERT_*`) ayrı adlarda durduğu için yeniden yazmak gerekmez.
- **Sertifika süresi.** Developer ID sertifikası 5 yıl geçerlidir; süre dolmadan yenileyip p12
  sırlarını yeniden yazın. Zaten imzalanmış sürümler zaman damgası sayesinde geçerli kalır.

## 7. Windows imzalama (YER TUTUCU: henüz yok)

> Bu bölüm bilerek boştur. Windows sertifika türü (OV, EV ya da Azure Trusted Signing) henüz
> belli değil; tür belli olunca bu bölüm yazılır ve iş akışına imza adımı eklenir.
>
> Şu an: Windows kurulum dosyası imzasızdır (SmartScreen uyarısı verir). Burada hiçbir sır ya da
> değişken **gerekmez**.
>
> Doldurulacak: sertifika türü, gerekli sırlar ve değişkenler, `gh secret set` komutları, imza aracı
> (signtool / Trusted Signing), zaman damgası sunucusu, doğrulama.
