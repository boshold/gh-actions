#!/usr/bin/env bash
# Resolves setup-node/pnpm/bun inputs. Writes step outputs.
set -euo pipefail

: "${WORKDIR:=.}"
: "${GITHUB_OUTPUT:=/dev/stdout}"
out() { printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"; }
rel() { if [[ "$WORKDIR" == "." ]]; then printf '%s' "$1"; else printf '%s/%s' "${WORKDIR%/}" "$1"; fi; }

[[ -d "$WORKDIR" ]] || { echo "::error::working-directory not found: ${WORKDIR}"; exit 1; }

# Node: explicit > .nvmrc > .node-version > package.json (engines/volta/devEngines) > 24
if [[ -n "${NODE_VERSION:-}" ]]; then
  out node-version "$NODE_VERSION"
  out node-version-file ""
else
  file=""
  for candidate in .nvmrc .node-version; do
    [[ -s "$(rel "$candidate")" ]] && { file="$(rel "$candidate")"; break; }
  done
  if [[ -z "$file" && -f "$(rel package.json)" ]] && grep -qE '"(engines|volta|devEngines)"[[:space:]]*:' "$(rel package.json)"; then
    file="$(rel package.json)"
  fi
  if [[ -n "$file" ]]; then
    echo "node version from ${file}"
    out node-version ""
    out node-version-file "$file"
  else
    out node-version 24
    out node-version-file ""
  fi
fi

# packageManager and lockfile: working-directory first, then the repository root (monorepo app)
package_json=package.json
[[ -f "$(rel package.json)" ]] && grep -q '"packageManager"' "$(rel package.json)" && package_json="$(rel package.json)"
out package-json "$package_json"

# pnpm: pnpm/action-setup, unless the runner image ships it (/opt/pnpm/<version>/pnpm).
# opt: the exact version is pre-baked. self: a pre-baked pnpm >= 11 downloads the pinned version into PNPM_HOME.
pnpm_version="${PNPM_VERSION:-}"
from_package_json=false
if [[ -z "$pnpm_version" && -f "$package_json" ]]; then
  pnpm_version="$(sed -nE 's/.*"packageManager"[[:space:]]*:[[:space:]]*"pnpm@([^"+]+).*/\1/p' "$package_json" | head -1)"
  from_package_json=true
fi
pnpm_mode=action
pnpm_dir=""
opt="${PNPM_OPT_DIR:-/opt/pnpm}"
if [[ "$pnpm_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && -d "$opt" ]]; then
  if [[ -x "$opt/$pnpm_version/pnpm" ]]; then
    pnpm_mode=opt
    pnpm_dir="$opt/$pnpm_version"
  # Only for the working-directory's own pin: pnpm in a subdirectory does not see a root packageManager
  # unless it is a workspace member, so it would run the newest pre-baked version instead.
  elif [[ "$from_package_json" == true && "$package_json" == "$(rel package.json)" \
    && "${pnpm_version%%.*}" -ge 11 && -n "${PNPM_HOME:-}" ]]; then
    newest="$(find "$opt" -mindepth 2 -maxdepth 2 -name pnpm -perm -u+x -printf '%h\n' 2>/dev/null \
      | sed 's#.*/##' | grep -E '^(1[1-9]|[2-9][0-9])\.[0-9]+\.[0-9]+$' | sort -V | tail -1 || true)"
    if [[ -n "$newest" ]]; then
      pnpm_mode=self
      pnpm_dir="$opt/$newest"
    fi
  fi
fi
out pnpm-mode "$pnpm_mode"
case "$pnpm_mode" in
  opt) echo "pnpm ${pnpm_version} from ${pnpm_dir}" ;;
  self) echo "pnpm ${pnpm_version} via ${pnpm_dir}/pnpm (downloads into ${PNPM_HOME})" ;;
esac
if [[ -n "$pnpm_dir" ]]; then
  : "${GITHUB_PATH:=/dev/null}"
  echo "$pnpm_dir" >> "$GITHUB_PATH"
fi

# Local store on the runner (the host mounts it; per-job copy or read-only). pnpm >= 11 ignores npm_config_* and reads pnpm_config_*;
# pnpm 10 reads npm_config_*, but a storeDir in pnpm-workspace.yaml wins over it there.
if [[ "${CI_LOCAL_CACHE:-}" == "1" ]]; then
  : "${GITHUB_ENV:=/dev/null}"
  store="${pnpm_config_store_dir:-${npm_config_store_dir:-/data/store/pnpm}}"
  # A read-only store (trusted, filled by the host) cannot take new packages: use a per-job one.
  if [[ -d "$store" && ! -w "$store" ]]; then
    echo "::notice::pnpm store ${store} is read-only, using a per-job store"
    store="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/pnpm-store"
  fi
  echo "pnpm store-dir ${store}"
  printf 'pnpm_config_store_dir=%s\nnpm_config_store_dir=%s\n' "$store" "$store" >> "$GITHUB_ENV"
fi

lockfile=""
if [[ -f "$(rel pnpm-lock.yaml)" ]]; then lockfile="$(rel pnpm-lock.yaml)"
elif [[ -f pnpm-lock.yaml ]]; then lockfile=pnpm-lock.yaml; fi
out lockfile "$lockfile"

# CI_LOCAL_CACHE=1 alone: the store is local, skip the Actions cache. With CI_CACHE_SCOPED=1 (the
# runner's cache server scopes entries per repository and ref, like GitHub) the store is cached as on
# hosted runners, since per-job stores start empty.
case "${CACHE:-auto}" in
  auto) if [[ "${CI_LOCAL_CACHE:-}" == "1" && "${CI_CACHE_SCOPED:-}" != "1" ]]; then out node-cache ""; else out node-cache pnpm; fi ;;
  off) out node-cache "" ;;
  *) echo "::error::invalid cache: ${CACHE} (auto, off)"; exit 1 ;;
esac

owner="${OWNER:-${GITHUB_REPOSITORY_OWNER:-}}"
owner="${owner,,}"
case "${REGISTRY:-github}" in
  github)
    [[ -n "${SCOPE:-}" || -n "$owner" ]] || { echo "::error::scope is empty and the repository owner is unknown"; exit 1; }
    out registry-url https://npm.pkg.github.com
    out scope "${SCOPE:-@${owner}}"
    ;;
  npmjs)
    # Public npm needs no .npmrc; only write one for a scope or a token
    if [[ -n "${SCOPE:-}" || "${HAS_TOKEN:-false}" == true ]]; then
      out registry-url https://registry.npmjs.org
    else
      out registry-url ""
    fi
    out scope "${SCOPE:-}"
    ;;
  *) echo "::error::invalid registry: ${REGISTRY} (github, npmjs)"; exit 1 ;;
esac

if [[ "${BUN:-}" == "file" ]]; then
  [[ -s "$(rel .bun-version)" ]] || { echo "::error::bun: file, but $(rel .bun-version) is missing"; exit 1; }
  out bun-version ""
  out bun-version-file "$(rel .bun-version)"
else
  out bun-version "${BUN:-}"
  out bun-version-file ""
fi
