#!/usr/bin/env bash
# Run the consumer repository's unit tests.
#
#   scripts/test/unit.sh --packages ./... [--coverage]
#
# Runs in the CONSUMER repo checkout (the workflow's working directory), using
# the consumer's own go.mod and test code. rook-ci owns the invocation, not the
# tests themselves.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/common.sh"

PACKAGES="./..."
COVERAGE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --packages)
      PACKAGES="$2"; shift 2
      ;;
    --coverage)
      COVERAGE=1; shift
      ;;
    *) die "unknown argument: $1" ;;
  esac
done

require_cmd go
mkartifacts

group_start "go build ${PACKAGES}"
go build "$PACKAGES"
group_end

group_start "go vet ${PACKAGES}"
go vet "$PACKAGES"
group_end

args=(-v -timeout 30m)
if ((COVERAGE)); then
  args+=(-coverprofile="${CI_ARTIFACTS_DIR}/coverage.out" -covermode=atomic)
fi

group_start "go test ${PACKAGES}"
# common.sh sets -e and pipefail, so a failing `go test | tee` would abort here
# and never reach PIPESTATUS, the coverage summary or ::endgroup::.
set +e
go test "${args[@]}" "$PACKAGES" 2>&1 | tee "${CI_ARTIFACTS_DIR}/unit-test.log"
status="${PIPESTATUS[0]}"
set -e
group_end

if ((COVERAGE)) && [[ -f "${CI_ARTIFACTS_DIR}/coverage.out" ]]; then
  total="$(go tool cover -func="${CI_ARTIFACTS_DIR}/coverage.out" | awk '/^total:/ {print $3}')"
  summary "Unit test coverage: **${total}**"
fi

exit "$status"
