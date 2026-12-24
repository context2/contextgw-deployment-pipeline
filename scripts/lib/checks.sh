#!/usr/bin/env bash
# The pass/fail helpers the check scripts share: source it, then check "what" "a command that must succeed".
pass=0 fail=0 skipped=0
ok()  { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
skip() { skipped=$((skipped + 1)); printf '  SKIP  %s\n' "$1"; }
check() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1: $2"; fi; }
section() { printf '\n== %s\n' "$1"; }
