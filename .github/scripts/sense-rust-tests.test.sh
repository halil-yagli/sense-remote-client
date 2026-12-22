#!/usr/bin/env bash
# sense-rust-tests.sh denetiminin sinamasi (sahte cargo; derleme yapmaz).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
sut="$here/sense-rust-tests.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/cargo" <<'SH'
#!/usr/bin/env bash
cat "$FAKE_OUT"
exit "${FAKE_EXIT:-0}"
SH
chmod +x "$tmp/bin/cargo"
export PATH="$tmp/bin:$PATH" FAKE_OUT="$tmp/out" FAKE_EXIT=0
bad=0
expect() { # <ad> <beklenen 0|1>
  local got=0
  bash "$sut" run ozellik > "$tmp/log" 2>&1 || got=1
  if [ "$got" = "$2" ]; then echo "ok   $1"; else echo "HATA $1 (beklenen $2, gelen $got)"; cat "$tmp/log"; bad=1; fi
}
ok='test result: ok. 1507 passed; 0 failed; 3 ignored; 0 measured; 0 filtered out; finished in 9.1s'
echo "$ok" > "$FAKE_OUT"; expect "testler kostu" 0
printf '    Finished release\n  Executable unittests src/lib.rs\n' > "$FAKE_OUT"; expect "yalniz derlendi (--no-run)" 1
echo "${ok/1507/6}" > "$FAKE_OUT"; expect "az test" 1
echo "$ok" > "$FAKE_OUT"; FAKE_EXIT=101 expect "cargo dustu" 1
echo "test result: FAILED. 1506 passed; 1 failed; 0 ignored; 0 measured; 0 filtered out" > "$FAKE_OUT"
expect "dusen test" 1
printf '%s\n%s\n' "$ok" "${ok/1507/0}" > "$FAKE_OUT"; expect "ek bos takim" 0
exit "$bad"
