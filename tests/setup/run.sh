#!/usr/bin/env bash
# Branch tests for .github/actions/setup/resolve.sh (pnpm source, store-dir). Run: tests/setup/run.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESOLVE="$HERE/../../.github/actions/setup/resolve.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Fake runner image: /opt/pnpm/<version>/pnpm
OPT="$TMP/opt-pnpm"
for v in 10.31.0 11.3.0 11.24.0 12.23.0; do
  mkdir -p "$OPT/$v"; printf '#!/bin/sh\necho %s\n' "$v" > "$OPT/$v/pnpm"; chmod +x "$OPT/$v/pnpm"
done
mkdir -p "$OPT/13.0.0"; touch "$OPT/13.0.0/pnpm" # not executable: ignored

pass=0; failed=0

# run <packageManager|""> [VAR=value ...]: resolve.sh in a fresh repo; sets OUT, GPATH, GENV
run() {
  local pm="$1" repo
  shift
  repo="$(mktemp -d -p "$TMP")"
  if [[ -n "$pm" ]]; then
    printf '{"name":"x","packageManager":"%s"}\n' "$pm" > "$repo/package.json"
  else
    printf '{"name":"x"}\n' > "$repo/package.json"
  fi
  # Subdirectories for WORKDIR: app without a pin, pinned with the same pin as the root
  mkdir -p "$repo/app" "$repo/pinned"
  printf '{"name":"app"}\n' > "$repo/app/package.json"
  cp "$repo/package.json" "$repo/pinned/package.json"
  : > "$repo/.out"; : > "$repo/.path"; : > "$repo/.env"
  (cd "$repo" && env -i PATH="$PATH" HOME="$HOME" OWNER=boshold PNPM_OPT_DIR="$OPT" \
    GITHUB_OUTPUT="$repo/.out" GITHUB_PATH="$repo/.path" GITHUB_ENV="$repo/.env" "$@" \
    bash "$RESOLVE" >/dev/null)
  OUT="$(cat "$repo/.out")"; GPATH="$(cat "$repo/.path")"; GENV="$(cat "$repo/.env")"
}

check() {
  local name="$1" got="$2" want="$3"
  if [[ "$got" == "$want" ]]; then
    echo "ok   $name"; pass=$((pass + 1))
  else
    echo "FAIL $name"; echo "       got:  $got"; echo "       want: $want"; failed=$((failed + 1))
  fi
}
mode() { grep '^pnpm-mode=' <<< "$OUT" | cut -d= -f2-; }

# Hosted: no /opt/pnpm, no CI_LOCAL_CACHE. action-setup, nothing on PATH or in env.
run "pnpm@11.3.0" PNPM_OPT_DIR="$TMP/missing"
check "hosted: action-setup" "$(mode)" action
check "hosted: PATH untouched" "$GPATH" ""
check "hosted: env untouched" "$GENV" ""
check "hosted: node cache on" "$(grep '^node-cache=' <<< "$OUT")" "node-cache=pnpm"
check "hosted: package-json" "$(grep '^package-json=' <<< "$OUT")" "package-json=package.json"

run "pnpm@11.3.0" CI_LOCAL_CACHE=1
check "local store: Actions cache off" "$(grep '^node-cache=' <<< "$OUT")" "node-cache="
run "pnpm@11.3.0" CI_LOCAL_CACHE=1 CI_CACHE_SCOPED=1
check "local store + scoped cache server: pnpm store cached" "$(grep '^node-cache=' <<< "$OUT")" "node-cache=pnpm"
run "pnpm@11.3.0" CI_LOCAL_CACHE=1 CI_CACHE_SCOPED=1 CACHE=off
check "scoped cache server, cache off" "$(grep '^node-cache=' <<< "$OUT")" "node-cache="

# Exact pre-baked version (with and without the integrity suffix)
run "pnpm@11.3.0+sha512.abc" CI_LOCAL_CACHE=1 PNPM_HOME=/home/runner/.local/share/pnpm
check "opt: pre-baked 11" "$(mode)" opt
check "opt: PATH" "$GPATH" "$OPT/11.3.0"
run "pnpm@10.31.0" CI_LOCAL_CACHE=1
check "opt: pre-baked 10" "$(mode)" opt
check "opt: pnpm 10 PATH" "$GPATH" "$OPT/10.31.0"

# pnpm >= 11 not pre-baked: newest pre-baked >= 11 switches to it via PNPM_HOME
run "pnpm@11.99.0" CI_LOCAL_CACHE=1 PNPM_HOME=/home/runner/.local/share/pnpm
check "self: missing 11" "$(mode)" self
check "self: newest executable >= 11" "$GPATH" "$OPT/12.23.0"
run "pnpm@11.99.0" CI_LOCAL_CACHE=1
check "self needs PNPM_HOME" "$(mode)" action

# Root pin seen from a working-directory without its own: pnpm there ignores the root pin, so no self mode
run "pnpm@11.99.0" CI_LOCAL_CACHE=1 PNPM_HOME=/home/runner/.local/share/pnpm WORKDIR=app
check "self: root pin from subdir -> action-setup" "$(mode)" action
check "self: root pin from subdir, package-json" "$(grep '^package-json=' <<< "$OUT")" "package-json=package.json"
check "self: root pin from subdir, PATH untouched" "$GPATH" ""
run "pnpm@11.99.0" CI_LOCAL_CACHE=1 PNPM_HOME=/home/runner/.local/share/pnpm WORKDIR=pinned
check "self: subdir with own pin" "$(mode)" self
run "pnpm@11.3.0" CI_LOCAL_CACHE=1 WORKDIR=app
check "opt: root pin from subdir" "$GPATH" "$OPT/11.3.0"

# pnpm 10 not pre-baked: action-setup
run "pnpm@10.99.0" CI_LOCAL_CACHE=1 PNPM_HOME=/home/runner/.local/share/pnpm
check "pnpm 10 missing: action-setup" "$(mode)" action
check "pnpm 10 missing: PATH untouched" "$GPATH" ""

# Explicit pnpm-version input
run "pnpm@11.99.0" CI_LOCAL_CACHE=1 PNPM_HOME=/home/runner/.local/share/pnpm PNPM_VERSION=11.24.0
check "input: exact pre-baked" "$GPATH" "$OPT/11.24.0"
run "" CI_LOCAL_CACHE=1 PNPM_HOME=/home/runner/.local/share/pnpm PNPM_VERSION=11.99.0
check "input: missing exact -> action-setup" "$(mode)" action
run "" CI_LOCAL_CACHE=1 PNPM_HOME=/home/runner/.local/share/pnpm PNPM_VERSION=11
check "input: range -> action-setup" "$(mode)" action
run "" CI_LOCAL_CACHE=1 PNPM_HOME=/home/runner/.local/share/pnpm
check "no packageManager -> action-setup" "$(mode)" action

# Store dir under CI_LOCAL_CACHE=1
run "pnpm@11.3.0" CI_LOCAL_CACHE=1
check "store: default" "$GENV" $'pnpm_config_store_dir=/data/store/pnpm\nnpm_config_store_dir=/data/store/pnpm'
check "store: node cache off" "$(grep '^node-cache=' <<< "$OUT")" "node-cache="
run "pnpm@11.3.0" CI_LOCAL_CACHE=1 pnpm_config_store_dir=/srv/store
check "store: from env" "$GENV" $'pnpm_config_store_dir=/srv/store\nnpm_config_store_dir=/srv/store'
mkdir -p "$TMP/ro-store"; chmod 0555 "$TMP/ro-store"
run "pnpm@11.3.0" CI_LOCAL_CACHE=1 pnpm_config_store_dir="$TMP/ro-store" RUNNER_TEMP=/job/tmp
if [[ -w "$TMP/ro-store" ]]; then
  echo "skip store: read-only fallback (running as root)"
else
  check "store: read-only -> per-job" "$GENV" $'pnpm_config_store_dir=/job/tmp/pnpm-store\nnpm_config_store_dir=/job/tmp/pnpm-store'
fi
chmod 0755 "$TMP/ro-store"

echo "$pass passed, $failed failed"
((failed == 0))
