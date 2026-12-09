#!/usr/bin/env bash
# Runner label contract lint. Run: tests/runner-labels/check.sh [workflow files...] (default: .github/workflows/*.yml, templates/**/*.yml).
# - The last fallback of every `||` chain must be a GitHub-hosted label, never blacksmith-* or selfhosted-*.
#   Only exception, for jobs that require self-hosted: exactly
#   `${{ github.event.repository.private && vars.CI_SELFHOSTED || 'selfhosted-linux' }}`.
# - Every CI_RUNNER_{LIGHT,STANDARD,HEAVY} must be preceded by `vars.CI_SELFHOSTED ||`, and
#   `vars.CI_SELFHOSTED ||` may only precede those tiers (never ARM64, MACOS or a literal).
# - Every vars.CI_SELFHOSTED and vars.CI_RUNNER_* must sit inside a `github.event.repository.private &&`
#   guard: directly after it, or inside the parenthesized group that follows it. A negated
#   `!github.event.repository.private` is never a guard (and is an error).
# `runs-on: ${{ matrix.<key> }}` lints the `<key>:` values of the same file. Reusable-workflow inputs
# `runner-*:` (in `with:`) are linted like runs-on.
set -euo pipefail

if (($# == 0)); then
  cd "$(dirname "${BASH_SOURCE[0]}")/../.."
  mapfile -t files < <(find .github/workflows templates -name '*.yml' | sort)
  set -- "${files[@]}"
fi

# One line per value of <key>: <file>\t<line>\t<value>. Block scalars (>-, |) are joined.
extract() {
  local key="$1"
  shift
  awk -v key="$key" '
    function flush() { if (block) { print prev "\t" start "\t" out; block = 0 } }
    FNR == 1 { flush(); prev = FILENAME }
    block {
      if ($0 ~ /^[[:space:]]*$/ || match($0, /[^ ]/) > indent) { out = out " " $0; next }
      flush()
    }
    $0 ~ "^[[:space:]]*(-[[:space:]]+)?" key ":" {
      indent = match($0, /[^ -]/)
      val = $0
      sub("^[[:space:]]*(-[[:space:]]+)?" key ":[[:space:]]*", "", val)
      if (val ~ /^[>|][-+]?$/) { block = 1; start = FNR; out = ""; next }
      print FILENAME "\t" FNR "\t" val
    }
    END { flush() }
  ' "$@"
}

# Prints the number of vars.CI_SELFHOSTED / vars.CI_RUNNER_* references outside a private guard.
unguarded() {
  awk -v s="${1,,}" 'BEGIN {
    n = length(s); ng = 0
    guard = "github\\.event\\.repository\\.private[[:space:]]*&&[[:space:]]*"
    rest = s; off = 0
    while (match(rest, guard)) {
      start = off + RSTART + RLENGTH; i = start
      if (substr(s, i, 1) == "(") {
        depth = 0
        for (; i <= n; i++) { c = substr(s, i, 1); if (c == "(") depth++; else if (c == ")") { depth--; if (depth == 0) break } }
      } else {
        while (i <= n && substr(s, i, 1) !~ /[[:space:]|)&]/) i++
        i--
      }
      gs[++ng] = start; ge[ng] = i
      off = off + RSTART + RLENGTH - 1; rest = substr(s, off + 1)
    }
    bad = 0; rest = s; off = 0
    while (match(rest, /vars\.ci_(selfhosted|runner_[a-z0-9_]+)/)) {
      pos = off + RSTART; ok = 0
      for (k = 1; k <= ng; k++) if (pos >= gs[k] && pos <= ge[k]) ok = 1
      if (!ok) bad++
      off = off + RSTART + RLENGTH - 1; rest = substr(s, off + 1)
    }
    print bad
  }'
}

failed=0
error() { echo "::error file=$1,line=$2::$3"; failed=1; }

# lint <file> <line> <value>
lint() {
  local file="$1" line="$2" value="$3" labels label tiers guarded selfhosted
  # Requires self-hosted (queues while the pool is down); expression contexts are case-insensitive.
  local required="^\\$\\{\\{[[:space:]]*github\\.event\\.repository\\.private[[:space:]]*&&[[:space:]]*vars\\.ci_selfhosted[[:space:]]*\\|\\|[[:space:]]*'selfhosted-linux'[[:space:]]*\\}\\}([[:space:]]+#.*)?$"
  local lowered="${value,,}"
  local negated='![[:space:]]*[(]*[[:space:]]*github\.event\.repository\.private'
  if [[ "$lowered" =~ $negated ]]; then
    error "$file" "$line" "negated private guard: use exactly 'github.event.repository.private &&'"
    return 0
  fi
  [[ "$lowered" =~ $required ]] && return 0
  # A plain label is its own last fallback; inside an expression every `|| '<label>'` is.
  # shellcheck disable=SC2016 # literal ${{
  if [[ "$value" == *'${{'* ]]; then
    labels="$(grep -oE "\|\|[[:space:]]*'[^']+'" <<< "$value" | sed -E "s/^\|\|[[:space:]]*'//; s/'$//" || true)"
  else
    # Strip a comment, a flow sequence and YAML quotes.
    labels="$(sed -E 's/[[:space:]]+#.*$//; s/^\[//; s/\]$//' <<< "$value" | tr ',' '\n' | sed -E "s/^[[:space:]]*//; s/[[:space:]]*$//; s/^\"(.*)\"$/\1/; s/^'(.*)'$/\1/")"
  fi
  while IFS= read -r label; do
    [[ -z "$label" ]] && continue
    if [[ "$label" =~ ^(blacksmith-|selfhosted-) ]]; then
      error "$file" "$line" "runner falls back to '$label'; the last fallback must be a GitHub-hosted label"
    fi
  done <<< "$labels"

  # Expression contexts are case-insensitive.
  tiers="$({ grep -oiE 'vars\.CI_RUNNER_(LIGHT|STANDARD|HEAVY)' <<< "$value" || true; } | wc -l)"
  guarded="$({ grep -oiE 'vars\.CI_SELFHOSTED[[:space:]]*\|\|[[:space:]]*vars\.CI_RUNNER_(LIGHT|STANDARD|HEAVY)' <<< "$value" || true; } | wc -l)"
  if ((tiers != guarded)); then
    error "$file" "$line" "every vars.CI_RUNNER_{LIGHT,STANDARD,HEAVY} must follow 'vars.CI_SELFHOSTED ||'"
  fi
  if (($(unguarded "$value") > 0)); then
    error "$file" "$line" "every vars.CI_SELFHOSTED / vars.CI_RUNNER_* must be guarded by 'github.event.repository.private &&'"
  fi
  selfhosted="$({ grep -oiE 'vars\.CI_SELFHOSTED([^A-Za-z0-9_]|$)' <<< "$value" || true; } | wc -l)"
  if ((selfhosted != guarded)); then
    error "$file" "$line" "'vars.CI_SELFHOSTED ||' may only precede vars.CI_RUNNER_{LIGHT,STANDARD,HEAVY}"
  fi
}

matrix_re='^\$\{\{[[:space:]]*matrix\.([A-Za-z0-9_-]+)[[:space:]]*\}\}$'
while IFS=$'\t' read -r file line value; do
  if [[ "$value" =~ $matrix_re ]]; then
    while IFS=$'\t' read -r mfile mline mvalue; do
      lint "$mfile" "$mline" "$mvalue"
    done < <(extract "${BASH_REMATCH[1]}" "$file")
  else
    lint "$file" "$line" "$value"
  fi
done < <(extract runs-on "$@"; extract 'runner-[a-z0-9-]+' "$@")

if ((failed)); then
  exit 1
fi
echo "runner label contract ok ($# files)"
