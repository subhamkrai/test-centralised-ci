#!/usr/bin/env bash
# Orchestrate one integration suite against an already-provisioned cluster.
#
#   scripts/test/integration.sh --suite smoke [--retries 1] [--timeout 90]
#
# THE SEAM: the test CODE lives in the consumer repo (rook/rook tests/...).
# rook-ci owns only the orchestration -- env prep, invocation, retry, artifacts.
# If you ever find yourself copying a Rook test helper into this repo, stop:
# that belongs in the consumer repo.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/common.sh"

SUITE=""
RETRIES=0
TIMEOUT_MIN=90

while [[ $# -gt 0 ]]; do
  case "$1" in
    --suite)
      SUITE="$2"; shift 2
      ;;
    --retries)
      RETRIES="$2"; shift 2
      ;;
    --timeout)
      TIMEOUT_MIN="$2"; shift 2
      ;;
    *) die "unknown argument: $1" ;;
  esac
done

[[ -n "$SUITE" ]] || die "--suite is required"
[[ "$SUITE" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "invalid suite name: ${SUITE}"

require_cmd go kubectl
mkartifacts

# CEPH_IMAGE is passed through the environment by the workflow, never
# interpolated into this script's command line. See SECURITY.md.
: "${CEPH_IMAGE:=}"
[[ -n "$CEPH_IMAGE" ]] && log "Ceph image: ${CEPH_IMAGE}"

run_suite() {
  # TODO(port): replace with the real invocation from the consumer repo's
  # existing workflow. For rook/rook this is roughly:
  #
  #   go test -v -timeout "${TIMEOUT_MIN}m" \
  #     ./tests/integration/... \
  #     -run "TestCephSmokeSuite" \
  #     --test.v
  #
  # Keep the suite -> -run mapping in the CONSUMER repo (a Makefile target or
  # tests/suites.yaml), not here. rook-ci should call a stable entrypoint such
  # as `make test-integration SUITE=<name>` so each branch can evolve its own
  # suite list without a rook-ci change.
  if [[ -f Makefile ]] && grep -qE '^test-integration:' Makefile; then
    make test-integration SUITE="$SUITE" TIMEOUT="${TIMEOUT_MIN}m"
  else
    die "no 'test-integration' make target found in the consumer repo.
  rook-ci calls a stable entrypoint rather than hardcoding each repo's
  go test invocation. Add a 'test-integration' target that honours
  SUITE and TIMEOUT, or open an issue in rook-ci to add an alternative."
  fi
}

group_start "Integration suite: ${SUITE}"
set +e
retry "$((RETRIES + 1))" run_suite 2>&1 | tee "${CI_ARTIFACTS_DIR}/integration-${SUITE}.log"
status="${PIPESTATUS[0]}"
set -e
group_end

if ((status == 0)); then
  summary ":white_check_mark: integration suite \`${SUITE}\` passed"
else
  summary ":x: integration suite \`${SUITE}\` failed"
fi
exit "$status"
