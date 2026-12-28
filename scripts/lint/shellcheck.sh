#!/usr/bin/env bash
# Shellcheck every tracked shell script in the current repo.
#
#   scripts/lint/shellcheck.sh [path ...]

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/common.sh"

require_cmd shellcheck git

paths=("$@")
if ((${#paths[@]} == 0)); then
  # while-read rather than mapfile: macOS still ships bash 3.2 and these
  # scripts must run on a developer laptop, not just on the runner.
  while IFS= read -r f; do
    paths+=("$f")
  done < <(git ls-files '*.sh' | grep -v '^\.ci/')
fi

if ((${#paths[@]} == 0)); then
  log "no shell scripts found; nothing to check"
  exit 0
fi

group_start "shellcheck (${#paths[@]} file(s))"
shellcheck --severity=warning --external-sources "${paths[@]}"
group_end
