#!/usr/bin/env bash
# Create a kind cluster at a given Kubernetes version.
#
#   scripts/setup/kind.sh --k8s v1.32.0 [--name rook-ci] [--workers 1]
#
# Node image is derived as kindest/node:<version>. If a consumer branch needs a
# digest-pinned node image, add a `kubernetes.node-image` key to the schema
# rather than special-casing a repo here.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/common.sh"

K8S_VERSION=""
CLUSTER_NAME="rook-ci"
WORKERS=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --k8s)
      K8S_VERSION="$2"; shift 2
      ;;
    --name)
      CLUSTER_NAME="$2"; shift 2
      ;;
    --workers)
      WORKERS="$2"; shift 2
      ;;
    *) die "unknown argument: $1" ;;
  esac
done

[[ -n "$K8S_VERSION" ]] || die "--k8s is required (e.g. --k8s v1.32.0)"
[[ "$K8S_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
  die "--k8s must look like v1.32.0, got: ${K8S_VERSION}"

require_cmd kind kubectl docker

group_start "Create kind cluster ${CLUSTER_NAME} (k8s ${K8S_VERSION}, ${WORKERS} worker(s))"

config_file="$(mktemp)"
trap 'rm -f "$config_file"' EXIT

{
  echo "kind: Cluster"
  echo "apiVersion: kind.x-k8s.io/v1alpha4"
  echo "nodes:"
  echo "  - role: control-plane"
  for _ in $(seq 1 "$WORKERS"); do
    echo "  - role: worker"
    # TODO(port): Rook integration needs raw block devices on worker nodes.
    #   Port the loopback/LVM device setup out of the existing
    #   rook/rook .github/workflows/*.yaml and tests/scripts/ here.
  done
} >"$config_file"

kind create cluster \
  --name "$CLUSTER_NAME" \
  --image "kindest/node:${K8S_VERSION}" \
  --config "$config_file" \
  --wait 180s

kubectl cluster-info --context "kind-${CLUSTER_NAME}"
kubectl get nodes -o wide

echo "KIND_CLUSTER_NAME=${CLUSTER_NAME}" >>"${GITHUB_ENV:-/dev/null}"

group_end
