#!/usr/bin/env bash
# TS14 ag kisma (macOS): dummynet ile gecikme, paket kaybi ve bant sinirlamasi.
# Yalniz ekibin kendi Mac'inde, ekip testi icin. Musteri bilgisayarinda calistirilmaz.
#
# Kullanim:
#   ./ag-kisma-mac.sh liste
#   sudo ./ag-kisma-mac.sh uygula <profil> [sure_sn]    # varsayilan 300 sn, sonra kendiliginden geri alinir
#   sudo ./ag-kisma-mac.sh kaldir
#   ./ag-kisma-mac.sh oz-deneme
#
# rtt_ms, uygulamanin olctugu gidis-donus gecikmesidir; her yone rtt/2 eklenir.
# Profiller kisma-profilleri.json'dan okunur (python3 gerekir, macOS'ta var).
set -u
PY="${PYTHON:-python3}"

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROFILLER="${KISMA_PROFILLERI:-$DIR/kisma-profilleri.json}"
ANKRAJ="sense.ts14"
PF_ONCEKI="/tmp/sense-ts14-pf-onceki.txt"

profil_oku() { # profil_oku <ad> -> "rtt kayip bant"
  "$PY" - "$PROFILLER" "$1" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
for p in d["profiller"]:
    if p["ad"] == sys.argv[2]:
        print(p["rtt_ms"], p["kayip_yuzde"], p["bant_kbit"])
        sys.exit(0)
sys.exit(3)
PY
}

yari_gecikme() { # rtt_ms -> her yon icin ms (tam sayi, yukari)
  echo $(( ($1 + 1) / 2 ))
}

plr_degeri() { # kayip yuzde -> 0..1 (dummynet plr)
  "$PY" -c "print(round(float('$1')/100.0, 4))"
}

dnctl_satiri() { # rtt kayip bant -> dnctl pipe config argumanlari
  local rtt="$1" kayip="$2" bant="$3" args
  args="delay $(yari_gecikme "$rtt")"
  [ "$kayip" != "0" ] && args="$args plr $(plr_degeri "$kayip")"
  [ "$bant" != "0" ] && args="$args bw ${bant}Kbit/s"
  echo "$args"
}

kaldir() {
  dnctl -q flush 2>/dev/null
  pfctl -q -a "$ANKRAJ" -F all 2>/dev/null
  pfctl -q -f /etc/pf.conf 2>/dev/null
  if [ -f "$PF_ONCEKI" ]; then
    # Eskiden pf kapaliysa kapali birak.
    if grep -q 'Status: Disabled' "$PF_ONCEKI"; then pfctl -q -d 2>/dev/null; fi
    rm -f "$PF_ONCEKI"
  fi
  echo "Kisma kaldirildi."
}

uygula() {
  local ad="$1" sure="${2:-300}" satir rtt kayip bant args
  [ "$(id -u)" = "0" ] || { echo "sudo ile calistir."; exit 2; }
  satir="$(profil_oku "$ad")" || { echo "Profil yok: $ad"; exit 2; }
  read -r rtt kayip bant <<<"$satir"
  args="$(dnctl_satiri "$rtt" "$kayip" "$bant")"
  pfctl -s info 2>/dev/null >"$PF_ONCEKI"
  trap 'kaldir; exit 0' INT TERM EXIT
  dnctl pipe 1 config $args || { echo "dnctl hata"; exit 1; }
  dnctl pipe 2 config $args || { echo "dnctl hata"; exit 1; }
  # Ana kural kumesine dummynet-anchor eklenir (macOS bunu ister); kaldirinca /etc/pf.conf geri yuklenir.
  { cat /etc/pf.conf; printf 'dummynet-anchor "%s"
anchor "%s"
' "$ANKRAJ" "$ANKRAJ"; } | pfctl -q -f - 2>/dev/null
  {
    echo "dummynet in all pipe 1"
    echo "dummynet out all pipe 2"
  } | pfctl -q -a "$ANKRAJ" -f - || { echo "pfctl hata"; exit 1; }
  pfctl -q -e 2>/dev/null
  echo "Kisma basladi: $ad (rtt=${rtt} ms => her yon $(yari_gecikme "$rtt") ms, kayip=%${kayip}, bant=${bant} kbit). En cok ${sure} sn."
  echo "Beklenen profil kisma-profilleri.json'daki 'beklenen' alanindadir; olcumu bu surede al."
  sleep "$sure"
}

liste() {
  "$PY" - "$PROFILLER" <<'PY'
import json, sys
for p in json.load(open(sys.argv[1], encoding="utf-8"))["profiller"]:
    print("%-14s rtt=%4s ms kayip=%%%s bant=%s kbit aktarma=%s beklenen=%s" % (
        p["ad"], p["rtt_ms"], p["kayip_yuzde"], p["bant_kbit"], p["aktarma"], p["beklenen"]))
PY
}

oz_deneme() {
  local hata=0
  esit() { if [ "$2" = "$3" ]; then echo "GECTI  $1"; else echo "DUSTU  $1 olan=$2 beklenen=$3"; hata=$((hata + 1)); fi; }
  esit "yari gecikme 150" "$(yari_gecikme 150)" "75"
  esit "yari gecikme 5 (yukari)" "$(yari_gecikme 5)" "3"
  esit "temiz profil" "$(dnctl_satiri 5 0 0)" "delay 3"
  esit "kayip+bant" "$(dnctl_satiri 200 1 4000)" "delay 100 plr 0.01 bw 4000Kbit/s"
  esit "profil okunur" "$(profil_oku esik-turuncu)" "150 0 0"
  profil_oku yok >/dev/null 2>&1; esit "olmayan profil hata" "$?" "3"
  if [ "$hata" -gt 0 ]; then echo "OZ DENEME DUSTU ($hata)"; exit 1; fi
  echo "OZ DENEME GECTI"
}

case "${1:-}" in
  liste) liste ;;
  uygula) shift; uygula "${1:-}" "${2:-300}" ;;
  kaldir) [ "$(id -u)" = "0" ] || { echo "sudo ile calistir."; exit 2; }; kaldir ;;
  oz-deneme) oz_deneme ;;
  *) echo "Kullanim: liste | uygula <profil> [sure_sn] | kaldir | oz-deneme"; exit 2 ;;
esac
