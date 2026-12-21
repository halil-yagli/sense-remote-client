#!/usr/bin/env bash
# Sense Remote: ilk kurulum dumani (macOS). dmg'deki uygulamayi, Sense Remote'un HIC kurulmadigi
# bilgisayarda /Applications'a kopyalayip acar ve kurulum sihirbazinin acildigini dogrular.
# Sebep: Surum 14-19'da temiz Mac'te sihirbaz yerine ana pencere aciliyordu.
#
# Ekran goruntuden degil, kurulum sayfasinin kendi bildiriminden okunur:
#   ~/Library/Logs/SenseRemote/sense-events/<surec>.jsonl
#   {"c":"ui","k":"install_route","route":"wizard|upgrade|current"}
# Bildirim gelmezse sonuc BASARISIZDIR. Yalniz CI kosucusunda calisir.
#
# Kullanim: ilk-kurulum-dumani.sh <dmg> [cikti klasoru]
#           ilk-kurulum-dumani.sh --oz-deneme          (uygulama gerekmez)
set -euo pipefail

BEKLEME_SN="${BEKLEME_SN:-120}"

# Klasordeki olay dosyalarindan bildirilen ekranlar (satir basina bir).
rotalar() {
  local f
  for f in "$1"/*.jsonl; do
    [ -f "$f" ] || continue
    grep '"c":"ui"' "$f" | grep '"k":"install_route"' \
      | sed -nE 's/.*"route":"([a-z]+)".*/\1/p' || true
  done
}

# 0 = yalniz beklenen ekran bildirildi; degilse nedeni yazar.
karar() { # <bildirilenler> <beklenen>
  if [ -z "$1" ]; then echo "kurulum ekrani bildirimi gelmedi (beklenen '$2')"; return 1; fi
  if grep -vx "$2" <<<"$1" >/dev/null; then
    echo "beklenen ekran '$2', acilan: $(tr '\n' ' ' <<<"$1")"; return 1
  fi
}

oz_deneme() {
  local d hata=0 bas='{"t":1,"c":"ui","k":"install_route","p":"main","s":"yok","route":"'
  d="$(mktemp -d)"
  dene() { # <ad> <gecer: 0|1> <icerik>
    local got=0
    printf '%s\n' "$3" > "$d/main.jsonl"
    karar "$(rotalar "$d")" wizard >/dev/null || got=1
    if [ "$got" = "$2" ]; then echo "ok   $1"; else echo "HATA $1"; hata=1; fi
  }
  dene "sihirbaz" 0 "${bas}wizard\"}"
  dene "guncelleme ekrani" 1 "${bas}upgrade\"}"
  dene "bildirim yok" 1 '{"c":"ui","k":"screen","name":"install_route"}'
  dene "yarim satir" 1 "${bas}wiz"
  dene "iki farkli bildirim" 1 "${bas}wizard\"}
${bas}upgrade\"}"
  rm "$d/main.jsonl"
  if karar "$(rotalar "$d")" wizard >/dev/null; then echo "HATA dosya yok"; hata=1; else echo "ok   dosya yok"; fi
  rm -rf "$d"
  return "$hata"
}

if [ "${1:-}" = "--oz-deneme" ]; then oz_deneme; exit; fi

[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Yalniz CI kosucusunda calisir" >&2; exit 2; }
DMG="${1:?dmg yolu}"
OUT="${2:-smoke-out}"
APP=/Applications/SenseRemote.app
LOGS="$HOME/Library/Logs/SenseRemote"
mkdir -p "$OUT"

basarisiz() {
  echo "BASARISIZ: $1" | tee -a "$OUT/ozet.txt"
  echo "::error title=Ilk kurulum dumani (Mac)::$1"
  exit 1
}

# On kosul: bu kosucuda Sense Remote izi olmamali; yoksa deneme "ilk kurulum" sayilmaz.
[ ! -e "$APP" ] || basarisiz "kosucu temiz degil: $APP var"
[ ! -e "/Library/Application Support/SenseRemote" ] || basarisiz "kosucu temiz degil: durum klasoru var"
rm -rf "$LOGS"

mnt="$(mktemp -d)"
temizle() {
  pkill -x SenseRemote >/dev/null 2>&1 || true
  hdiutil detach "$mnt" -force >/dev/null 2>&1 || true
  rm -rf "$APP"
}
trap temizle EXIT
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$mnt" >/dev/null
ditto "$mnt/SenseRemote.app" "$APP"
hdiutil detach "$mnt" -force >/dev/null

open "$APP" || basarisiz "uygulama acilamadi"
bildirilen=""
bas=$SECONDS
while [ $((SECONDS - bas)) -lt "$BEKLEME_SN" ]; do
  bildirilen="$(rotalar "$LOGS/sense-events")"
  [ -z "$bildirilen" ] || break
  sleep 1
done
sleep 2
bildirilen="$(rotalar "$LOGS/sense-events")"
echo "Bildirilen: ${bildirilen:-yok} ($((SECONDS - bas)) sn)" | tee -a "$OUT/ozet.txt"
screencapture -x "$OUT/ekran.png" >/dev/null 2>&1 || true
pgrep -lx SenseRemote | tee -a "$OUT/ozet.txt" || true
[ ! -d "$LOGS" ] || cp -R "$LOGS" "$OUT/log"
neden="$(karar "$bildirilen" wizard)" || basarisiz "$neden"
pgrep -x SenseRemote >/dev/null || basarisiz "ekran acildiktan sonra uygulama kapandi"
echo "BASARILI: ilk kurulumda sihirbaz acildi" | tee -a "$OUT/ozet.txt"
