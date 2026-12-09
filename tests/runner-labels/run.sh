#!/usr/bin/env bash
# Fixture tests for check.sh. Run: tests/runner-labels/run.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/check.sh"
FIX="$HERE/fixtures"

pass=0; failed=0
indent() { local line; while IFS= read -r line; do echo "       $line"; done <<< "$1"; }

# expect <name> <exit> <pattern|""> <files...>; pattern must appear in the output, `!pattern` must not.
expect() {
  local name="$1" want="$2" pattern="$3" out code=0 ok=1
  shift 3
  out="$("$CHECK" "$@" 2>&1)" || code=$?
  [[ "$code" == "$want" ]] || ok=0
  case "$pattern" in
    "") ;;
    !*) ! grep -qF -- "${pattern#!}" <<< "$out" || ok=0 ;;
    *) grep -qF -- "$pattern" <<< "$out" || ok=0 ;;
  esac
  if ((ok)); then
    echo "ok   $name"; pass=$((pass + 1))
  else
    echo "FAIL $name (exit $code, want $want)"; indent "$out"; failed=$((failed + 1))
  fi
}

for f in "$FIX"/good/*.yml; do
  expect "good/$(basename "$f")" 0 "" "$f"
done
expect "good/all" 0 "" "$FIX"/good/*.yml

for f in "$FIX"/bad/*.yml; do
  expect "bad/$(basename "$f")" 1 "file=$f," "$f"
done

for f in selfhosted-arm64 selfhosted-macos selfhosted-literal; do
  expect "bad/$f: CI_SELFHOSTED only before LIGHT/STANDARD/HEAVY" 1 "may only precede" "$FIX/bad/$f.yml"
done
for f in unguarded-private unguarded-private-partial unguarded-private-other-tier selfhosted-required-unguarded; do
  expect "bad/$f: private guard required" 1 "must be guarded" "$FIX/bad/$f.yml"
done
for f in negated-guard negated-guard-paren; do
  expect "bad/$f: negated guard rejected" 1 "negated private guard" "$FIX/bad/$f.yml"
done
expect "bad/runner-input-unguarded: with: inputs linted" 1 "must be guarded" "$FIX/bad/runner-input-unguarded.yml"
expect "bad/runner-input-fallback: with: inputs linted" 1 "last fallback must be a GitHub-hosted label" "$FIX/bad/runner-input-fallback.yml"
expect "bad/matrix reports the value line" 1 "file=$FIX/bad/matrix.yml,line=7::" "$FIX/bad/matrix.yml"
# A block scalar at the end of one file must be reported under that file, not the next.
expect "block scalar at EOF, next file clean" 1 "file=$FIX/bad/block-eof.yml,line=3::" "$FIX/bad/block-eof.yml" "$FIX/good/plain.yml"
expect "block scalar at EOF, next file not blamed" 1 "!file=$FIX/good/plain.yml" "$FIX/bad/block-eof.yml" "$FIX/good/plain.yml"
expect "clean block scalar at EOF, next file bad" 1 "!file=$FIX/good/block-eof.yml" "$FIX/good/block-eof.yml" "$FIX/bad/plain.yml"

echo "$pass passed, $failed failed"
((failed == 0))
