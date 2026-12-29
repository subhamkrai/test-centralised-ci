#!/usr/bin/env bash

# Source: https://github.com/rook/kubectl-rook-ceph/blob/master/tests/github-action-helper.sh

set -xeEo pipefail


#############
# VARIABLES #
#############
: "${FUNCTION:=${1}}"


# BLOCK is this repo's name for the device under test. Rather than keeping a
# copy of rook's discovery logic, call rook's helper for it: the file is
# carried in this repo and copied in beside this one as
# rook-github-action-helper.sh, and it dispatches any of its functions by
# name. Its `set -x` trace goes to stderr, so this captures only the value.
ROOK_HELPER="${BASH_SOURCE%/*}/rook-github-action-helper.sh"
# Checked explicitly. A failed command substitution inside the ${VAR:=...}
# below does not trip `set -e`, so a missing file would leave BLOCK empty and
# every later `$(block_dev)` would operate on '' -- silently, and still green.
# That is this repo's own bug on main today; do not reintroduce it here.
if [ ! -x "$ROOK_HELPER" ]; then
  echo "$ROOK_HELPER not found or not executable." >&2
  echo "Copy it in beside this script:" >&2
  echo "  cp .ci/scripts/rook/github-action-helper.sh tests/rook-github-action-helper.sh" >&2
  exit 1
fi
: "${BLOCK:=$("$ROOK_HELPER" block_dev_basename)}"

# Default namespace values
DEFAULT_OPERATOR_NS="rook-ceph"
DEFAULT_CLUSTER_NS="rook-ceph"

DEFAULT_TIMEOUT=600

# Tool versions
# The minikube/crictl/cri-dockerd/cni pins that used to live here are gone:
# setup-minikube.sh derives them from the kubernetes version it is given.

# Source: https://github.com/rook/kubectl-rook-ceph/blob/master/tests/github-action-helper.sh
install_minikube_with_none_driver() {
  # Delegation, not a copy. scripts/common/setup-minikube.sh is the single
  # implementation shared with rook; it derives the minikube and crictl
  # versions from the kubernetes version instead of pinning them, which is
  # what had drifted in all eight copies of this function.
  #
  # Overrides if this repo ever needs to differ: CRICTL_VERSION,
  # MINIKUBE_VERSION, CONTAINER_RUNTIME, CNI_PLUGIN_VERSION,
  # CRI_DOCKERD_VERSION, ARCH_SUFFIX, MINIKUBE_MEMORY, MINIKUBE_CPUS.
  "${BASH_SOURCE%/*}/setup-minikube.sh" "$@"
}

download_and_modify_yaml() {
    local url="$1"
    local output_file="$2"
    local operator_ns="${3:-$DEFAULT_OPERATOR_NS}"
    local cluster_ns="${4:-$DEFAULT_CLUSTER_NS}"

    echo "Downloading $output_file from $url"

    if ! curl -fL "$url" -o "$output_file"; then
        echo "Failed to download $output_file from $url" >&2
        return 1
    fi

    if [[ "$operator_ns" != "$DEFAULT_OPERATOR_NS" || "$cluster_ns" != "$DEFAULT_CLUSTER_NS" ]]; then
        sed -i "s|rook-ceph # namespace:operator|${operator_ns} # namespace:operator|g" "$output_file"
        sed -i "s|rook-ceph # namespace:cluster|${cluster_ns} # namespace:cluster|g" "$output_file"
        sed -i "s|namespace: rook-ceph|namespace: ${operator_ns}|g" "$output_file"
    fi
}

# Apply YAML with kubectl
apply_yaml() {
    local file="$1"
    kubectl create -f "$file"
}

# Apply YAML from URL directly
apply_yaml_from_url() {
    local url="$1"
    kubectl create -f "$url"
}

deploy_rook() {
    local operator_ns="${1:-$DEFAULT_OPERATOR_NS}"
    local cluster_ns="${2:-$DEFAULT_CLUSTER_NS}"

    echo "Starting Rook-Ceph deployment"
    echo "Operator namespace: $operator_ns"
    echo "Cluster namespace: $cluster_ns"

    # Create custom namespaces if needed
    if [[ "$operator_ns" != "$DEFAULT_OPERATOR_NS" ]]; then
        echo "Creating operator namespace: $operator_ns"
        kubectl create namespace "$operator_ns" || echo "Namespace $operator_ns already exists"
    fi
    if [[ "$cluster_ns" != "$DEFAULT_CLUSTER_NS" && "$cluster_ns" != "$operator_ns" ]]; then
        echo "Creating cluster namespace: $cluster_ns"
        kubectl create namespace "$cluster_ns" || echo "Namespace $cluster_ns already exists"
    fi

    echo "Deploying Rook common resources..."
    download_and_modify_yaml "https://raw.githubusercontent.com/rook/rook/master/deploy/examples/common.yaml" "common.yaml" "$operator_ns" "$cluster_ns"
    apply_yaml "common.yaml"

    echo "Deploying Custom Resource Definitions (CRDs)..."
    apply_yaml_from_url "https://raw.githubusercontent.com/rook/rook/master/deploy/examples/crds.yaml"

    echo "Deploying Rook operator..."
    download_and_modify_yaml "https://raw.githubusercontent.com/rook/rook/master/deploy/examples/operator.yaml" "operator.yaml" "$operator_ns" "$cluster_ns"
    apply_yaml "operator.yaml"

    echo "Deploying CSI operator..."
    download_and_modify_yaml "https://raw.githubusercontent.com/rook/rook/master/deploy/examples/csi-operator.yaml" "csi-operator.yaml" "$operator_ns" "$cluster_ns"
    apply_yaml "csi-operator.yaml"

    # Wait for operator to be ready before proceeding
    echo "Waiting for Rook operator to become ready..."
    wait_for_operator_pod_to_be_ready_state "$operator_ns"

    echo "Deploying Ceph cluster with device filter for $BLOCK..."
    download_and_modify_yaml "https://raw.githubusercontent.com/rook/rook/master/deploy/examples/cluster-test.yaml" "cluster-test.yaml" "$operator_ns" "$cluster_ns"
    sed -i "s|#deviceFilter:|deviceFilter: ${BLOCK/\/dev\//}|g" cluster-test.yaml
    apply_yaml "cluster-test.yaml"

    echo "Waiting for Ceph cluster to become ready..."
    wait_for_ceph_cluster_to_be_ready_state "$cluster_ns"

    echo "Deploying Ceph toolbox for management..."
    download_and_modify_yaml "https://raw.githubusercontent.com/rook/rook/master/deploy/examples/toolbox.yaml" "toolbox.yaml" "$operator_ns" "$cluster_ns"
    apply_yaml "toolbox.yaml"

    # Deploy storage class
    echo "Deploying RBD storage class..."
    download_and_modify_yaml "https://raw.githubusercontent.com/rook/rook/master/deploy/examples/csi/rbd/storageclass-test.yaml" "storageclass-rbd.yaml" "$operator_ns" "$cluster_ns"
    if [[ "$operator_ns" != "$DEFAULT_OPERATOR_NS" ]]; then
        sed -i "s|provisioner: rook-ceph.rbd.csi.ceph.com|provisioner: ${operator_ns}.rbd.csi.ceph.com|g" storageclass-rbd.yaml
    fi
    apply_yaml "storageclass-rbd.yaml"

    echo "Rook-Ceph deployment completed successfully!"
}

# CI deploys Rook only. Install a dummy StorageCluster API so
# `odf get health` can list CRs.
install_dummy_storagecluster() {
    local cluster_ns="${1:-openshift-storage}"

    echo "Installing dummy StorageCluster CRD and CR in namespace $cluster_ns"

    kubectl apply -f - <<'EOF'
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: storageclusters.ocs.openshift.io
spec:
  group: ocs.openshift.io
  names:
    kind: StorageCluster
    listKind: StorageClusterList
    plural: storageclusters
    singular: storagecluster
  scope: Namespaced
  versions:
    - name: v1
      served: true
      storage: true
      schema:
        openAPIV3Schema:
          type: object
          x-kubernetes-preserve-unknown-fields: true
EOF

    kubectl wait --for=condition=Established crd/storageclusters.ocs.openshift.io --timeout=60s

    kubectl apply -f - <<EOF
apiVersion: ocs.openshift.io/v1
kind: StorageCluster
metadata:
  name: ocs-storagecluster
  namespace: ${cluster_ns}
spec: {}
EOF
}

#################
# WAIT FUNCTIONS
#################

# Wait for ceph cluster to be ready
wait_for_ceph_cluster_to_be_ready_state() {
    local cluster_ns="$1"

    echo "Waiting for CephCluster to be ready in namespace $cluster_ns"
    if ! kubectl wait --for=condition=Ready cephcluster my-cluster -n "$cluster_ns" --timeout=${DEFAULT_TIMEOUT}s; then
        echo "CephCluster failed to become ready, current status:"
        kubectl get cephcluster -A
        exit 1
    fi
}

# Wait for operator pod to be ready
wait_for_operator_pod_to_be_ready_state() {
    local operator_ns="$1"

    echo "Waiting for operator pod to be ready in namespace $operator_ns"
    kubectl wait --for=condition=Ready pod -l app=rook-ceph-operator -n "$operator_ns" --timeout=${DEFAULT_TIMEOUT}s
}

########
# MAIN #
########

FUNCTION="$1"
shift # remove function arg now that we've recorded it

# Call the function with the remainder of the user-provided args
if ! "$FUNCTION" "$@"; then
    echo "Function '$FUNCTION' failed" >&2
    exit 1
fi

echo "Function '$FUNCTION' completed successfully!"
