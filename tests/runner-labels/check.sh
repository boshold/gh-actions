#!/usr/bin/env bash
# Runner label contract lint. Run: tests/runner-labels/check.sh [workflow files...] (default: .github/workflows/*.yml, templates/**/*.yml).
# - The last fallback of every `||` chain must be a GitHub-hosted label, never blacksmith-* or selfhosted-*.
# - Every CI_RUNNER_{LIGHT,STANDARD,HEAVY} must be preceded by `vars.CI_SELFHOSTED ||`.
set -euo pipefail

if (($# == 0)); then
  cd "$(dirname "${BASH_SOURCE[0]}")/../.."
  mapfile -t files < <(find .github/workflows templates -name '*.yml' | sort)
  set -- "${files[@]}"
fi

# One line per runs-on value: <file>:<line>\t<value>. Block scalars (>-, |) are joined.
extract() {
  awk '
    function flush() { if (block) { print FILENAME ":" start "\t" out; block = 0 } }
    FNR == 1 { flush() }
    block {
      if ($0 ~ /^[[:space:]]*$/ || match($0, /[^ ]/) > indent) { out = out " " $0; next }
      flush()
    }
    /^[[:space:]]*runs-on:/ {
      indent = match($0, /[^ ]/)
      val = $0
      sub(/^[[:space:]]*runs-on:[[:space:]]*/, "", val)
      if (val ~ /^[>|][-+]?$/) { block = 1; start = FNR; out = ""; next }
      print FILENAME ":" FNR "\t" val
    }
    END { flush() }
  ' "$@"
}

failed=0
error() { echo "::error file=${1%%:*},line=${1##*:}::$2"; failed=1; }

while IFS=$'\t' read -r loc value; do
  # A plain label is its own last fallback; inside an expression every `|| '<label>'` is.
  # shellcheck disable=SC2016 # literal ${{
  if [[ "$value" == *'${{'* ]]; then
    labels="$(grep -oE "\|\|[[:space:]]*'[^']+'" <<< "$value" | sed -E "s/^\|\|[[:space:]]*'//; s/'$//" || true)"
  else
    labels="$value"
  fi
  while IFS= read -r label; do
    [[ -z "$label" ]] && continue
    if [[ "$label" =~ ^(blacksmith-|selfhosted-) ]]; then
      error "$loc" "runs-on falls back to '$label'; the last fallback must be a GitHub-hosted label"
    fi
  done <<< "$labels"

  tiers="$({ grep -oE 'vars\.CI_RUNNER_(LIGHT|STANDARD|HEAVY)' <<< "$value" || true; } | wc -l)"
  guarded="$({ grep -oE 'vars\.CI_SELFHOSTED[[:space:]]*\|\|[[:space:]]*vars\.CI_RUNNER_(LIGHT|STANDARD|HEAVY)' <<< "$value" || true; } | wc -l)"
  if ((tiers != guarded)); then
    error "$loc" "every vars.CI_RUNNER_{LIGHT,STANDARD,HEAVY} must follow 'vars.CI_SELFHOSTED ||'"
  fi
done < <(extract "$@")

if ((failed)); then
  exit 1
fi
echo "runner label contract ok ($# files)"
