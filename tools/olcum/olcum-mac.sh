#!/usr/bin/env bash
# Sense Remote (R2): kaynak ölçüm betiği, macOS. Bir FAZ'i (bosta | oturum) --dakika boyunca ölçer;
# 30 dk boşta + 30 dk oturum için iki kez çalıştırılır. Çıktı olcum.ps1 ile AYNI JSON şeması
# (Windows'ta `olcum.ps1 -Tablo <json>` hepsini tek markdown tabloya çevirir) + bir tablo satırı.
#
#   bash tools/olcum/olcum-mac.sh --senaryo S1 --faz bosta  --dakika 30 --cihaz Mac-MBA
#   bash tools/olcum/olcum-mac.sh --senaryo S4 --faz oturum --dakika 30 --cihaz Mac-MBA
#   bash tools/olcum/olcum-mac.sh --oz-deneme        # hesap mantığı denemesi (macOS gerekmez)
#
# Araçlar: ps (CPU, RAM, alt süreç), nettop (süreç ağ baytı, başta ve sonda kümülatif), top (uyanma).
# Hiçbir şey kurmaz, sudo istemez. sudo gerektiren ölçümler (powermetrics, eslogger, fs_usage)
# betikte YOKTUR: o hücreler "ölçülmedi" yazılır; elle ölçülürse kanıt şablonuna işlenir.
# DOĞRULAMA DURUMU: bu betik Windows makinesinde yazıldı; yalnız --oz-deneme (hesap mantığı)
# orada denendi. macOS'ta çalıştırma ilk Mac turunda yapılır (ana oturum / Halil).
set -euo pipefail

senaryo=S1; faz=bosta; dakika=30; ornek=5; cihaz=""; surec="SenseRemote"; out="olcum-out"; esik=5.0
oz_deneme=0
while [ $# -gt 0 ]; do
  case "$1" in
    --senaryo) senaryo=$2; shift 2 ;;
    --faz) faz=$2; shift 2 ;;
    --dakika) dakika=$2; shift 2 ;;
    --ornek) ornek=$2; shift 2 ;;
    --cihaz) cihaz=$2; shift 2 ;;
    --surec) surec=$2; shift 2 ;;
    --cikti) out=$2; shift 2 ;;
    --tepe-esik) esik=$2; shift 2 ;;
    --oz-deneme) oz_deneme=1; shift ;;
    *) echo "Bilinmeyen arguman: $1" >&2; exit 2 ;;
  esac
done

# ---- saf hesap (awk): satırlar "deger" -> ort tepe ----
ozet() { awk 'BEGIN{n=0;s=0;m=0} {n++; s+=$1; if($1>m)m=$1} END{ if(n==0){print "yok"} else printf "%.3f %.3f %d\n", s/n, m, n }'; }
tepe_sayisi() { awk -v e="$1" 'BEGIN{c=0;i=0} {if($1>e){if(!i){c++;i=1}}else i=0} END{print c}'; }
hucre() { if [ -z "${1:-}" ] || [ "$1" = "null" ]; then echo "olculmedi"; else echo "$1"; fi; }

if [ "$oz_deneme" = 1 ]; then
  fail=0
  check() { if [ "$2" != "$3" ]; then echo "BASARISIZ: $1 (gelen '$2', beklenen '$3')"; fail=$((fail+1)); else echo "gecti: $1"; fi; }
  check "ozet ort/tepe/n" "$(printf '1\n3\n2\n' | ozet)" "2.000 3.000 3"
  check "ozet bos" "$(printf '' | ozet)" "yok"
  check "tepe sayisi (2 seri)" "$(printf '0.1\n6\n7\n0.2\n9\n0.1\n' | tepe_sayisi 5)" "2"
  check "bos hucre" "$(hucre '')" "olculmedi"
  check "dolu hucre" "$(hucre 4.2)" "4.2"
  [ "$fail" = 0 ] && { echo "Betik mantigi denemesi gecti."; exit 0; } || exit 1
fi

[ "$(uname -s)" = Darwin ] || { echo "Hata: bu betik yalniz macOS'ta calisir (--oz-deneme haric)." >&2; exit 2; }
mkdir -p "$out"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
: > "$tmp/cpu"; : > "$tmp/ram"; : > "$tmp/alt"; : > "$tmp/uyanma"
baslat=$(date +%s)
bitis=$((baslat + dakika * 60))
cekirdek=$(sysctl -n hw.ncpu)
yok=0

pidleri() { pgrep -x "$surec" || true; }
ag_bayt() { # kümülatif in+out baytı (nettop -L 1, süreç adı eşleşenler); okunamazsa boş
  nettop -P -L 1 -n -J bytes_in,bytes_out 2>/dev/null | awk -F, -v ad="$surec" 'index($2, ad)==1 || index($1, ad)==1 {a+=$3; b+=$4; f=1} END{ if(f) printf "%d", a+b }'
}
ag_bas=$(ag_bayt || true)

while [ "$(date +%s)" -lt "$bitis" ]; do
  tur=$(date +%s)
  pids=$(pidleri | paste -sd, -)
  if [ -z "$pids" ]; then
    yok=$((yok+1))
  else
    ps -o %cpu=,rss= -p "$pids" | awk -v c="$cekirdek" '{cpu+=$1; rss+=$2} END{printf "%.3f %.1f\n", cpu/c, rss/1024}' > "$tmp/ornek"
    awk '{print $1}' "$tmp/ornek" >> "$tmp/cpu"
    awk '{print $2}' "$tmp/ornek" >> "$tmp/ram"
    for p in $(echo "$pids" | tr , ' '); do pgrep -P "$p" 2>/dev/null | while read -r c; do echo "$c@$(ps -o lstart= -p "$c" 2>/dev/null | tr ' ' _)"; done >> "$tmp/alt"; done
    # uyanma: top 2 örnek, ikincisi; sütun IDLEW (saniyedeki boşta uyanma)
    top -l 2 -s 1 -pid "$(echo "$pids" | cut -d, -f1)" -stats pid,idlew 2>/dev/null | awk '/^[0-9]+ /{v=$2} END{if(v!="")print v}' >> "$tmp/uyanma" || true
  fi
  kalan=$((ornek - ($(date +%s) - tur)))
  [ "$kalan" -gt 0 ] && sleep "$kalan"
done

sure_dk=$(awk -v b="$baslat" -v e="$(date +%s)" 'BEGIN{d=(e-b)/60; if(d<1)d=1; printf "%.2f", d}')
ag_son=$(ag_bayt || true)
set -- $(ozet < "$tmp/cpu"); cpu_ort=${1:-}; cpu_tepe=${2:-}; [ "${cpu_ort:-yok}" = yok ] && cpu_ort="" && cpu_tepe=""
cpu_n=$(wc -l < "$tmp/cpu" | tr -d ' ')
cpu_tepe_say=$(tepe_sayisi "$esik" < "$tmp/cpu")
ram_bas=$(head -n1 "$tmp/ram"); ram_son=$(tail -n1 "$tmp/ram")
ram_max=$(sort -n "$tmp/ram" | tail -n1)
alt=$(sort -u "$tmp/alt" | grep -c . || true)
uy=""; if [ -s "$tmp/uyanma" ]; then uy=$(awk '{s+=$1;n++} END{printf "%.2f", s/n}' "$tmp/uyanma"); fi
ag_kb=""; if [ -n "${ag_bas:-}" ] && [ -n "${ag_son:-}" ]; then ag_kb=$(awk -v a="$ag_bas" -v b="$ag_son" -v d="$sure_dk" 'BEGIN{printf "%.1f", (b-a)/1024/d}'); fi

j() { if [ -z "${1:-}" ]; then echo null; else echo "$1"; fi; }
dosya="$out/olcum-$senaryo-$faz-${cihaz:-cihaz}.json"
cat > "$dosya" <<JSON
{
  "surum": 1,
  "senaryo": "$senaryo",
  "faz": "$faz",
  "cihaz": "$cihaz",
  "platform": "macos",
  "baslangic": "$(date -r "$baslat" +%Y-%m-%dT%H:%M:%S)",
  "sure_dk": $sure_dk,
  "ornek_sn": $ornek,
  "ornek_sayisi": $cpu_n,
  "surec": "$surec",
  "surec_yok_ornek": $yok,
  "cekirdek": $cekirdek,
  "olcum": {
    "cpu_ort_yuzde": $(j "$cpu_ort"),
    "cpu_tepe_yuzde": $(j "$cpu_tepe"),
    "cpu_tepe_sayisi": $(j "$cpu_tepe_say"),
    "ram_bas_mb": $(j "$ram_bas"),
    "ram_son_mb": $(j "$ram_son"),
    "ram_en_cok_mb": $(j "$ram_max"),
    "istek_dk": null,
    "ag_kb_dk": $(j "$ag_kb"),
    "tls_dk": null,
    "alt_surec_toplam": $alt,
    "disk_yazma_kb_dk": null,
    "log_klasoru_kb_dk": null,
    "uyanma_sn": $(j "$uy")
  },
  "sinirlar": [
    "CPU: ps %cpu toplamı çekirdek sayısına bölünmüştür (tüm CPU'ya oran).",
    "ag_kb_dk: nettop süreç kümülatif bayt farkı (in+out); okunamazsa ölçülmedi.",
    "alt_surec_toplam: yoklamayla; kısa ömürlü süreçler kaçabilir; kesin sayım eslogger exec (sudo).",
    "istek_dk, tls_dk, disk_yazma_kb_dk, log_klasoru_kb_dk: bu betikte ölçülmez (olculmedi); Wireshark / fs_usage / elle."
  ]
}
JSON
echo "| $senaryo | $faz | $cihaz | $(hucre "$cpu_ort") / $(hucre "$cpu_tepe") | $(hucre "$ram_bas") / $(hucre "$ram_son") MB | olculmedi | $(hucre "$ag_kb") | olculmedi | $alt | olculmedi | $(hucre "$uy") |"
echo "Yazildi: $dosya"
[ "$yok" -gt 0 ] && echo "UYARI: '$surec' sureci $yok orneklemde yoktu."
exit 0
