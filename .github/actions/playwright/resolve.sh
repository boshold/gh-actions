#!/usr/bin/env bash
# Resolves the installed Playwright version, browser cache path and cache toggle.
set -euo pipefail

: "${GITHUB_OUTPUT:=/dev/stdout}"
out() { printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"; }

version=""
for pkg in @playwright/test playwright playwright-core; do
  version="$(node -e 'try { process.stdout.write(require(process.argv[1] + "/package.json").version) } catch {}' "$pkg")"
  [[ -n "$version" ]] && break
done
[[ -n "$version" ]] || { echo "::error::Playwright not resolvable from $(pwd); install dependencies first"; exit 1; }
echo "playwright ${version}"
out version "$version"

if [[ -n "${PLAYWRIGHT_BROWSERS_PATH:-}" ]]; then
  path="$PLAYWRIGHT_BROWSERS_PATH"
else
  case "${RUNNER_OS:-Linux}" in
    macOS) path="$HOME/Library/Caches/ms-playwright" ;;
    Windows) path="${LOCALAPPDATA:-$HOME/AppData/Local}/ms-playwright" ;;
    *) path="$HOME/.cache/ms-playwright" ;;
  esac
fi

read -r -a browsers <<< "${BROWSERS:-chromium}"
for b in "${browsers[@]}"; do
  [[ "$b" =~ ^[a-z0-9_-]+$ ]] || { echo "::error::invalid browser: ${b}"; exit 1; }
done

# Runner image with baked browsers (CI_PLAYWRIGHT_BAKED_PATH, read-only): use them when the version
# matches and every requested browser is there; otherwise install into a writable per-job path.
install=true
baked="${CI_PLAYWRIGHT_BAKED_PATH:-}"
if [[ -n "$baked" && -r "$baked/.playwright-version" && "$(cat "$baked/.playwright-version")" == "$version" ]]; then
  all=true
  for b in "${browsers[@]}"; do
    dirs=("$baked/${b}"-*)
    [[ -d "${dirs[0]}" ]] || { all=false; break; }
  done
  if [[ "$all" == true ]]; then
    echo "baked browsers for playwright ${version} in ${baked}"
    path="$baked"
    install=false
  fi
fi
if [[ "$install" == true && -d "$path" && ! -w "$path" ]]; then
  echo "::notice::${path} is read-only, installing browsers into a per-job path"
  path="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/ms-playwright"
fi
if [[ "$path" != "${PLAYWRIGHT_BROWSERS_PATH:-}" && ( -n "${PLAYWRIGHT_BROWSERS_PATH:-}" || "$install" == false ) ]]; then
  : "${GITHUB_ENV:=/dev/null}"
  echo "PLAYWRIGHT_BROWSERS_PATH=${path}" >> "$GITHUB_ENV"
fi
out path "$path"
key="$(printf '%s\n' "${browsers[@]}" | sort -u | paste -sd- -)"
out browsers-key "$key"

# Runner images that set CI_LOCAL_CACHE=1 bake the browser host libraries; installing them needs root.
if [[ "${CI_LOCAL_CACHE:-}" == "1" ]]; then out with-deps false; else out with-deps true; fi

case "${CACHE:-auto}" in
  auto) if [[ "$install" == false || ( "${CI_LOCAL_CACHE:-}" == "1" && "${CI_CACHE_SCOPED:-}" != "1" ) ]]; then out cache false; else out cache true; fi ;;
  off) out cache false ;;
  *) echo "::error::invalid cache: ${CACHE} (auto, off)"; exit 1 ;;
esac
out install "$install"
