#!/usr/bin/env bash
# Verify every rook-ci pin has a matching ci-ref.
#
#   scripts/lint/check-pins.sh [dir ...]     # default: .github/workflows
#
# GitHub forbids expressions in `uses:`, so each caller writes the rook-ci SHA
# twice. If the two drift, the workflow DEFINITION comes from one commit and
# the SCRIPTS from another -- the nastiest failure mode of this design, because
# it usually still runs and merely behaves oddly.
#
# Run this in every consumer repo. It is cheap and it catches a hand-edit that
# Renovate would have kept in sync.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/common.sh"

CI_REPO="${CI_REPO:-subhamkrai/test-centralised-ci}"

dirs=("$@")
((${#dirs[@]})) || dirs=(".github/workflows")

status=0
checked=0

for dir in "${dirs[@]}"; do
  [[ -d "$dir" ]] || {
    warn "no such directory: ${dir}"; continue
  }
  while IFS= read -r file; do
    checked=$((checked + 1))
    pending_sha=""
    pending_line=0
    lineno=0
    while IFS= read -r line; do
      lineno=$((lineno + 1))

      # Skip comments: this file's own header talks about `uses:` and `ci-ref:`.
      [[ "$line" =~ ^[[:space:]]*# ]] && continue

      if [[ "$line" =~ ^[[:space:]]*uses:[[:space:]]*${CI_REPO}/\.github/workflows/[^@]+@([a-f0-9]{40}) ]]; then
        if [[ -n "$pending_sha" ]]; then
          err "${file}:${pending_line}: uses: pin has no ci-ref: before the next one"
          status=1
        fi
        pending_sha="${BASH_REMATCH[1]}"
        pending_line=$lineno

      elif [[ "$line" =~ ^[[:space:]]*uses:[[:space:]]*${CI_REPO}/\.github/workflows/[^@]+@([^[:space:]]+) ]]; then
        err "${file}:${lineno}: pinned to '${BASH_REMATCH[1]}', expected a 40-char sha"
        status=1

      elif [[ "$line" =~ ^[[:space:]]*ci-ref:[[:space:]]*\"?([a-f0-9]{40})\"? ]]; then
        ref="${BASH_REMATCH[1]}"
        if [[ -z "$pending_sha" ]]; then
          err "${file}:${lineno}: ci-ref: with no preceding ${CI_REPO} uses: pin"
          status=1
        elif [[ "$ref" != "$pending_sha" ]]; then
          err "${file}:${lineno}: ci-ref ${ref:0:12}... does not match the uses: pin ${pending_sha:0:12}... on line ${pending_line}"
          status=1
        fi
        pending_sha=""

      elif [[ "$line" =~ ^[[:space:]]*ci-ref:[[:space:]]*\"?([^\"[:space:]]+)\"? ]]; then
        err "${file}:${lineno}: ci-ref is '${BASH_REMATCH[1]}', expected a 40-char sha"
        status=1
      fi
    done <"$file"

    if [[ -n "$pending_sha" ]]; then
      err "${file}:${pending_line}: uses: pin has no matching ci-ref:"
      status=1
    fi
  done < <(find "$dir" -maxdepth 1 \( -name '*.yml' -o -name '*.yaml' \) | sort)
done

if ((status == 0)); then
  log "pins consistent across ${checked} file(s)"
fi
exit "$status"
