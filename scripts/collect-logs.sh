#!/usr/bin/env bash
# Collect cluster state after a failure. Always exits 0 -- a broken log
# collector must never mask the real test failure.
#
#   scripts/collect-logs.sh [--namespace rook-ceph] [--out _artifacts]

# common.sh turns on -euo pipefail; turn the strict flags back off afterwards.
# A missing pod, a crashed container or an unset var must not stop collection.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh" || true
set +eu
set +o pipefail

NAMESPACES=("rook-ceph" "kube-system")
OUT="${CI_ARTIFACTS_DIR:-_artifacts}/cluster"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --namespace)
      NAMESPACES=("$2"); shift 2
      ;;
    --out)
      OUT="$2"; shift 2
      ;;
    *) shift ;;
  esac
done

mkdir -p "$OUT"
command -v kubectl >/dev/null 2>&1 || {
  echo "kubectl not found; nothing to collect"; exit 0
}

echo "::group::Collect cluster logs -> ${OUT}"

kubectl get nodes -o wide >"${OUT}/nodes.txt" 2>&1
kubectl get events -A --sort-by=.lastTimestamp >"${OUT}/events.txt" 2>&1
kubectl get all -A -o wide >"${OUT}/all-resources.txt" 2>&1

for ns in "${NAMESPACES[@]}"; do
  nsdir="${OUT}/${ns}"
  mkdir -p "$nsdir"
  kubectl -n "$ns" describe pods >"${nsdir}/describe-pods.txt" 2>&1
  for pod in $(kubectl -n "$ns" get pods -o name 2>/dev/null); do
    safe="${pod#pod/}"
    kubectl -n "$ns" logs "$pod" --all-containers --tail=-1 \
      >"${nsdir}/${safe}.log" 2>&1
    kubectl -n "$ns" logs "$pod" --all-containers --previous --tail=-1 \
      >"${nsdir}/${safe}.previous.log" 2>&1 || rm -f "${nsdir}/${safe}.previous.log"
  done
done

# TODO(port): add the Ceph-specific collection from rook/rook
# tests/scripts/collect-logs.sh (ceph status, osd tree, crash ls, must-gather).

echo "::endgroup::"
exit 0
