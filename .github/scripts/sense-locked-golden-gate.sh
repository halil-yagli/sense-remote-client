#!/usr/bin/env bash
# Sense Remote (Q3): kilitli golden kapısı. Kullanım:
#   sense-locked-golden-gate.sh <taban-sha> <uc-sha> <cikti-klasoru>
# Taban ile uç arasında flutter/test/golden_locked/LOCKED.txt listesine uyan bir yol
# değiştiyse: cikti/changes.tsv (durum<TAB>yol<TAB>ad), cikti/before/** ve cikti/after/**
# (yalnız görüntüler) yazılır ve çıkış kodu 10 olur. Değişmediyse 0. Hata: 2.
# Liste TABAN dalından okunur (PR kendi kilidini gevşetemez); tabanda yoksa uçtan.
set -euo pipefail
base=${1:?taban sha}
head=${2:?uc sha}
out=${3:?cikti klasoru}
manifest=flutter/test/golden_locked/LOCKED.txt

rm -rf "$out"
mkdir -p "$out/before" "$out/after"
if git cat-file -e "$base:$manifest" 2>/dev/null; then
  git show "$base:$manifest" > "$out/locked.txt"
elif git cat-file -e "$head:$manifest" 2>/dev/null; then
  git show "$head:$manifest" > "$out/locked.txt"
else
  echo "Kilit listesi bulunamadı: $manifest" >&2
  exit 2
fi

# Ad ve ifade çiftleri (yorum ve boş satırlar atlanır).
names=(); regexes=()
while IFS= read -r line || [ -n "$line" ]; do
  line=${line%$'\r'}
  case "$line" in ''|'#'*) continue ;; esac
  case "$line" in *'|'*) ;; *) echo "Geçersiz satır (ad | ifade): $line" >&2; exit 2 ;; esac
  n=${line%%|*}; r=${line#*|}
  n=$(echo "$n" | sed 's/[[:space:]]*$//')
  r=$(echo "$r" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  [ -n "$r" ] || { echo "Boş ifade: $line" >&2; exit 2; }
  names+=("$n"); regexes+=("$r")
done < "$out/locked.txt"
[ "${#regexes[@]}" -gt 0 ] || { echo "Kilit listesi boş." >&2; exit 2; }

: > "$out/changes.tsv"
while IFS=$'\t' read -r status path; do
  [ -n "$path" ] || continue
  for i in "${!regexes[@]}"; do
    if printf '%s\n' "$path" | grep -Eq -- "${regexes[$i]}"; then
      printf '%s\t%s\t%s\n' "$status" "$path" "${names[$i]}" >> "$out/changes.tsv"
      case "$path" in
        *.png)
          if [ "$status" != A ]; then
            mkdir -p "$out/before/$(dirname "$path")"
            git show "$base:$path" > "$out/before/$path"
          fi
          if [ "$status" != D ]; then
            mkdir -p "$out/after/$(dirname "$path")"
            git show "$head:$path" > "$out/after/$path"
          fi ;;
      esac
      break
    fi
  done
# Üç noktalı fark: PR'ın kendi değişiklikleri (tabandan sonra gelen taban dalı işleri sayılmaz).
done < <(git diff --name-status --no-renames "$base...$head")

if [ -s "$out/changes.tsv" ]; then
  exit 10
fi
exit 0
