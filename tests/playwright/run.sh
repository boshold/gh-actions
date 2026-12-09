#!/usr/bin/env bash
# Branch tests for .github/actions/playwright/resolve.sh. Run: tests/playwright/run.sh (needs node).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESOLVE="$HERE/../../.github/actions/playwright/resolve.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/node_modules/@playwright/test"
echo '{"name":"@playwright/test","version":"1.60.0"}' > "$TMP/node_modules/@playwright/test/package.json"

pass=0; failed=0

# run [VAR=value ...]: sets OUT
run() {
  : > "$TMP/.out"
  (cd "$TMP" && env -i PATH="$PATH" HOME=/home/test RUNNER_OS=Linux GITHUB_OUTPUT="$TMP/.out" "$@" bash "$RESOLVE" >/dev/null)
  OUT="$(cat "$TMP/.out")"
}
check() {
  local name="$1" want="$2"
  if [[ "$OUT" == "$want" ]]; then
    echo "ok   $name"; pass=$((pass + 1))
  else
    echo "FAIL $name"; echo "$OUT" | while IFS= read -r l; do echo "       got:  $l"; done
    echo "$want" | while IFS= read -r l; do echo "       want: $l"; done
    failed=$((failed + 1))
  fi
}

run
check "hosted" $'version=1.60.0\npath=/home/test/.cache/ms-playwright\nbrowsers-key=chromium\nwith-deps=true\ncache=true'
run CACHE=off BROWSERS="webkit chromium"
check "hosted, cache off" $'version=1.60.0\npath=/home/test/.cache/ms-playwright\nbrowsers-key=chromium-webkit\nwith-deps=true\ncache=false'
run CI_LOCAL_CACHE=1 PLAYWRIGHT_BROWSERS_PATH=/data/store/ms-playwright PLAYWRIGHT_SKIP_BROWSER_GC=1
check "local cache" $'version=1.60.0\npath=/data/store/ms-playwright\nbrowsers-key=chromium\nwith-deps=false\ncache=false'
run CI_LOCAL_CACHE=1 CACHE=off
check "local cache, cache off" $'version=1.60.0\npath=/home/test/.cache/ms-playwright\nbrowsers-key=chromium\nwith-deps=false\ncache=false'

if (cd "$TMP" && env -i PATH="$PATH" GITHUB_OUTPUT=/dev/null CACHE=bogus bash "$RESOLVE" >/dev/null 2>&1); then
  echo "FAIL invalid cache accepted"; failed=$((failed + 1))
else
  echo "ok   invalid cache rejected"; pass=$((pass + 1))
fi

echo "$pass passed, $failed failed"
((failed == 0))
