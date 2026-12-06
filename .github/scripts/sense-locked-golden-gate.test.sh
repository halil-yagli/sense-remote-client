#!/usr/bin/env bash
# Kilitli golden kapısının denemesi: geçici depoda sahte değişiklikler (sır yok).
#   bash .github/scripts/sense-locked-golden-gate.test.sh
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
gate="$here/sense-locked-golden-gate.sh"
manifest_src="$here/../../flutter/test/golden_locked/LOCKED.txt"
tmp=$(mktemp -d)
trap 'cd /; rm -rf "$tmp" "$tmp.out"' EXIT
cd "$tmp"
git init -q -b master .
git config user.email t@example.invalid; git config user.name t
mkdir -p flutter/test/golden_locked flutter/test/goldens/session_bar flutter/test/goldens/other
cp "$manifest_src" flutter/test/golden_locked/LOCKED.txt
printf 'a' > flutter/test/goldens/session_bar/bar_1280.png
printf 'a' > flutter/test/goldens/session_bar/list_actions_c05.png
printf 'a' > flutter/test/goldens/other/x.png
git add -A; git commit -qm base
base=$(git rev-parse HEAD)
pass=0
expect() { # ad beklenen-kod
  local name=$1 want=$2 got=0
  git add -A; git commit -qm "$name" --allow-empty
  bash "$gate" "$base" "$(git rev-parse HEAD)" "$tmp.out" || got=$?
  if [ "$got" != "$want" ]; then echo "BAŞARISIZ: $name (beklenen $want, gelen $got)"; exit 1; fi
  echo "geçti: $name (kod $got)"; pass=$((pass+1))
  git reset -q --hard "$base"
}

printf 'b' > flutter/test/goldens/other/x.png
expect "kilitsiz görüntü değişti" 0
printf 'b' > flutter/test/goldens/session_bar/list_actions_c05.png
expect "çubuk listesi (kilitsiz ad) değişti" 0
printf 'b' > flutter/test/goldens/session_bar/bar_1280.png
expect "kilitli oturum çubuğu görüntüsü değişti" 10
[ -f "$tmp.out/before/flutter/test/goldens/session_bar/bar_1280.png" ] && [ -f "$tmp.out/after/flutter/test/goldens/session_bar/bar_1280.png" ] \
  || { echo "BAŞARISIZ: önce/sonra görüntüsü yok"; exit 1; }
git rm -q flutter/test/goldens/session_bar/bar_1280.png
expect "kilitli görüntü silindi" 10
printf 'a' > flutter/test/goldens/session_bar/island_new.png
expect "kilitli desene yeni görüntü" 10
mkdir -p flutter/test/golden_locked/goldens; printf 'z' > flutter/test/golden_locked/goldens/new.png
expect "kilitli klasöre görüntü" 10
sed -i '/oturum çubuğu/d' flutter/test/golden_locked/LOCKED.txt
expect "kilit listesinden satır çıkarıldı" 10
echo "$pass deneme geçti."
