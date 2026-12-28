#!/usr/bin/env bash
# Run golangci-lint against the consumer repo.
#
#   scripts/lint/golangci.sh --version v1.64.8 [--timeout 10m]
#
# Config resolution, deliberately in this order:
#   1. the consumer repo's own .golangci.yml   (branch-specific rules win)
#   2. rook-ci's configs/golangci.default.yml  (shared baseline)
# A repo that wants the shared baseline simply deletes its own file.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/common.sh"

VERSION=""
TIMEOUT="10m"
CI_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="$2"; shift 2
      ;;
    --timeout)
      TIMEOUT="$2"; shift 2
      ;;
    *) die "unknown argument: $1" ;;
  esac
done

[[ "$VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "--version must look like v1.64.8"
[[ "$TIMEOUT" =~ ^[0-9]+[smh]$ ]] || die "--timeout must look like 10m"

require_cmd go

args=(run --timeout "$TIMEOUT")
if [[ -f .golangci.yml || -f .golangci.yaml ]]; then
  log "using the consumer repo's own golangci config"
else
  log "using the shared baseline from rook-ci"
  args+=(--config "${CI_ROOT}/configs/golangci.default.yml")
fi

group_start "golangci-lint ${VERSION}"
go run "github.com/golangci/golangci-lint/cmd/golangci-lint@${VERSION}" "${args[@]}"
group_end
