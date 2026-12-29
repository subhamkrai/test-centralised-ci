#!/usr/bin/env bash

# Copyright 2021 The Rook Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Start a single-node kubernetes cluster with the minikube "none" driver.
#
# THE single implementation. This code exists in eight places across the four
# repos, all structurally identical, differing only in the version numbers at
# the top:
#
#   red-hat-storage/rook  release-4.14, release-4.15, release-4.18 .. 4.21
#   rook/kubectl-rook-ceph  master   tests/github-action-helper.sh
#   red-hat-storage/odf-cli main     tests/github-action-helper.sh
#
# Every rook copy is broken in three ways at once. The kubernetes version the
# matrix asks for moved; the pins did not:
#
#   branch        k8s asks   minikube pin  its window        crictl pin
#   release-4.14  v1.27.3    v1.29.0       v1.16.0..v1.26.1  v1.26.0
#   release-4.15  v1.29.0    v1.31.2       v1.16.0..~v1.27   v1.28.0
#   release-4.18  v1.34.0    v1.34.0       v1.20.0..v1.31.0  v1.31.1
#   release-4.19  v1.34.0    v1.34.0       v1.20.0..v1.31.0  v1.32.0
#   release-4.20  v1.34.0    v1.36.0       v1.20.0..v1.33.1  v1.33.0
#   release-4.21  v1.35.0    v1.37.0       v1.28.0..v1.34.0  v1.34.0
#
# and, the one that actually kills the job: every rook copy installs
# cri-dockerd and then never tells minikube to use it. With no
# --container-runtime, minikube auto-detects containerd on the runner image:
#
#   ! Using the 'containerd' runtime with the 'none' driver is an untested
#     configuration!
#   X Exiting due to RUNTIME_ENABLE: Failed to start container runtime:
#     validate service connection: validate CRI v1 runtime API ...
#
# kubectl-rook-ceph and odf-cli already pass --container-runtime=docker and do
# not hit this. Their copies are otherwise the same code, so this file takes
# the better half of each: their explicit runtime and binary install, rook's
# cni plugin step, and derived versions instead of pinned ones.
#
# Usage:  setup-minikube.sh <kubernetes-version>     e.g. v1.34.0
#
# Overrides, for a branch that genuinely needs something different:
#
#   CRICTL_VERSION        default: derived -- matches the kubernetes minor
#   MINIKUBE_VERSION      default: derived -- oldest release whose support
#                                  window covers the kubernetes version
#   CONTAINER_RUNTIME     default: docker  (cri-dockerd is installed for it)
#   CNI_PLUGIN_VERSION    default: v1.7.1
#   CRI_DOCKERD_VERSION   default: v0.3.21
#   ARCH_SUFFIX           default: amd64
#   MINIKUBE_MEMORY       default: 6g
#   MINIKUBE_CPUS         default: 2

set -xeEo pipefail

KUBERNETES_VERSION="${1:-}"
if [ -z "$KUBERNETES_VERSION" ]; then
  echo "usage: $0 <kubernetes-version>   e.g. $0 v1.34.0" >&2
  exit 1
fi

# v1.34.0 -> v1.34.0 ; v1.34 -> v1.34.0. cri-tools publishes a .0 for every
# minor, so the patch level of the kubernetes version is deliberately dropped:
# matching the minor is what matters, matching the patch is not possible.
derive_crictl_version() {
  local k8s="$1"
  local minor="${k8s%.*}"
  # a bare "v1.34" has nothing to strip, so %.* would eat the minor instead
  case "$k8s" in
  v[0-9]*.[0-9]*.[0-9]*) echo "${minor}.0" ;;
  v[0-9]*.[0-9]*) echo "${k8s}.0" ;;
  *)
    echo "cannot derive a crictl version from '$k8s'; set CRICTL_VERSION" >&2
    exit 1
    ;;
  esac
}

# minikube only starts a kubernetes version inside its own support window,
# declared as OldestKubernetesVersion..NewestKubernetesVersion in
# pkg/minikube/constants/constants.go of each minikube release:
#
#   minikube v1.36.0   k8s v1.20.0 .. v1.33.1
#   minikube v1.37.0   k8s v1.28.0 .. v1.34.0
#   minikube v1.38.1   k8s v1.28.0 .. v1.35.1
#   minikube v1.39.0   k8s v1.28.0 .. v1.37.0
#
# minikube dropped everything below v1.28 at v1.37.0, so two releases cover
# every version these branches ask for (v1.27.3 .. v1.35.0) and a good deal
# either side. Pick on that boundary rather than per branch.
derive_minikube_version() {
  local minor="${1#v}"
  minor="${minor%%.*}.$(echo "$1" | cut -d. -f2)"
  # bash 3.2 on macOS has no (( )) on empty strings; keep it plain
  local major_minor_num
  major_minor_num=$(echo "$minor" | awk -F. '{printf "%d%03d", $1, $2}')
  if [ "$major_minor_num" -lt 1028 ]; then
    echo "v1.36.0" # k8s v1.20.0 .. v1.33.1
  else
    echo "v1.39.0" # k8s v1.28.0 .. v1.37.0
  fi
}

CRICTL_VERSION="${CRICTL_VERSION:-$(derive_crictl_version "$KUBERNETES_VERSION")}"
MINIKUBE_VERSION="${MINIKUBE_VERSION:-$(derive_minikube_version "$KUBERNETES_VERSION")}"
CNI_PLUGIN_VERSION="${CNI_PLUGIN_VERSION:-v1.7.1}"
CRI_DOCKERD_VERSION="${CRI_DOCKERD_VERSION:-v0.3.21}"
CONTAINER_RUNTIME="${CONTAINER_RUNTIME:-docker}"
ARCH_SUFFIX="${ARCH_SUFFIX:-amd64}"
MINIKUBE_MEMORY="${MINIKUBE_MEMORY:-6g}"
MINIKUBE_CPUS="${MINIKUBE_CPUS:-2}"

echo "kubernetes=${KUBERNETES_VERSION} crictl=${CRICTL_VERSION}" \
  "minikube=${MINIKUBE_VERSION} runtime=${CONTAINER_RUNTIME}"

sudo apt update
sudo apt install -y conntrack socat

# minikube. Install the raw binary rather than the .deb: the deb drops it in
# /usr/bin and the none driver wants it in /usr/local/bin, which is why the
# rook copies carry a `sudo mv` afterwards. kubectl-rook-ceph installs the
# binary and needs no such fix-up.
curl -fsSLO "https://storage.googleapis.com/minikube/releases/${MINIKUBE_VERSION}/minikube-linux-${ARCH_SUFFIX}"
sudo install "minikube-linux-${ARCH_SUFFIX}" /usr/local/bin/minikube
rm -f "minikube-linux-${ARCH_SUFFIX}"

# cri-dockerd. The published asset is built for focal but runs on jammy; the
# runner image is ubuntu-22.04.
cri_dockerd_deb="cri-dockerd_${CRI_DOCKERD_VERSION#v}.3-0.ubuntu-focal_${ARCH_SUFFIX}.deb"
# -f matters: without it curl writes the 404 body to the .deb and exits 0.
curl -fsSLO "https://github.com/Mirantis/cri-dockerd/releases/download/${CRI_DOCKERD_VERSION}/${cri_dockerd_deb}"
sudo dpkg -i "$cri_dockerd_deb"
rm -f "$cri_dockerd_deb"

# crictl
crictl_tar="crictl-${CRICTL_VERSION}-linux-${ARCH_SUFFIX}.tar.gz"
curl -fsSLO "https://github.com/kubernetes-sigs/cri-tools/releases/download/${CRICTL_VERSION}/${crictl_tar}"
sudo tar zxvf "$crictl_tar" -C /usr/local/bin
rm -f "$crictl_tar"
sudo sysctl fs.protected_regular=0

# cni plugins
cni_plugin_tar="cni-plugins-linux-${ARCH_SUFFIX}-${CNI_PLUGIN_VERSION}.tgz"
cni_plugin_install_dir="/opt/cni/bin"
curl -fsSLO "https://github.com/containernetworking/plugins/releases/download/${CNI_PLUGIN_VERSION}/${cni_plugin_tar}"
sudo mkdir -p "$cni_plugin_install_dir"
sudo tar -xf "$cni_plugin_tar" -C "$cni_plugin_install_dir"
rm -f "$cni_plugin_tar"

export MINIKUBE_HOME=$HOME CHANGE_MINIKUBE_NONE_USER=true KUBECONFIG=$HOME/.kube/config

# --container-runtime is the one that matters. Without it minikube
# auto-detects containerd on the runner image, warns that containerd with the
# none driver is untested, and then fails at RUNTIME_ENABLE -- while the
# cri-dockerd installed above sits unused. Every rook copy omits it; both the
# kubectl-rook-ceph and odf-cli copies set it, and neither hits the failure.
minikube start \
  --kubernetes-version="$KUBERNETES_VERSION" \
  --driver=none \
  --container-runtime="$CONTAINER_RUNTIME" \
  --memory "$MINIKUBE_MEMORY" \
  --cpus="$MINIKUBE_CPUS" \
  --addons ingress \
  --cni=calico
