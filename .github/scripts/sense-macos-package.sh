#!/usr/bin/env bash
# Sense Remote: macOS (Apple Silicon) kurulum paketi. Uygulama uc yoldan biriyle imzalanir
# (hardened runtime hepsinde acik):
#   adhoc (varsayilan): kimlik "-", sir kullanmaz. Belirlenmis gereksinim (DR) her surumde
#     degisir; macOS gizlilik izinleri (Ekran Kaydi, Erisilebilirlik) guncellemede duser.
#   cert (SENSE_MAC_SIGN=cert): kalici, kendinden imzali kod imzalama sertifikasi. DR = paket
#     kimligi + sertifika ozeti, surumden surume ayni kalir (Apple TN3127, TN2206). Notarization
#     yok; dmg imzalanmaz.
#   developer_id (SENSE_MAC_SIGN=developer_id): Apple "Developer ID Application" sertifikasi,
#     Apple zaman damgasi, icten disa imza; dmg ayrica imzalanir, "notarize" ile Apple'a
#     gonderilir ve zimbalanir (stapler). Gatekeeper uyarisiz acar. Kurulum: docs/imzalama.md.
#     Dal derlemeleri (master ve v* disinda) "imza" ortamina erisemez; orada ad-hoc'a duser
#     (uyariyla). master ve etiket derlemesinde sirlar eksikse DUSER.
#
# Iki adim, iki ayri cagri: sirlar YALNIZ imza adiminin ortamindadir. Paket adimi derlenen
# uygulamayi calistirir (--version) ve create-dmg'yi kullanir; o adimda sir yoktur, gecici anahtar
# zinciri de imzadan sonra silinmistir.
#
#   sense-macos-package.sh sign <SenseRemote.app> <entitlements.plist> <sense surumu>
#       marka denetimi, Info.plist (ad, SenseRemoteVersion), imza. Ortam:
#         SENSE_MAC_SIGN            developer_id | cert | adhoc (yoksa adhoc)
#         SENSE_MAC_CERT_SHA1       sertifikanin SHA-1 parmak izi, 40 hex (acik bilgi; cert'te
#                                   zorunlu, developer_id'de istege bagli: verilirse eslesmeli)
#         SENSE_MAC_CERT_P12        p12, base64 (SIR; GitHub ortami "imza")
#         SENSE_MAC_CERT_PASSWORD   p12 parolasi (SIR; GitHub ortami "imza")
#       Notarization kimligi bu adima VERILMEZ (derlenen kod bu isin sonraki adimlarinda calisir);
#       "notarize" ayri bir istir (macos-notarize), kimlik orada denetlenir.
#       cert istenip sirlar yoksa: etiket (yayin) derlemesi DUSER; diger derlemeler uyariyla
#       adhoc surer (dal derlemeleri "imza" ortamina erisemez).
#   sense-macos-package.sh package <SenseRemote.app> <sense surumu> <cikti klasoru>
#       dmg + dmg iceriginin dogrulanmasi. Imza yolu uygulamanin imzasindan okunur; sertifikaliysa
#       DR, SENSE_MAC_CERT_SHA1 (acik bilgi) ile denetlenir. Ortam: SENSE_MAC_SIGN,
#       SENSE_MAC_CERT_SHA1, EXPECTED_BASE_VERSION. Bu adima SIR VERILMEZ. GITHUB_OUTPUT'a
#       sign_mode=<adhoc|cert|developer_id> yazar.
#   sense-macos-package.sh notarize <dmg>            (yalniz developer_id; AYRI is: macos-notarize)
#       Sirlar yalniz bu istedir: SENSE_MAC_CERT_P12 / SENSE_MAC_CERT_PASSWORD ve notarization
#       kimligi, ikisinden biri:
#         SENSE_NOTARY_KEY_P8 (base64) + SENSE_NOTARY_KEY_ID + SENSE_NOTARY_ISSUER_ID   (onerilen)
#         SENSE_NOTARY_APPLE_ID + SENSE_NOTARY_PASSWORD + SENSE_NOTARY_TEAM_ID
#       p12'yi gecici zincire alir, dmg'yi imzalar, zinciri siler, notarytool ile gonderir
#       (--wait), kabul edilirse stapler ile zimbalar. dmg'yi BAGLAMAZ, uygulamayi CALISTIRMAZ.
#   sense-macos-package.sh verify-notarized <dmg>    (SIRSIZ; ayri is: macos-verify)
#       stapler validate, spctl -a -vvv -t install, dmg icinde codesign --verify --deep --strict.
#
# Uretir: <cikti>/SenseRemote-<n>.dmg (icinde uygulama + Applications kisayolu), sonra dmg'yi
# baglayip icerigi dogrular. Uygulama klasoru SenseRemote.app kalir: kurulum, servis ve
# guncelleme kodu /Applications/<APP_NAME>.app yolunu bekler (src/platform/macos.rs). Finder'da
# gorunen ad "Sense Remote" yerellestirilmis addan (InfoPlist.strings) gelir.
set -euo pipefail
set +x

readonly BUNDLE_NAME="SenseRemote"
readonly DISPLAY_NAME="Sense Remote"
readonly PLIST_BUDDY=/usr/libexec/PlistBuddy
readonly LIBRARY_VALIDATION_KEY="com.apple.security.cs.disable-library-validation"
readonly DYLD_ENV_KEY="com.apple.security.cs.allow-dyld-environment-variables"
readonly CERT_COMMON_NAME="Sense Remote Code Signing"

# Imza durumu (resolve_sign_mode ve import_signing_cert doldurur).
sign_mode="adhoc"
sign_keychain=""
sign_identity="-"
original_keychains=()
notary_args=()
notary_key_file=""

fail() {
  echo "::error title=macOS paketi::$*" >&2
  exit 1
}

plist_get() {
  "$PLIST_BUDDY" -c "Print :$2" "$1/Contents/Info.plist"
}

lower() {
  tr 'A-F' 'a-f' <<<"$1"
}

# SENSE_MAC_SIGN ve sirlara gore sign_mode'u secer.
resolve_sign_mode() {
  local requested=${SENSE_MAC_SIGN:-adhoc} is_tag=false missing=""
  if [[ "${GITHUB_REF_TYPE:-}" == "tag" ]]; then
    is_tag=true
  fi
  # developer_id: master da yayin sayilir (master ve etiket "imza" ortamina erisir); sir
  # eksikse duser. cert yolu eskisi gibi yalniz etikette duser.
  if [[ "$requested" == "developer_id" && "${GITHUB_REF:-}" == "refs/heads/master" ]]; then
    is_tag=true
  fi
  case "$requested" in
    adhoc)
      sign_mode="adhoc"
      return 0
      ;;
    cert | developer_id) ;;
    *)
      if $is_tag; then
        fail "SENSE_MAC_SIGN '$requested' gecersiz (developer_id, cert ya da adhoc olmali)"
      fi
      echo "::warning title=SENSE_MAC_SIGN gecersiz::'$requested' taninmiyor; bu derleme ad-hoc imzalanir."
      sign_mode="adhoc"
      return 0
      ;;
  esac
  if [[ "$requested" == "cert" ]]; then
    [[ "${SENSE_MAC_CERT_SHA1:-}" =~ ^[0-9A-Fa-f]{40}$ ]] || missing+=" SENSE_MAC_CERT_SHA1(40 hex)"
  elif [[ -n "${SENSE_MAC_CERT_SHA1:-}" ]]; then
    [[ "${SENSE_MAC_CERT_SHA1}" =~ ^[0-9A-Fa-f]{40}$ ]] || missing+=" SENSE_MAC_CERT_SHA1(40 hex olmali ya da bos)"
  fi
  [[ -n "${SENSE_MAC_CERT_P12:-}" ]] || missing+=" SENSE_MAC_CERT_P12"
  [[ -n "${SENSE_MAC_CERT_PASSWORD:-}" ]] || missing+=" SENSE_MAC_CERT_PASSWORD"
  if [[ -z "$missing" ]]; then
    sign_mode="$requested"
    return 0
  fi
  if $is_tag; then
    fail "SENSE_MAC_SIGN=$requested ama eksik:$missing. Yayin derlemesi imzasiz cikmaz."
  fi
  echo "::warning title=Mac sertifikasi yok::SENSE_MAC_SIGN=$requested ama eksik:$missing (dal derlemesi 'imza' ortamina erisemez). Bu derleme ad-hoc imzalanir; izinler guncellemede korunmaz."
  sign_mode="adhoc"
}

# Notarization kimligi: API anahtari (p8 + anahtar kimligi + yayinci kimligi) ya da Apple ID
# (+ uygulamaya ozel parola + takim kimligi). notary_missing eksikleri " AD" bicimiyle yazar
# (bos cikti = tamam). Bir yoldan herhangi bir parca verilmisse o yolun eksikleri raporlanir.
notary_kind() {
  if [[ -n "${SENSE_NOTARY_KEY_P8:-}${SENSE_NOTARY_KEY_ID:-}${SENSE_NOTARY_ISSUER_ID:-}" ]]; then
    echo api
  elif [[ -n "${SENSE_NOTARY_APPLE_ID:-}${SENSE_NOTARY_PASSWORD:-}${SENSE_NOTARY_TEAM_ID:-}" ]]; then
    echo appleid
  else
    echo none
  fi
}

notary_missing() {
  case "$(notary_kind)" in
    api)
      [[ -n "${SENSE_NOTARY_KEY_P8:-}" ]] || printf ' SENSE_NOTARY_KEY_P8'
      [[ -n "${SENSE_NOTARY_KEY_ID:-}" ]] || printf ' SENSE_NOTARY_KEY_ID'
      [[ -n "${SENSE_NOTARY_ISSUER_ID:-}" ]] || printf ' SENSE_NOTARY_ISSUER_ID'
      ;;
    appleid)
      [[ -n "${SENSE_NOTARY_APPLE_ID:-}" ]] || printf ' SENSE_NOTARY_APPLE_ID'
      [[ -n "${SENSE_NOTARY_PASSWORD:-}" ]] || printf ' SENSE_NOTARY_PASSWORD'
      [[ -n "${SENSE_NOTARY_TEAM_ID:-}" ]] || printf ' SENSE_NOTARY_TEAM_ID'
      ;;
    *)
      printf ' notarization-kimligi(SENSE_NOTARY_KEY_P8+SENSE_NOTARY_KEY_ID+SENSE_NOTARY_ISSUER_ID ya da SENSE_NOTARY_APPLE_ID+SENSE_NOTARY_PASSWORD+SENSE_NOTARY_TEAM_ID)'
      ;;
  esac
}

# GitHub sirlari gunlukte zaten maskelenir; turetilmis ve kimlik degerleri icin ayrica ::add-mask::.
mask_value() {
  if [[ -n "${1:-}" ]]; then
    printf '::add-mask::%s\n' "$1"
  fi
  return 0
}

# notarytool kimlik argumanlarini notary_args'a yazar (p8 gecici dosyaya, 600 izniyle).
prepare_notary_args() {
  local missing
  missing=$(notary_missing)
  [[ -z "$missing" ]] || fail "Notarization kimligi eksik:$missing"
  mask_value "${SENSE_NOTARY_KEY_P8:-}"
  mask_value "${SENSE_NOTARY_KEY_ID:-}"
  mask_value "${SENSE_NOTARY_ISSUER_ID:-}"
  mask_value "${SENSE_NOTARY_APPLE_ID:-}"
  mask_value "${SENSE_NOTARY_PASSWORD:-}"
  mask_value "${SENSE_NOTARY_TEAM_ID:-}"
  if [[ "$(notary_kind)" == "api" ]]; then
    notary_key_file=$(umask 077 && mktemp -t sense-notary)
    if ! printf '%s' "$SENSE_NOTARY_KEY_P8" | base64 -D > "$notary_key_file" 2>/dev/null; then
      remove_notary_key
      fail "SENSE_NOTARY_KEY_P8 base64 olarak cozulemedi"
    fi
    notary_args=(--key "$notary_key_file" --key-id "$SENSE_NOTARY_KEY_ID" --issuer "$SENSE_NOTARY_ISSUER_ID")
  else
    notary_args=(--apple-id "$SENSE_NOTARY_APPLE_ID" --password "$SENSE_NOTARY_PASSWORD" --team-id "$SENSE_NOTARY_TEAM_ID")
  fi
}

remove_notary_key() {
  [[ -n "$notary_key_file" ]] || return 0
  rm -f "$notary_key_file"
  notary_key_file=""
}

remove_signing_keychain() {
  [[ -n "$sign_keychain" ]] || return 0
  if [[ ${#original_keychains[@]} -gt 0 ]]; then
    security list-keychains -d user -s "${original_keychains[@]}" >/dev/null 2>&1 || true
  fi
  security delete-keychain "$sign_keychain" >/dev/null 2>&1 || true
  rm -f "$sign_keychain"
  sign_keychain=""
}

# Sertifikayi (SENSE_MAC_CERT_P12 + parola) gecici, rastgele parolali bir anahtar zincirine alir
# ve sign_identity'yi ayarlar. p12 dosyasi iceri alinir alinmaz silinir; zincir imzadan sonra
# remove_signing_keychain ile silinir. Sir degerleri yazdirilmaz.
import_signing_cert() {
  local expected_sha1 keychain_password p12_file imported line
  expected_sha1=$(lower "${SENSE_MAC_CERT_SHA1:-}")
  sign_keychain="$(mktemp -u "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/sense-sign.XXXXXXXX").keychain-db"
  keychain_password=$(openssl rand -hex 24)

  original_keychains=()
  while IFS= read -r line; do
    line=${line#*\"}
    line=${line%\"*}
    if [[ -n "$line" ]]; then
      original_keychains+=("$line")
    fi
  done < <(security list-keychains -d user)

  security create-keychain -p "$keychain_password" "$sign_keychain"
  security set-keychain-settings -lut 21600 "$sign_keychain"
  security unlock-keychain -p "$keychain_password" "$sign_keychain"

  p12_file=$(umask 077 && mktemp -t sense-cert)
  if ! printf '%s' "$SENSE_MAC_CERT_P12" | base64 -D > "$p12_file" 2>/dev/null; then
    rm -f "$p12_file"
    fail "SENSE_MAC_CERT_P12 base64 olarak cozulemedi"
  fi
  if ! security import "$p12_file" -f pkcs12 -k "$sign_keychain" -P "$SENSE_MAC_CERT_PASSWORD" \
    -T /usr/bin/codesign >/dev/null 2>&1; then
    rm -f "$p12_file"
    fail "Sertifika anahtar zincirine alinamadi (p12 ya da parola yanlis)"
  fi
  rm -f "$p12_file"
  # codesign'in ozel anahtari parola sormadan kullanabilmesi icin.
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" \
    "$sign_keychain" >/dev/null
  if [[ ${#original_keychains[@]} -gt 0 ]]; then
    security list-keychains -d user -s "$sign_keychain" "${original_keychains[@]}" >/dev/null
  else
    security list-keychains -d user -s "$sign_keychain" >/dev/null
  fi

  if [[ "$sign_mode" == "developer_id" ]]; then
    # p12'deki gecerli "Developer ID Application" kimligi tam bir tane olmali (ara sertifikalar
    # kimlik sayilmaz). Parmak izi degiskeni verilmisse o kimlikle eslesmeli.
    local ids count
    ids=$(security find-identity -v -p codesigning "$sign_keychain" | awk '/"Developer ID Application:/ {print $2}')
    count=$(printf '%s' "$ids" | grep -c . || true)
    [[ "$count" == "1" ]] \
      || fail "p12'de tam bir gecerli 'Developer ID Application' kimligi olmali (bulunan: $count); kendinden imzali ya da baska turde sertifika olabilir (docs/imzalama.md)"
    if [[ -n "$expected_sha1" && "$(lower "$ids")" != "$expected_sha1" ]]; then
      fail "Zincirdeki Developer ID kimligi SENSE_MAC_CERT_SHA1 ile ayni degil (gelen: $(lower "$ids"))"
    fi
    sign_identity=$(tr 'a-f' 'A-F' <<<"$ids")
    echo "Developer ID sertifikasi gecici anahtar zincirine alindi (sha1 $(lower "$ids"))"
    return 0
  fi

  # Sir (p12) ile degisken (parmak izi) ayni sertifikayi gostermeli.
  imported=$(security find-certificate -a -Z "$sign_keychain" | awk '/^SHA-1 hash:/ {print $3}')
  [[ "$(lower "$imported")" == "$expected_sha1" ]] \
    || fail "Zincirdeki sertifika SENSE_MAC_CERT_SHA1 ile ayni degil (gelen: $(lower "$imported" | tr '\n' ' '))"
  sign_identity=$(tr 'a-f' 'A-F' <<<"$expected_sha1")
  echo "Imza sertifikasi gecici anahtar zincirine alindi (sha1 $expected_sha1)"
}

# Belirlenmis gereksinim (DR) paket kimligini ve sertifika ozetini icermeli: macOS izinleri
# (TCC) yeni surumun bu DR'yi saglamasina bakar.
check_designated_requirement() {
  local app=$1 bundle_id=$2 sha1 requirement
  sha1=$(lower "$3")
  requirement=$(codesign -d -r- "$app" 2>&1 | grep -E '^(# )?designated => ' || true)
  echo "DR: ${requirement:-okunamadi}"
  grep -Fq "identifier \"$bundle_id\"" <<<"$requirement" \
    || fail "DR paket kimligini icermiyor: identifier \"$bundle_id\""
  lower "$requirement" | grep -Fq "certificate leaf = H\"$sha1\"" \
    || fail "DR sertifika ozetini icermiyor: certificate leaf = H\"$sha1\""
  # Metin yetmez: imza bu gereksinimi kriptografik olarak da saglamali (codesign -R).
  codesign --verify --strict -R="identifier \"$bundle_id\" and certificate leaf = H\"$sha1\"" "$app" \
    || fail "Imza gereksinimi saglamiyor: identifier \"$bundle_id\" and certificate leaf = H\"$sha1\""
}

# Icten disa imza: once cerceveler ve yardimci ikililer, en son entitlements ile uygulama.
#   sign_bundle <uygulama> <imza entitlements dosyasi> <ana ikili adi> <paket kimligi>
sign_bundle() {
  local app=$1 signing_entitlements=$2 executable=$3 bundle_id=$4
  local sign_args=(--force --options runtime --sign "$sign_identity")
  local app_args=()
  local frameworks_path="$app/Contents/Frameworks" code framework helper
  if [[ "$sign_mode" == "developer_id" ]]; then
    # Apple zaman damgasi (notarization icin zorunlu); DR, codesign'in Developer ID icin urettigi
    # standart gereksinim (anchor apple generic + paket kimligi + takim kimligi) kalir.
    sign_args+=(--timestamp --keychain "$sign_keychain")
  elif [[ "$sign_mode" == "cert" ]]; then
    # Zaman damgasi yok: Apple'in sunucusu yalniz Apple sertifikalarina hizmet verir.
    sign_args+=(--timestamp=none --keychain "$sign_keychain")
    # DR acikca yazilir: codesign'in kendi sectigi bicime (leaf / root) bagli kalmasin.
    app_args+=(--requirements "=designated => identifier \"$bundle_id\" and certificate leaf = H\"$(lower "$sign_identity")\"")
  fi

  if [[ -d "$frameworks_path" ]]; then
    while IFS= read -r -d '' code; do
      if file -b "$code" | grep -q 'Mach-O'; then
        codesign "${sign_args[@]}" "$code"
      fi
    done < <(find "$frameworks_path" -type f -print0)
    while IFS= read -r -d '' framework; do
      codesign "${sign_args[@]}" "$framework"
    done < <(find "$frameworks_path" -depth -type d -name '*.framework' -print0)
  fi

  # Developer ID: notarization her Mach-O'nun imzali olmasini ister; Frameworks disinda da
  # (Resources, PlugIns, XPCServices, Library) ikili varsa onlar da, uygulamadan once imzalanir.
  if [[ "$sign_mode" == "developer_id" ]]; then
    local extra_dir
    for extra_dir in Resources PlugIns XPCServices Library; do
      [[ -d "$app/Contents/$extra_dir" ]] || continue
      while IFS= read -r -d '' code; do
        if file -b "$code" | grep -q 'Mach-O'; then
          codesign "${sign_args[@]}" "$code"
        fi
      done < <(find "$app/Contents/$extra_dir" -type f -print0)
    done
  fi

  while IFS= read -r -d '' helper; do
    [[ "$(basename "$helper")" == "$executable" ]] && continue
    if file -b "$helper" | grep -q 'Mach-O'; then
      codesign "${sign_args[@]}" "$helper"
    fi
  done < <(find "$app/Contents/MacOS" -type f -print0)

  codesign "${sign_args[@]}" ${app_args[@]+"${app_args[@]}"} --generate-entitlement-der \
    --entitlements "$signing_entitlements" "$app"
}

# codesign --verify; her hata durdurur. Kendinden imzali sertifikada da cikis 0 (olculdu: kosu
# 44928861832, macos-26: "valid on disk" + "satisfies its Designated Requirement"); bu yuzden
# CSSMERR_TP_NOT_TRUSTED icin istisna YOK.
verify_code() {
  local app=$1 output status=0
  output=$(codesign --verify --deep --strict --verbose=2 "$app" 2>&1) || status=$?
  echo "$output"
  [[ "$status" -eq 0 ]] || fail "codesign --verify dustu (cikis $status)"
}

# Ortak giris denetimi: uygulama klasoru ve surum.
check_inputs() {
  [[ "$2" =~ ^[1-9][0-9]{0,5}$ ]] || fail "Surum duz sayi olmali, gelen: '$2'"
  [[ -d "$1" ]] || fail "Uygulama bulunamadi: $1"
  [[ "$(basename "$1")" == "$BUNDLE_NAME.app" ]] \
    || fail "Uygulama klasoru $BUNDLE_NAME.app olmali, gelen: $(basename "$1")"
}

# Paket adimi: imza yolu uygulamanin kendi imzasindan okunur (sir gerekmez).
detect_sign_mode() {
  local app=$1 signature
  signature=$(codesign -dv --verbose=4 "$app" 2>&1) || fail "Uygulama imzali degil"
  if grep -q '^Signature=adhoc$' <<<"$signature"; then
    sign_mode="adhoc"
    if [[ "${GITHUB_REF_TYPE:-}" == "tag" && "${SENSE_MAC_SIGN:-adhoc}" != "adhoc" ]]; then
      fail "SENSE_MAC_SIGN=${SENSE_MAC_SIGN:-} ama uygulama ad-hoc imzali; yayin (etiket) derlemesi sertifikasiz cikmaz"
    fi
  elif grep -q '^Authority=Developer ID Application:' <<<"$signature"; then
    sign_mode="developer_id"
  else
    sign_mode="cert"
    [[ "${SENSE_MAC_CERT_SHA1:-}" =~ ^[0-9A-Fa-f]{40}$ ]] \
      || fail "Uygulama sertifikayla imzali ama SENSE_MAC_CERT_SHA1 40 hex degil"
  fi
}

cmd_sign() {
local app_path=${1:?uygulama yolu}
local entitlements=${2:?entitlements dosyasi}
local sense_version=${3:?Sense surum numarasi}
local executable bundle_id locale signing_entitlements

check_inputs "$app_path" "$sense_version"
[[ -f "$entitlements" ]] || fail "Entitlements bulunamadi: $entitlements"

# --- 1. Marka denetimi -----------------------------------------------------------------------
executable=$(plist_get "$app_path" CFBundleExecutable)
[[ "$executable" == "$BUNDLE_NAME" ]] || fail "CFBundleExecutable '$executable', beklenen '$BUNDLE_NAME'"
[[ "$(plist_get "$app_path" CFBundleName)" == "$DISPLAY_NAME" ]] \
  || fail "CFBundleName '$(plist_get "$app_path" CFBundleName)', beklenen '$DISPLAY_NAME'"

# --- 2. Finder'da gorunen ad -----------------------------------------------------------------
# Finder yerellestirilmis adi yalniz Info.plist'teki CFBundleDisplayName dosya sistemi adiyla
# ayni ise gosterir (Apple: CFBundleDisplayName). Bu yuzden duz deger klasor adi olur, gorunen
# "Sense Remote" InfoPlist.strings'ten gelir.
"$PLIST_BUDDY" -c "Set :CFBundleDisplayName $BUNDLE_NAME" "$app_path/Contents/Info.plist"
"$PLIST_BUDDY" -c "Delete :LSHasLocalizedDisplayName" "$app_path/Contents/Info.plist" 2>/dev/null || true
"$PLIST_BUDDY" -c "Add :LSHasLocalizedDisplayName bool true" "$app_path/Contents/Info.plist"
# Sense surum numarasi (duz sayi): guncelleme kodu kurulu paketin surumunu buradan okur
# (CFBundleShortVersionString RustDesk taban surumudur).
"$PLIST_BUDDY" -c "Delete :SenseRemoteVersion" "$app_path/Contents/Info.plist" 2>/dev/null || true
"$PLIST_BUDDY" -c "Add :SenseRemoteVersion string $sense_version" "$app_path/Contents/Info.plist"
for locale in en tr; do
  mkdir -p "$app_path/Contents/Resources/$locale.lproj"
  printf '"CFBundleDisplayName" = "%s";\n"CFBundleName" = "%s";\n' "$DISPLAY_NAME" "$DISPLAY_NAME" \
    > "$app_path/Contents/Resources/$locale.lproj/InfoPlist.strings"
done

# --- 3. Imza (ad-hoc ya da sertifika) ----------------------------------------------------------
# build.py 'service' ikilisini derlemeden sonra kopyaladigi icin Xcode'un imzasi zaten gecersiz.
# Hardened runtime ACIK (G4-3): kod enjeksiyonu (DYLD_INSERT_LIBRARIES, task_for_pid) kapanir.
# Iki yolda da Team ID olmadigi icin kitaplik dogrulamasi uygulamanin kendi cercevelerini de
# reddeder; bu yuzden imzaya YALNIZ disable-library-validation eklenir (depodaki entitlements
# dosyasi degismez). allow-dyld-environment-variables bilerek eklenmez.
bundle_id=$(plist_get "$app_path" CFBundleIdentifier)
resolve_sign_mode
echo "== imza yolu: $sign_mode"
# Imza yolu BURADA, derlenen kod calismadan once belirlenir ve is ciktisi olur (workflow
# "macos-notarize" kararini ve yayin kosullarini buna baglar). Paket adimi ayrica imzadan okur;
# ikisi uyusmazsa is duser.
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "sign_mode=$sign_mode" >> "$GITHUB_OUTPUT"
fi
if [[ "$sign_mode" == "cert" || "$sign_mode" == "developer_id" ]]; then
  trap remove_signing_keychain EXIT
  import_signing_cert
fi

signing_entitlements=$(mktemp -t sense-entitlements)
cp "$entitlements" "$signing_entitlements"
"$PLIST_BUDDY" -c "Delete :$LIBRARY_VALIDATION_KEY" "$signing_entitlements" 2>/dev/null || true
"$PLIST_BUDDY" -c "Add :$LIBRARY_VALIDATION_KEY bool true" "$signing_entitlements"
if grep -q "$DYLD_ENV_KEY" "$signing_entitlements"; then
  fail "Entitlements $DYLD_ENV_KEY iceriyor; hardened runtime'i deler"
fi

sign_bundle "$app_path" "$signing_entitlements" "$executable" "$bundle_id"
rm -f "$signing_entitlements"
# Imza bitti: ozel anahtar bu noktadan sonra kosucuda durmaz.
remove_signing_keychain
trap - EXIT
echo "Imza tamam ($sign_mode). Paket ve dogrulama ayri, sirsiz adimda (package)."
}

cmd_package() {
local app_path=${1:?uygulama yolu}
local sense_version=${2:?Sense surum numarasi}
local out_dir=${3:?cikti klasoru}
local executable bundle_id dmg_path create_dmg mounted_app
local key finder_name signature nested actual_entitlements audio_input library_validation
local spctl_status spctl_output reported_version dmg_size dmg_sha256 sign_label

check_inputs "$app_path" "$sense_version"
executable=$(plist_get "$app_path" CFBundleExecutable)
bundle_id=$(plist_get "$app_path" CFBundleIdentifier)
detect_sign_mode "$app_path"
echo "== imza yolu (imzadan okundu): $sign_mode"
[[ "$(plist_get "$app_path" SenseRemoteVersion)" == "$sense_version" ]] \
  || fail "Info.plist SenseRemoteVersion '$sense_version' degil (imza adimi baska surumle calismis)"

# --- 4. dmg ----------------------------------------------------------------------------------
mkdir -p "$out_dir"
dmg_path="$out_dir/$BUNDLE_NAME-$sense_version.dmg"
rm -f "$dmg_path"

# create-dmg'nin ayirma denemesi CI'da yetmeyebiliyor (RustDesk'in is akisindaki ayni yama).
create_dmg=$(readlink -f "$(command -v create-dmg)")
sed -i -e 's/MAXIMUM_UNMOUNTING_ATTEMPTS=3/MAXIMUM_UNMOUNTING_ATTEMPTS=7/' "$create_dmg"

create-dmg \
  --volname "$DISPLAY_NAME" \
  --window-size 800 400 \
  --icon-size 100 \
  --icon "$BUNDLE_NAME.app" 200 190 \
  --hide-extension "$BUNDLE_NAME.app" \
  --app-drop-link 600 185 \
  "$dmg_path" "$app_path"

# --- 5. dmg icerigini dogrula ----------------------------------------------------------------
# mount_point bilerek yerel degil: detach, main bittikten sonra (EXIT) da calisabilir.
mount_point=$(mktemp -d)
hdiutil attach "$dmg_path" -nobrowse -readonly -mountpoint "$mount_point" >/dev/null
# shellcheck disable=SC2317  # trap ile cagrilir
detach() { hdiutil detach "$mount_point" -force >/dev/null 2>&1 || true; }
trap detach EXIT

mounted_app="$mount_point/$BUNDLE_NAME.app"
echo "== dmg icerigi"
ls -la "$mount_point"
[[ -d "$mounted_app" ]] || fail "dmg icinde $BUNDLE_NAME.app yok"
[[ -L "$mount_point/Applications" && "$(readlink "$mount_point/Applications")" == "/Applications" ]] \
  || fail "dmg icinde Applications kisayolu yok"
if find "$mount_point" -maxdepth 1 -iname '*rustdesk*' | grep -q .; then
  fail "dmg kokunde RustDesk adli dosya var"
fi

echo "== uygulama adi ve kimligi"
for key in CFBundleName CFBundleDisplayName CFBundleExecutable CFBundleIdentifier \
  CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion SenseRemoteVersion; do
  echo "$key=$(plist_get "$mounted_app" "$key")"
done
[[ "$(plist_get "$mounted_app" SenseRemoteVersion)" == "$sense_version" ]] \
  || fail "Info.plist SenseRemoteVersion '$sense_version' degil"
# Finder'in gosterecegi ad; denetim bilgi amaclidir (yerellestirme kosucunun diline bagli).
finder_name=$(SENSE_APP_PATH="$mounted_app" swift -e \
  'import Foundation; print(FileManager.default.displayName(atPath: ProcessInfo.processInfo.environment["SENSE_APP_PATH"]!))' \
  2>/dev/null || true)
echo "Finder adi: ${finder_name:-okunamadi}"
if [[ "$finder_name" != "$DISPLAY_NAME" ]]; then
  echo "::warning title=Finder adi::Beklenen '$DISPLAY_NAME', gorunen '${finder_name:-okunamadi}'"
fi

echo "== codesign"
verify_code "$mounted_app"
signature=$(codesign -dv --verbose=4 "$mounted_app" 2>&1)
echo "$signature"
if [[ "$sign_mode" == "developer_id" ]]; then
  grep -q '^Authority=Developer ID Application:' <<<"$signature" \
    || fail "Imza 'Developer ID Application' sertifikasiyla atilmamis"
  grep -q '^Authority=Developer ID Certification Authority$' <<<"$signature" \
    || fail "Sertifika zinciri 'Developer ID Certification Authority' ile bitmiyor"
  grep -Eq '^TeamIdentifier=[A-Z0-9]{10}$' <<<"$signature" || fail "TeamIdentifier okunamadi (Developer ID imzasi bekleniyordu)"
  grep -q '^Timestamp=' <<<"$signature" || fail "Imzada guvenli zaman damgasi yok (--timestamp)"
  check_developer_id_requirement "$mounted_app" "$bundle_id"
elif [[ "$sign_mode" == "cert" ]]; then
  if grep -q '^Signature=adhoc$' <<<"$signature"; then
    fail "Imza ad-hoc; sertifika imzasi bekleniyordu"
  fi
  grep -Fxq "Authority=$CERT_COMMON_NAME" <<<"$signature" \
    || fail "Imza '$CERT_COMMON_NAME' sertifikasiyla atilmamis"
  check_designated_requirement "$mounted_app" "$bundle_id" "$SENSE_MAC_CERT_SHA1"
else
  grep -q '^Signature=adhoc$' <<<"$signature" || fail "Imza ad-hoc degil"
fi
if [[ "$sign_mode" != "developer_id" ]]; then
  grep -q '^TeamIdentifier=not set$' <<<"$signature" || fail "TeamIdentifier olmamali (Apple Developer ID yok)"
fi
# G4-3: hardened runtime bayragi, or. "flags=0x10002(adhoc,runtime)".
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([a-z,-]*runtime[a-z,-]*\)' <<<"$signature"   || fail "Hardened runtime bayragi yok (codesign flags)"
# Yardimci ikili ve Rust kitapligi da runtime ile imzali olmali.
for nested in "Contents/MacOS/service" "Contents/Frameworks/liblibrustdesk.dylib"; do
  if [[ -e "$mounted_app/$nested" ]]; then
    codesign -dv "$mounted_app/$nested" 2>&1 | grep -Eq 'flags=0x[0-9a-f]+\([a-z,-]*runtime'       || fail "$nested hardened runtime ile imzali degil"
  fi
done
actual_entitlements=$(codesign -d --entitlements :- "$mounted_app" 2>/dev/null)
audio_input=$(plutil -extract 'com\.apple\.security\.device\.audio-input' raw - <<<"$actual_entitlements")
[[ "$audio_input" == "true" ]] || fail "audio-input entitlement eksik"
library_validation=$(plutil -extract 'com\.apple\.security\.cs\.disable-library-validation' raw -   <<<"$actual_entitlements")
[[ "$library_validation" == "true" ]] || fail "disable-library-validation entitlement eksik"
if grep -q "$DYLD_ENV_KEY" <<<"$actual_entitlements"; then
  fail "Imzada $DYLD_ENV_KEY var"
fi
echo "entitlements:"
echo "$actual_entitlements"
file -b "$mounted_app/Contents/MacOS/$executable"
lipo -archs "$mounted_app/Contents/MacOS/$executable" | grep -qx 'arm64' \
  || fail "Uygulama yalniz arm64 olmali"

# Gatekeeper: Developer ID / notarization olmadigi icin RET beklenir. Kabul edilirse (kosucuda
# degerlendirme kapali olabilir) durdurmaz, ama Developer ID kaynagi gorulurse hata.
echo "== spctl (ret beklenir)"
spctl --status 2>&1 || true
spctl_status=0
spctl_output=$(spctl --assess --type execute -vv "$mounted_app" 2>&1) || spctl_status=$?
echo "$spctl_output"
echo "spctl cikis kodu: $spctl_status"
if [[ "$sign_mode" == "developer_id" ]]; then
  # Notarization bu adimdan SONRA (notarize); simdilik yalniz bilgi. Kesin denetim verify-notarized'da.
  echo "(developer_id: Gatekeeper kesin denetimi notarization'dan sonra)"
else
  if grep -Eqi 'Developer ID|Notarized' <<<"$spctl_output"; then
    fail "spctl Developer ID / notarization bildirdi; bu derlemede Apple sertifikasi olmamali"
  fi
  if [[ "$spctl_status" -eq 0 ]]; then
    echo "::warning title=spctl::Notarization'siz uygulama kabul edildi (beklenen: rejected)"
  fi
fi

# Ikili gercekten calisiyor mu (cerceveler bu imza + hardened runtime ile yukleniyor mu):
# dyld cerceveleri acilista yukler, yuklenemezse bu adim duser. Cikti RustDesk taban surumu.
echo "== --version"
if [[ "$(uname -m)" == "arm64" ]]; then
  reported_version=$(perl -e 'alarm 120; exec @ARGV' "$mounted_app/Contents/MacOS/$executable" --version)
  echo "--version: $reported_version"
  [[ "$reported_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || fail "--version beklenmeyen cikti: '$reported_version'"
  if [[ -n "${EXPECTED_BASE_VERSION:-}" && "$reported_version" != "$EXPECTED_BASE_VERSION" ]]; then
    fail "--version '$reported_version', beklenen '$EXPECTED_BASE_VERSION'"
  fi
else
  # Intel kosucuda arm64 ikilisi calistirilamaz: dosya denetimi ile yetinilir (lipo/Info.plist yukarida).
  echo "Kosucu $(uname -m): uygulama calistirilmaz"
  [[ -x "$mounted_app/Contents/MacOS/$executable" ]] || fail "Ikili yok ya da calistirilabilir degil"
  file "$mounted_app/Contents/MacOS/$executable"
  lipo -info "$mounted_app/Contents/MacOS/$executable"
  plist_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$mounted_app/Contents/Info.plist")
  echo "Info.plist surumu: $plist_version"
  [[ "$plist_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || fail "Info.plist surumu beklenmeyen: '$plist_version'"
fi

detach
trap - EXIT

echo "== paket"
dmg_size=$(stat -f %z "$dmg_path")
dmg_sha256=$(shasum -a 256 "$dmg_path" | cut -d' ' -f1)
echo "dosya: $(basename "$dmg_path")"
echo "boyut: $dmg_size bayt"
echo "sha256: $dmg_sha256"
case "$sign_mode" in
  developer_id) sign_label="Apple Developer ID" ;;
  cert) sign_label="kalici sertifika (kendinden imzali, sha1 $(lower "$SENSE_MAC_CERT_SHA1"))" ;;
  *) sign_label="ad-hoc" ;;
esac
echo "imza: $sign_label"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "sign_mode=$sign_mode" >> "$GITHUB_OUTPUT"
fi
# developer_id: ozet notarization'dan sonra (verify-notarized) yazilir; dmg henuz son hali degil.
if [[ -n "${GITHUB_STEP_SUMMARY:-}" && "$sign_mode" != "developer_id" ]]; then
  {
    echo "### macOS paketi ($sign_label; notarization yok)"
    echo "- Dosya: \`$(basename "$dmg_path")\`"
    echo "- Boyut: $dmg_size bayt"
    echo "- SHA-256: \`$dmg_sha256\`"
    echo "- Imza: $sign_label + hardened runtime; Gatekeeper ilk acilista uyarir (Sistem Ayarlari > Gizlilik ve Guvenlik > Yine de Ac)"
  } >> "$GITHUB_STEP_SUMMARY"
fi
}

# Developer ID imzasinin gereksinimi: Apple kok sertifikasina bagli, paket kimligi ve takim
# kimligiyle. (Kendinden imzali yoldaki sha1 DR'sinin karsiligi.)
check_developer_id_requirement() {
  local app=$1 bundle_id=$2 requirement
  requirement=$(codesign -d -r- "$app" 2>&1 | grep -E '^(# )?designated => ' || true)
  echo "DR: ${requirement:-okunamadi}"
  grep -Fq "identifier \"$bundle_id\"" <<<"$requirement" \
    || fail "DR paket kimligini icermiyor: identifier \"$bundle_id\""
  grep -Fq 'anchor apple generic' <<<"$requirement" \
    || fail "DR 'anchor apple generic' icermiyor (Developer ID imzasi degil)"
  grep -Fq 'certificate leaf[subject.OU]' <<<"$requirement" \
    || fail "DR takim kimligini (subject.OU) icermiyor"
}

# Yalniz developer_id. Sirlar BU adimda: p12 (dmg imzasi) ve notarization kimligi. Derlenen kod
# calistirilmaz; yalnizca codesign, notarytool ve stapler dmg dosyasina uygulanir.
cmd_notarize() {
  local dmg=${1:?dmg yolu}
  local result status submission_id
  [[ "${SENSE_MAC_SIGN:-}" == "developer_id" ]] || fail "notarize yalniz SENSE_MAC_SIGN=developer_id iken calisir"
  [[ -f "$dmg" ]] || fail "dmg bulunamadi: $dmg"
  [[ -n "${SENSE_MAC_CERT_P12:-}" && -n "${SENSE_MAC_CERT_PASSWORD:-}" ]] \
    || fail "SENSE_MAC_CERT_P12 / SENSE_MAC_CERT_PASSWORD eksik"
  sign_mode="developer_id"
  trap 'remove_signing_keychain; remove_notary_key' EXIT
  prepare_notary_args

  # dmg'nin kendisi de Developer ID ile imzalanir (Gatekeeper "install" denetimi icin).
  import_signing_cert
  codesign --force --sign "$sign_identity" --keychain "$sign_keychain" --timestamp "$dmg"
  codesign --verify --verbose=2 "$dmg"
  # Ozel anahtar bu noktadan sonra kosucuda durmaz.
  remove_signing_keychain

  echo "== notarytool submit (--wait; Apple'in yanitina gore dakikalar surebilir)"
  status=0
  result=$(xcrun notarytool submit "$dmg" "${notary_args[@]}" --wait --timeout 50m --output-format json) || status=$?
  submission_id=$(plutil -extract id raw -o - - <<<"$result" 2>/dev/null || true)
  echo "notarytool cikis kodu: $status; gonderi: ${submission_id:-okunamadi}"
  if [[ "$(plutil -extract status raw -o - - <<<"$result" 2>/dev/null || true)" != "Accepted" ]]; then
    if [[ -n "$submission_id" ]]; then
      echo "== notarytool log"
      xcrun notarytool log "$submission_id" "${notary_args[@]}" || true
    fi
    fail "Notarization kabul edilmedi (durum: $(plutil -extract status raw -o - - <<<"$result" 2>/dev/null || echo bilinmiyor))"
  fi
  xcrun stapler staple "$dmg"
  remove_notary_key
  trap - EXIT
  echo "Notarization tamam ve dmg zimbalandi. Dogrulama ayri, sirsiz adimda (verify-notarized)."
}

# Sirsiz. Notarization'dan sonra son dmg: zimba, Gatekeeper (install), dmg icindeki uygulamanin imzasi.
cmd_verify_notarized() {
  local dmg=${1:?dmg yolu}
  local mount_point app spctl_output spctl_status=0 dmg_size dmg_sha256
  [[ -f "$dmg" ]] || fail "dmg bulunamadi: $dmg"
  echo "== stapler validate"
  xcrun stapler validate "$dmg" || fail "stapler validate dustu (dmg zimbali degil)"
  echo "== spctl -a -vvv -t install"
  spctl_output=$(spctl -a -vvv -t install "$dmg" 2>&1) || spctl_status=$?
  echo "$spctl_output"
  [[ "$spctl_status" -eq 0 ]] || fail "spctl -t install dmg'yi reddetti (cikis $spctl_status)"
  grep -q 'source=Notarized Developer ID' <<<"$spctl_output" \
    || fail "spctl kaynagi 'Notarized Developer ID' degil"

  mount_point=$(mktemp -d)
  hdiutil attach "$dmg" -nobrowse -readonly -mountpoint "$mount_point" >/dev/null
  # shellcheck disable=SC2317  # trap ile cagrilir
  detach_verify() { hdiutil detach "$mount_point" -force >/dev/null 2>&1 || true; }
  trap detach_verify EXIT
  app="$mount_point/$BUNDLE_NAME.app"
  [[ -d "$app" ]] || fail "dmg icinde $BUNDLE_NAME.app yok"
  echo "== codesign --verify --deep --strict"
  codesign --verify --deep --strict --verbose=2 "$app" || fail "codesign --verify dustu"
  echo "== spctl -a -vvv -t execute (uygulama)"
  spctl_status=0
  spctl_output=$(spctl -a -vvv -t execute "$app" 2>&1) || spctl_status=$?
  echo "$spctl_output"
  if [[ "$spctl_status" -ne 0 ]]; then
    echo "::warning title=spctl uygulama::dmg icindeki uygulama icin Gatekeeper kabul etmedi (cikis $spctl_status); dmg zimbali ve kabul edildi."
  fi
  detach_verify
  trap - EXIT

  dmg_size=$(stat -f %z "$dmg")
  dmg_sha256=$(shasum -a 256 "$dmg" | cut -d' ' -f1)
  echo "== paket (notarize edilmis, son hal)"
  echo "dosya: $(basename "$dmg")"
  echo "boyut: $dmg_size bayt"
  echo "sha256: $dmg_sha256"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    {
      echo "### macOS paketi (Apple Developer ID, notarize edilmis ve zimbalanmis)"
      echo "- Dosya: \`$(basename "$dmg")\`"
      echo "- Boyut: $dmg_size bayt"
      echo "- SHA-256: \`$dmg_sha256\`"
      echo "- Imza: Developer ID Application + hardened runtime + zaman damgasi; stapler ve spctl (install) gecti"
    } >> "$GITHUB_STEP_SUMMARY"
  fi
}

# Dogrudan calistirilinca alt komutu calistirir; kaynak olarak alininca (tools/sense-keys/test.sh)
# yalniz islevleri tanimlar.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  case "${1:-}" in
    sign)
      shift
      cmd_sign "$@"
      ;;
    package)
      shift
      cmd_package "$@"
      ;;
    notarize)
      shift
      cmd_notarize "$@"
      ;;
    verify-notarized)
      shift
      cmd_verify_notarized "$@"
      ;;
    *)
      echo "Kullanim: $0 sign <app> <entitlements> <surum> | package <app> <surum> <cikti> | notarize <dmg> | verify-notarized <dmg>" >&2
      exit 2
      ;;
  esac
fi
