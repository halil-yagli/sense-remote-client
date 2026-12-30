#!/usr/bin/env bash
# Sense Remote (#198): imzasiz iPhone uygulamasini (Runner.app.tgz) Apple Distribution
# sertifikasiyla imzalar, .ipa yapar ve TestFlight'a yukler. Yalniz sense-ios.yml "testflight" isi.
# Sir degerleri yazdirilmaz; sertifika gecici zincirde, hepsi cikista silinir.
set -euo pipefail

BUNDLE_ID="com.sensedepartment.remote"
fail() { echo "::error::$*"; exit 1; }

archive="${1:?kullanim: sense-ios-testflight.sh Runner.app.tgz}"
for v in SENSE_IOS_DIST_CERT_P12 SENSE_IOS_DIST_CERT_PASSWORD SENSE_IOS_PROFILE \
  SENSE_ASC_KEY_ID SENSE_ASC_ISSUER_ID SENSE_ASC_KEY_P8 SENSE_IOS_APPLE_ID; do
  [[ -n "${!v:-}" ]] || fail "$v eksik (GitHub 'ios-yayin' ortami)"
done
[[ "$SENSE_IOS_APPLE_ID" =~ ^[0-9]+$ ]] || fail "SENSE_IOS_APPLE_ID sayi olmali"
[[ "$SENSE_ASC_KEY_ID" =~ ^[A-Z0-9]+$ ]] || fail "SENSE_ASC_KEY_ID bicimi gecersiz"

umask 077
work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/sense-ios.XXXXXX")"
keychain="$work/sign.keychain-db"
api_key="$HOME/.appstoreconnect/private_keys/AuthKey_${SENSE_ASC_KEY_ID}.p8"
cleanup() {
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  rm -f "$api_key"
  rm -rf "$work"
}
trap cleanup EXIT

tar -C "$work" -xzf "$archive"
app="$work/Runner.app"
# umask 077 acilan uygulamaya da islendi; paketteki izinler normal olmali ($work zaten 0700).
chmod -R u+rwX,go+rX "$app"
info() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Info.plist"; }
[[ "$(info CFBundleIdentifier)" == "$BUNDLE_ID" ]] || fail "Paket kimligi $BUNDLE_ID degil"
short_version="$(info CFBundleShortVersionString)"
build_version="$(info CFBundleVersion)"

# Profil: dogru uygulama, magaza turu (cihaz listesi yok, hata ayiklama yok).
printf '%s' "$SENSE_IOS_PROFILE" | base64 -D > "$work/p.mobileprovision" || fail "SENSE_IOS_PROFILE base64 degil"
security cms -D -i "$work/p.mobileprovision" > "$work/p.plist" 2>/dev/null || fail "Profil okunamadi"
prof() { /usr/libexec/PlistBuddy -c "Print :$1" "$work/p.plist" 2>/dev/null; }
team="$(prof TeamIdentifier:0 || true)"
[[ -n "$team" && "$(prof Entitlements:application-identifier)" == "$team.$BUNDLE_ID" ]] \
  || fail "Profil bu uygulamanin degil"
if prof ProvisionedDevices >/dev/null; then fail "Profil App Store turunde degil"; fi
[[ "$(prof Entitlements:get-task-allow)" == "false" ]] || fail "Profil gelistirme turunde"
cp "$work/p.mobileprovision" "$app/embedded.mobileprovision"
chmod 644 "$app/embedded.mobileprovision"

cat > "$work/ent.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>application-identifier</key><string>$team.$BUNDLE_ID</string>
<key>com.apple.developer.team-identifier</key><string>$team</string>
<key>beta-reports-active</key><true/>
<key>get-task-allow</key><false/>
</dict></plist>
PLIST

pass="$(openssl rand -hex 24)"
security create-keychain -p "$pass" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$pass" "$keychain"
printf '%s' "$SENSE_IOS_DIST_CERT_P12" | base64 -D > "$work/c.p12" || fail "SENSE_IOS_DIST_CERT_P12 base64 degil"
security import "$work/c.p12" -f pkcs12 -k "$keychain" -P "$SENSE_IOS_DIST_CERT_PASSWORD" \
  -T /usr/bin/codesign >/dev/null || fail "Sertifika alinamadi (p12, parola ya da bicim)"
rm -f "$work/c.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$keychain" >/dev/null
# Is makinesi tek kullanimlik; zincir aramaya eklenir ki ara sertifikalar da bulunsun.
security list-keychains -d user -s "$keychain" "$HOME/Library/Keychains/login.keychain-db"
identity="$(security find-identity -v -p codesigning "$keychain" | awk '/Apple Distribution|iPhone Distribution/ {print $2; exit}')"
[[ -n "$identity" ]] || fail "Gecerli bir Apple Distribution sertifikasi yok"

# Icten disa: once cerceveler, sonra uygulama.
while IFS= read -r -d '' f; do
  codesign --force --timestamp=none --sign "$identity" --keychain "$keychain" "$f"
done < <(find "$app/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) -print0)
codesign --force --timestamp=none --sign "$identity" --keychain "$keychain" \
  --entitlements "$work/ent.plist" --generate-entitlement-der "$app"
codesign --verify --deep --strict "$app"

mkdir "$work/Payload"
mv "$app" "$work/Payload/"
(cd "$work" && zip -qry SenseRemote.ipa Payload)

mkdir -p "$(dirname "$api_key")"
printf '%s' "$SENSE_ASC_KEY_P8" | base64 -D > "$api_key" || fail "SENSE_ASC_KEY_P8 base64 degil"
echo "TestFlight'a yukleniyor: surum $short_version, derleme $build_version"
upload_log="$work/upload.log"
xcrun altool --upload-package "$work/SenseRemote.ipa" --type ios \
  --apple-id "$SENSE_IOS_APPLE_ID" --bundle-id "$BUNDLE_ID" \
  --bundle-version "$build_version" --bundle-short-version-string "$short_version" \
  --apiKey "$SENSE_ASC_KEY_ID" --apiIssuer "$SENSE_ASC_ISSUER_ID" 2>&1 | tee "$upload_log"
# altool'un cikis koduna tek basina guvenilmez.
if grep -qiE 'ERROR:|UPLOAD FAILED' "$upload_log"; then fail "TestFlight yuklemesi basarisiz"; fi
