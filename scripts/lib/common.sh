#!/usr/bin/env bash
# Shared helpers for rook-ci scripts. Source this, do not execute it.
#
#   source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
#
# Every script in rook-ci must be runnable on a developer laptop with no
# GitHub Actions environment present. The group/log helpers degrade gracefully.

set -euo pipefail

CI_ARTIFACTS_DIR="${CI_ARTIFACTS_DIR:-_artifacts}"
export CI_ARTIFACTS_DIR

log() { printf '\033[0;36m==>\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[0;33mWARN\033[0m %s\n' "$*" >&2; }
err() { printf '\033[0;31mERROR\033[0m %s\n' "$*" >&2; }
die() {
  err "$*"; exit 1
}

on_actions() { [[ -n "${GITHUB_ACTIONS:-}" ]]; }

group_start() { if on_actions; then echo "::group::$*"; else log "$*"; fi; }
group_end() { if on_actions; then echo "::endgroup::"; fi; }

# require_cmd kind kubectl
require_cmd() {
  local missing=()
  for c in "$@"; do command -v "$c" >/dev/null 2>&1 || missing+=("$c"); done
  ((${#missing[@]} == 0)) || die "missing required command(s): ${missing[*]}"
}

# retry <attempts> <command...>
# Used for integration suites; `retries` in ci.yaml feeds this.
retry() {
  local attempts="$1"; shift
  local n=1
  until "$@"; do
    if ((n >= attempts)); then
      err "command failed after ${n} attempt(s): $*"
      return 1
    fi
    warn "attempt ${n}/${attempts} failed, retrying: $*"
    n=$((n + 1))
    sleep $((n * 5))
  done
}

# Record a line in the GitHub step summary (no-op locally).
summary() {
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n' "$*" >>"$GITHUB_STEP_SUMMARY"
  else
    log "$*"
  fi
}

mkartifacts() { mkdir -p "$CI_ARTIFACTS_DIR"; }
