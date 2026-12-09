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
  : > "$TMP/.env"
  (cd "$TMP" && env -i PATH="$PATH" HOME=/home/test RUNNER_OS=Linux GITHUB_OUTPUT="$TMP/.out" GITHUB_ENV="$TMP/.env" "$@" bash "$RESOLVE" >/dev/null)
  OUT="$(cat "$TMP/.out")"; GENV="$(cat "$TMP/.env")"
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
check "hosted" $'version=1.60.0\npath=/home/test/.cache/ms-playwright\nbrowsers-key=chromium\nwith-deps=true\ncache=true\ninstall=true'
run CACHE=off BROWSERS="webkit chromium"
check "hosted, cache off" $'version=1.60.0\npath=/home/test/.cache/ms-playwright\nbrowsers-key=chromium-webkit\nwith-deps=true\ncache=false\ninstall=true'
run CI_LOCAL_CACHE=1 PLAYWRIGHT_BROWSERS_PATH=/data/store/ms-playwright PLAYWRIGHT_SKIP_BROWSER_GC=1
check "local cache" $'version=1.60.0\npath=/data/store/ms-playwright\nbrowsers-key=chromium\nwith-deps=false\ncache=false\ninstall=true'
run CI_LOCAL_CACHE=1 CI_CACHE_SCOPED=1 PLAYWRIGHT_BROWSERS_PATH=/data/store/ms-playwright
check "scoped cache server: cache on" $'version=1.60.0\npath=/data/store/ms-playwright\nbrowsers-key=chromium\nwith-deps=false\ncache=true\ninstall=true'
run CI_LOCAL_CACHE=1 CACHE=off
check "local cache, cache off" $'version=1.60.0\npath=/home/test/.cache/ms-playwright\nbrowsers-key=chromium\nwith-deps=false\ncache=false\ninstall=true'

# Baked browsers (runner image)
BAKED="$TMP/baked"; mkdir -p "$BAKED/chromium-1200" "$BAKED/firefox-1500"; echo 1.60.0 > "$BAKED/.playwright-version"
run CI_LOCAL_CACHE=1 CI_CACHE_SCOPED=1 PLAYWRIGHT_BROWSERS_PATH=/data/store/ms-playwright CI_PLAYWRIGHT_BAKED_PATH="$BAKED" BROWSERS="chromium firefox"
check "scoped cache server, baked match: no cache" $'version=1.60.0\npath='"$BAKED"$'\nbrowsers-key=chromium-firefox\nwith-deps=false\ncache=false\ninstall=false'
run CI_LOCAL_CACHE=1 PLAYWRIGHT_BROWSERS_PATH=/data/store/ms-playwright CI_PLAYWRIGHT_BAKED_PATH="$BAKED" BROWSERS="chromium firefox"
check "baked: same version, browsers present" $'version=1.60.0\npath='"$BAKED"$'\nbrowsers-key=chromium-firefox\nwith-deps=false\ncache=false\ninstall=false'
if [[ "$GENV" == "PLAYWRIGHT_BROWSERS_PATH=$BAKED" ]]; then echo "ok   baked: env points at baked"; pass=$((pass + 1)); else echo "FAIL baked env: $GENV"; failed=$((failed + 1)); fi
run CI_LOCAL_CACHE=1 PLAYWRIGHT_BROWSERS_PATH=/data/store/ms-playwright CI_PLAYWRIGHT_BAKED_PATH="$BAKED" BROWSERS="chromium webkit"
check "baked: missing browser installs" $'version=1.60.0\npath=/data/store/ms-playwright\nbrowsers-key=chromium-webkit\nwith-deps=false\ncache=false\ninstall=true'
echo 1.59.0 > "$BAKED/.playwright-version"
run CI_LOCAL_CACHE=1 PLAYWRIGHT_BROWSERS_PATH=/data/store/ms-playwright CI_PLAYWRIGHT_BAKED_PATH="$BAKED"
check "baked: other version installs" $'version=1.60.0\npath=/data/store/ms-playwright\nbrowsers-key=chromium\nwith-deps=false\ncache=false\ninstall=true'
if [[ -z "$GENV" ]]; then echo "ok   other version: env untouched"; pass=$((pass + 1)); else echo "FAIL env: $GENV"; failed=$((failed + 1)); fi
mkdir -p "$TMP/ro"; chmod 0555 "$TMP/ro"
if [[ ! -w "$TMP/ro" ]]; then
  run CI_LOCAL_CACHE=1 PLAYWRIGHT_BROWSERS_PATH="$TMP/ro" RUNNER_TEMP=/job/tmp
  check "read-only path -> per-job" $'version=1.60.0\npath=/job/tmp/ms-playwright\nbrowsers-key=chromium\nwith-deps=false\ncache=false\ninstall=true'
fi
chmod 0755 "$TMP/ro"

if (cd "$TMP" && env -i PATH="$PATH" GITHUB_OUTPUT=/dev/null CACHE=bogus bash "$RESOLVE" >/dev/null 2>&1); then
  echo "FAIL invalid cache accepted"; failed=$((failed + 1))
else
  echo "ok   invalid cache rejected"; pass=$((pass + 1))
fi

echo "$pass passed, $failed failed"
((failed == 0))
