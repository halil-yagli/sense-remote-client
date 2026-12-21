#!/usr/bin/env bash
# Sense Remote: istemci kitapliginin Rust testlerini kosar ve GERCEKTEN kostuklarini dogrular.
# Neden: Windows isindeki "x86_64 ise yalniz derle" kosulu yuzunden testler Surum 15-20 arasinda
# hic kosmadi, adim yesil kaldi. Yesil sayilmak icin cargo'nun basariyla bitmesi yetmez; ciktida
# "test result: ok. N passed" bulunmali ve N en az SENSE_MIN_RUST_TESTS olmali.
#
# Kullanim: sense-rust-tests.sh run <ozellikler>      derle, kos, say
#           sense-rust-tests.sh check <gunluk>        yalniz bir cargo gunlugunu denetle
set -euo pipefail

MIN="${SENSE_MIN_RUST_TESTS:-1000}"

check() {
  local log="$1" passed
  # Bir kosuda birden cok "test result" satiri olabilir; en buyugu ana kitapligindir.
  passed="$(sed -nE 's/^test result: ok\. ([0-9]+) passed; 0 failed;.*/\1/p' "$log" | sort -n | tail -1)"
  if [ -z "$passed" ]; then
    echo "::error title=Rust testleri kosmadi::Ciktida 'test result: ok. N passed' yok; testler derlenmis ama kosmamis olabilir."
    return 1
  fi
  if [ "$passed" -lt "$MIN" ]; then
    echo "::error title=Rust testleri eksik::$passed test gecti, en az $MIN bekleniyor."
    return 1
  fi
  echo "Rust testleri kostu: $passed gecti (en az $MIN)."
}

case "${1:-}" in
  run)
    features="${2:?ozellik listesi gerekli}"
    log="$(mktemp)"
    trap 'rm -f "$log"' EXIT
    # pipefail: test duserse tee'nin basarisi hatayi ortmez.
    cargo test --locked --release --lib --features "$features" 2>&1 | tee "$log"
    check "$log"
    ;;
  check) check "${2:?gunluk dosyasi gerekli}" ;;
  *) echo "kullanim: $0 run <ozellikler> | check <gunluk>" >&2; exit 2 ;;
esac
