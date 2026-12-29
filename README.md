# rook-ci

Shared CI **scripts** for `rook/rook`, `red-hat-storage/rook`,
`rook/kubectl-rook-ceph` and `red-hat-storage/odf-cli`.

> **Prototype.** Paths point at `subhamkrai/test-centralised-ci`.

## What we are doing with this repo

Four repos run broadly the same CI. They stand up a kubernetes cluster on a
GitHub runner, carve a spare disk out of it, deploy Rook and Ceph on top, poke
at it, and collect the logs when it breaks. The code that does all of that is
bash, and today **each repo keeps its own copy of it**, in some cases several
copies across several release branches.

The copies drift. Not in interesting ways -- in the ordinary way, where a fix
lands in one of them and nobody carries it to the other four. Measured across
the four repos as they stand today:

- `install_minikube_with_none_driver` exists in **eight places** and is
  structurally the same function in all eight. Two of them pass
  `--container-runtime=docker`; the other six do not, and **every one of those
  six fails to start a cluster at all**. That single missing flag is the reason
  `release-4.18` through `release-4.20` are at 20 of 21 jobs red.
- `kubectl-rook-ceph`'s log collector is rook's log collector at an older
  revision -- 40 of its 45 distinct lines are verbatim rook's. The five that
  differ dump **every Secret in the namespace in full** into an uploaded
  artifact. Rook fixed that; the copy never heard about it.
- `odf-cli`'s helper copied rook's `use_local_disk` but not the `block_dev` it
  calls, so on every run the disk preparation does nothing and **the step still
  reports green**.
- 23 of the 26 Rook CI scripts are byte-identical between `rook/rook` and
  `red-hat-storage/rook`. They are one file maintained twice.

None of those are hard bugs. They are all the same bug: the same script exists
more than once.

**So: one git repo holds one copy of each of those scripts, and the consumer
repos check it out and run it.**

What that is *not*:

- **Not a move of the workflows.** `.github/workflows/` stays in each repo,
  written the way that repo writes it. Build, test, lint, release -- untouched.
  What moves is the churny stuff underneath: the long shell scripts that get
  edited often and then have to be copied around by hand.
- **Not reusable workflows or a composite action.** There is no `action.yml`
  here. A consumer adds one `actions/checkout` step and one `cp -r`, and every
  existing `run:` line keeps working unchanged.
- **Not a rewrite.** `scripts/rook/github-action-helper.sh` is upstream
  `rook/rook` master byte-for-byte except two hunks, both of which are
  environment flags defaulting to upstream's current behaviour. Upstream is the
  base; the other repos layer on top of it and call into it by function name.
  Nothing here asks `rook/rook` to change.
- **Not automatic.** A consumer pins a 40-char SHA of this repo, so nothing
  here reaches anyone until they bump that pin by hand. See
  [Pinning](#pinning-and-how-a-consumer-picks-up-a-fix).

The payoff, concretely: fix the `--container-runtime` flag once and six broken
branches start provisioning; take rook's collector once and the Secret leak is
closed everywhere; derive the minikube and crictl versions once and the skew
that broke six branches cannot recur.

## Why these files

Every script here was found by reading what the four repos' workflows **and
their composite actions** actually invoke, not by guessing.

### rook/rook vs red-hat-storage/rook

26 shell scripts under `tests/scripts/` are reachable from CI. Comparing
upstream `master` against downstream `release-5.1`:

| | count |
|---|---|
| byte-identical in both | 23 |
| differ by 3 lines | 1 (`github-action-helper.sh`) |
| differ by formatting + 1 case | 1 (`validate_modified_files.sh`) |
| downstream only | 1 (`build-release-downstream.sh`) |

So 23 of 26 need no reconciliation at all -- they are already the same file
maintained twice.

`github-action-helper.sh` is the one that matters: 1452 lines upstream, 1451
downstream, three lines apart. Those three are now environment flags, so one
file serves both:

| flag | default | downstream sets |
|---|---|---|
| `DEPLOY_NETWORK_POLICY` | `true` | `false` -- no `networkpolicy.yaml` downstream |
| `REQUIRE_CLIENTPROFILE` | `true` | `false` -- tolerate a missing clientprofile |

The defaults are upstream's current behaviour, so upstream passes nothing.

`validate_modified_files.sh` looks like a 36-line difference but almost all of
it is downstream having run `shfmt` and upstream not. The only real change is
a `gen-csv)` case and its `CSV_ERR` message. We take **downstream's** copy:
the extra case is inert upstream, because upstream never passes `gen-csv`. No
flag needed.

`build-release-downstream.sh` is 20 lines and exists only downstream. It ships
here too; upstream simply never calls it.

### kubectl-rook-ceph vs odf-cli

These two are a separate family and are **not** merged into rook's helper --
rook's `github-action-helper.sh` and kubectl-rook-ceph's share only a handful
of function names and the bodies have drifted.

But the two of them are close to each other. odf-cli's helper is a trimmed
fork of kubectl-rook-ceph's: 10 of its 11 functions share a name, and 6 of
those 10 are byte-identical already.

| function | status |
|---|---|
| `apply_yaml`, `apply_yaml_from_url`, `create_extra_disk`, `find_extra_block_dev`, `wait_for_ceph_cluster_to_be_ready_state`, `wait_for_operator_pod_to_be_ready_state` | identical |
| `use_local_disk` | odf has one extra `parted ... mklabel gpt`; rook has it too, so kubectl-rook-ceph is the outlier -- drift |
| `download_and_modify_yaml` | comment lines only -- drift |
| `install_minikube_with_none_driver` | `echo`s and one stray indent -- drift |
| `deploy_rook` | **real difference**: ordering, mon count 1 vs 3, and kubectl-rook-ceph calls `deploy_csi_drivers` where odf-cli inlines an RBD storageclass |

They are kept in separate directories for now, verbatim. Three of the four
differences are drift that should just converge; `deploy_rook` is the one that
needs a decision. Merging them is a follow-up, not part of this move.

## How a consumer uses it

Add one checkout step, change the path. See `examples/README.md`.

```yaml
- uses: actions/checkout@3d3c42e5... # v7.0.1   the repo under test, as today
- uses: actions/checkout@3d3c42e5... # v7.0.1   the shared scripts
  with:
    repository: subhamkrai/test-centralised-ci
    ref: <sha>
    path: .ci
    persist-credentials: false
```

One thing to know before wiring this up: `github-action-helper.sh` calls its
siblings by a hardcoded path -- `tests/scripts/create-bluestore-partitions.sh`,
`tests/scripts/localPathPV.sh`, and itself. The multus tests likewise read
`tests/scripts/multus/stretch.yaml`. So the shared copy has to land **at**
`tests/scripts/`, not beside it:

```yaml
- run: cp -r .ci/scripts/rook/. tests/scripts/
```

With that one line, every existing `run:` in the consumer's workflows and
composite actions keeps working unchanged, and the scripts debug exactly as
they do today. Changing the hardcoded paths instead would mean a patch to
upstream rook, which is a bigger conversation.

## What is here

34 files: 30 shell scripts and the 4 YAML manifests the multus tests read.
Of the 29 files under `scripts/rook/`, **27 are byte-identical to their
upstream source** and 2 carry the documented deltas. Where a file had an
Apache-2.0 header it is preserved verbatim; 22 of these scripts never had one
upstream, so `NOTICE` carries their attribution instead.

#### `scripts/common/` — shared by all four repos

| file | what it does |
|---|---|
| `setup-minikube.sh` | Installs cri-dockerd, crictl, the cni plugins and minikube, then starts a `--driver=none` cluster. Takes one argument, the Kubernetes version, and **derives** the crictl and minikube versions from it. The single copy that replaces eight. |
| `collect-logs.sh` | On failure, dumps the operator and cluster namespaces -- pods, describes, events, `ceph status`, CSI logs, pvc/sc -- into `$LOG_DIR` for artifact upload. Summarises non-keyring Secrets to name/type/key-length instead of printing them. Rook's file, verbatim. |

#### `scripts/rook/` — `rook/rook` + `red-hat-storage/rook`

| file | what it does |
|---|---|
| `github-action-helper.sh` | 1462 lines, 78 functions, the one that matters. Every CI step for rook: build the image, prepare disks, start kind/minikube/microshift, deploy the operator and a CephCluster, run the object/filesystem/mirroring/stretch tests, tear down. Dispatches by function name. Upstream master verbatim + the two env flags. |
| `validate_cluster.sh` | Waits for a deployed cluster to go healthy and asserts the daemons named by `DAEMON_TO_VALIDATE` (default `all`) are up -- mon, mgr, osd, mds, rgw. The "did the cluster actually come up" gate. |
| `validate_modified_files.sh` | Runs a code generator (`codegen`, `modcheck`, `crds`, `gen-csv`, `docs`…) and fails if `git status --porcelain` is dirty afterwards -- i.e. someone edited a generated file by hand. |
| `create-bluestore-partitions.sh` | Carves a raw block device into the partitions a BlueStore OSD wants (data, metadata, wal), 2048M each, for the OSD-on-partition tests. |
| `localPathPV.sh` | Creates a `local` PersistentVolume backed by a given scratch device, so a PVC-based CephCluster has something to bind. |
| `blockDevicePV.sh` | Same idea, `volumeMode: Block`: wraps a whole device path in one PV for use as an extra OSD. |
| `auto-grow-storage.sh` | The OSD auto-expansion test: reads current OSD size, computes the grown size, patches the CephCluster, and checks the OSDs actually resized. |
| `csiaddons.sh` | Installs the csi-addons controller and CRDs at `CSIADDONS_VERSION`, for the reclaimspace/network-fence tests. The one script here whose version pin is an override, because it legitimately differs per release. |
| `deploy-validate-vault.sh` | Stands up HashiCorp Vault on the runner, configures a KV engine and policy, and validates Rook's KMS integration against it. |
| `generate-tls-config.sh` | Writes an openssl request config and generates a self-signed cert/key for a given service, namespace and IP -- used by the RGW-over-TLS and admission-controller tests. |
| `create-dev-cluster.sh` | Developer convenience, not CI: brings up a full minikube + Rook + Ceph dev environment locally in one command. Carried because it lives in `tests/scripts/` and is maintained alongside the rest. |
| `build-release.sh` | `make build.all`, checks go modules are tidy, and pushes the release images. Upstream's release build. |
| `build-release-downstream.sh` | Downstream's equivalent: builds one image and pushes it to `quay.io/ocs-dev/rook-ceph:v<branch>-<sha>`. Exists only in `red-hat-storage/rook`. |
| `sync-csi-operator.sh` | Regenerates `deploy/examples/csi-operator.yaml` from a ceph-csi-operator release, using a sibling checkout and `yq` v4. |
| `gen_release_notes.sh` | Generates release notes from the commits between `FROM_BRANCH` and `TO_TAG`, via the GitHub API. |
| `check-markdown-links-internal.sh` | Runs `markdown-link-check` over the docs. Intended to be called **from inside** the markdown-lint-check container, not on the runner. |

#### `scripts/rook/multus/` — the multus (secondary-network) suite

| file | what it does |
|---|---|
| `setup-multus.sh` | Installs the multus-cni daemonset and whereabouts IPAM on the kind cluster and waits for the rollouts. Prerequisite for every test below. |
| `test-110-cli.sh` | Runs `rook multus validation run` in a plain namespace -- the baseline check that the CLI validates a working network. |
| `test-200-stretch-label-nodes.sh` | Labels the kind nodes into zones (`arbiter`, `dc1`, `dc2`) for the stretch-cluster cases. |
| `test-200-stretch-taint-nodes.sh` | Taints the storage nodes `NoSchedule`, so the tests prove the validation pods tolerate it. |
| `test-210-stretch-overlap.sh` | Stretch validation where the public and cluster networks share an interface -- the overlapping case. |
| `test-211-stretch-cleanup.sh` | Runs `rook multus validation cleanup` and asserts nothing is left behind in the namespace. |
| `test-220-stretch-pub-and-cluster.sh` | Stretch validation with separate public **and** cluster networks. |
| `test-230-stretch-pub-only.sh` | Stretch validation with a public network only. |
| `test-240-stretch-cluster-only.sh` | Stretch validation with a cluster network only. |
| `stretch.yaml`, `host-cfg-ds.yaml`, `rook-ceph-public-cluster-nads.yaml`, `default-public-cluster-nads.yaml` | The NetworkAttachmentDefinitions and host-config daemonset the tests above apply. Read by path, which is why they ship here too. |

#### `scripts/kubectl-rook-ceph/` and `scripts/odf-cli/`

| file | what it does |
|---|---|
| `kubectl-rook-ceph/github-action-helper.sh` | 606 lines, 25 functions. Deploys Rook as a *dependency* and then builds the fixtures the plugin's own subcommands are tested against -- stale subvolumes, consumer contexts, rados namespaces, cephx credentials, RBD clones. Calls rook's helper for `use_local_disk`; delegates minikube to `common/setup-minikube.sh`. |
| `odf-cli/github-action-helper.sh` | 215 lines, 8 functions. The same shape, trimmed: deploy Rook, wait for the operator and cluster to be ready, apply an RBD storageclass. Same two calls into the shared files. |
| `odf-cli/download-odf-nightly.sh` | Downloads the odf CLI nightly build for the runner's OS and arch. Byte-identical on all five odf-cli branches that have it. |

#### `.github/workflows/` — this repo's own linting only

| file | what it does |
|---|---|
| `shellcheck.yaml` | shellcheck pinned to v0.10.0, the version rook pins, `--severity=warning` over every tracked `*.sh`. |
| `codespell.yaml` | codespell + misspell, using rook's ignore list. |
| `actionlint.yaml` | actionlint, plus a guard job that fails if any action in this repo is referenced by anything other than a 40-char SHA. |
| `commitlint.yml` | Conventional Commits on PR titles and commits. |

## Branch coverage

The target is upstream back to `release-1.19`, downstream back to
`release-4.14`, and odf-cli back to `release-4.15`. Here is what is actually
on those branches today, measured rather than assumed.

### What each consumer branch pins today

Read from each branch at HEAD: Go from `go.mod`, Ceph from the canary matrix,
Kubernetes and the provisioner from whatever that branch's workflows actually
invoke.

| ref | Go | Kubernetes | Ceph | cluster provisioner | runner |
|---|---|---|---|---|---|
| **rook/rook** |
| `master` | 1.26.4 | v1.37.0 | v19, v20 | kind v0.32.0 | ubuntu-22.04 |
| `release-1.21` | 1.26.7 | v1.37.0 | v19, v20 | kind v0.32.0 | ubuntu-22.04 |
| `release-1.20` | 1.26.4 | v1.37.0 | v20 | kind v0.32.0 | ubuntu-22.04 |
| `release-1.19` | 1.25.0 | v1.35.5 | v19, v20 | `setup-minikube@latest` | ubuntu-22.04 |
| **red-hat-storage/rook** |
| `release-5.1` | 1.26.9 | v1.37.0 | v19, v20 | kind v0.32.0 | ubuntu-22.04 |
| `release-5.0` | 1.26.9 | v1.36.1 | v20 | kind v0.32.0 | ubuntu-22.04 |
| `release-4.22` | 1.25.14 | v1.35.0 | v20 | `setup-minikube@latest` | ubuntu-22.04 |
| `release-4.21` | 1.24.13 | v1.35.0 | v19 | minikube v1.37.0 / crictl v1.34.0 | ubuntu-22.04 |
| `release-4.20` | 1.24.13 | v1.34.0 | v19 | minikube v1.36.0 / crictl v1.33.0 | ubuntu-22.04 |
| `release-4.19` | 1.23.0 | v1.34.0 | v19 | minikube v1.34.0 / crictl v1.32.0 | ubuntu-22.04 |
| `release-4.18` | 1.23.0 | v1.34.0 | v18 | minikube v1.34.0 / crictl v1.31.1 | ubuntu-22.04 |
| `release-4.17` | 1.22.0 | v1.31.0 | v18 | `setup-minikube@latest` | ubuntu-22.04 |
| `release-4.16` | 1.21 | v1.29.2 | v18 | `setup-minikube@latest` | ubuntu-22.04 |
| `release-4.15` | 1.20 | v1.29.0 | v18 | minikube v1.31.2 / crictl v1.28.0 | ubuntu-22.04 |
| `release-4.14` | 1.20 | v1.27.3 | v18 | minikube v1.29.0 / crictl v1.26.0 | ubuntu-22.04 |
| **rook/kubectl-rook-ceph** |
| `master` | 1.27.0 | v1.32.13 | v21 † | minikube v1.35.0 / crictl v1.31.1 | ubuntu-22.04 |
| **red-hat-storage/odf-cli** |
| `main` | 1.26.9 | v1.32.13 | v21 † | minikube v1.35.0 / crictl v1.31.1 | ubuntu-latest |
| `release-5.1` | 1.26.9 | v1.32.13 | v21 † | minikube v1.35.0 / crictl v1.31.1 | ubuntu-latest |
| `release-5.0` | 1.26.9 | v1.32.13 | v21 † | minikube v1.35.0 / crictl v1.31.1 | ubuntu-latest |
| `release-4.22` | 1.25.13 | v1.35.0 | v21 † | `setup-minikube@latest`, minikube 1.37.0 | ubuntu-latest |
| `release-4.21` | — | — | — | no helper; 15 runs ever | — |
| `release-4.15` – `release-4.20` | — | — | — | **no workflow runs, ever** | — |

† kubectl-rook-ceph and odf-cli do not pin a Ceph version. They `curl`
`deploy/examples/cluster-test.yaml` from **`rook/rook` master** at job time, so
they inherit whatever that file says -- `quay.io/ceph/ceph:v21` today. Every
one of their branches, including `release-5.0`, tracks upstream master's Ceph.
A Ceph bump in `rook/rook` changes what their release branches test, with no
commit in their repo.

Three things fall out of that table:

1. **All six branches that pin a minikube pin one that cannot start the
   Kubernetes version in the same row.** That is the next section.
2. **Kubernetes is the only input that actually varies between the minikube
   branches.** Go, Ceph and the runner are per-branch facts the branch already
   owns; crictl and minikube are not -- they are functions of the Kubernetes
   version, and pinning them separately is what let them go stale. So
   `setup-minikube.sh` takes the Kubernetes version and **derives the other
   two**.
3. **Three provisioners are in play** -- kind, the `medyagh/setup-minikube`
   marketplace action, and hand-rolled minikube `--driver=none`. Only the third
   is a script, and only the third is shared here. See
   [below](#why-minikube-kind-and-microshift-are-still-three-things).

Not in the table, because they are not per-branch: `yq` 3.4.1 and
`kubectl-check-ownerreferences` v0.2.0 are identical on all 15 rook refs, and
`CSIADDONS_VERSION` has **7 distinct values** across them -- the one pin in the
shared scripts that had to become an override.

### Every downstream canary is red, but for two different reasons

Latest canary run per branch, counting failed jobs:

| ref | failed | first failing step | cause |
|---|---|---|---|
| u/s master | 0/23 | — | healthy |
| u/s release-1.21 | 2/22 | canary, pvc-db | flake |
| u/s release-1.20 | 1/22 | multi-cluster-mirroring | flake |
| u/s release-1.19 | 3/22 | setup cluster resources | script |
| d/s release-5.1 | 1/23 | microshift | flake |
| d/s release-5.0 | 1/22 | test osd removal jobs | flake |
| d/s release-4.22 | 3/22 | deploy second cluster rook | flake |
| d/s release-4.21 | 4/21 | deploy second cluster rook | mixed |
| d/s release-4.20 | **20/21** | setup cluster resources | **script** |
| d/s release-4.19 | **20/21** | setup cluster resources | **script** |
| d/s release-4.18 | **20/21** | setup cluster resources | **script** |
| d/s release-4.17 | **20/21** | use local disk | **script** |
| d/s release-4.16 | **20/21** | use local disk | **script** |
| d/s release-4.15 | **19/20** | setup cluster resources | **script** |
| d/s release-4.14 | **20/20** | setup cluster resources (18 jobs), Set up job (2 jobs) | **script + workflow** |

### The minikube failure, and why it is the best argument for this repo

**`install_minikube_with_none_driver` exists in eight places across the four
repos** -- six rook branches (`release-4.14`, `release-4.15`,
`release-4.18` – `release-4.21`), plus `kubectl-rook-ceph` and `odf-cli`,
which each carry their own in `tests/github-action-helper.sh` (odf-cli's is
the same copy on `main`, `release-5.1` and `release-5.0`). All of them are
structurally identical: same steps, same order, same tools. They differ in the
version numbers at the top, and in one flag that decides whether the job works
at all.

The rook copies are wrong in three ways at once. First, the kubernetes
version each branch asks for moved and its pins did not:

| branch | k8s asks | minikube pin | that minikube supports | crictl pin | canary |
|---|---|---|---|---|---|
| release-4.14 | v1.27.3 | v1.29.0 | v1.16.0 .. v1.26.1 | v1.26.0 | 20/20 fail |
| release-4.15 | v1.29.0 | v1.31.2 | v1.16.0 .. ~v1.27 | v1.28.0 | 19/20 fail |
| release-4.18 | v1.34.0 | v1.34.0 | v1.20.0 .. v1.31.0 | v1.31.1 | 20/21 fail |
| release-4.19 | v1.34.0 | v1.34.0 | v1.20.0 .. v1.31.0 | v1.32.0 | 20/21 fail |
| release-4.20 | v1.34.0 | v1.36.0 | v1.20.0 .. v1.33.1 | v1.33.0 | 20/21 fail |
| release-4.21 | v1.35.0 | v1.37.0 | v1.28.0 .. v1.34.0 | v1.34.0 | 4/21 fail |

Not one of them installs a minikube that supports the kubernetes version it
then asks that minikube to start, and not one installs a matching crictl.
crictl drives the kubelet over the CRI API and tolerates about one minor of
skew.

And third -- the one that actually kills the job. Every rook copy installs
cri-dockerd and then **never tells minikube to use it**. With no
`--container-runtime`, minikube auto-detects containerd on the runner image.
From the release-4.18 log:

```
+ sudo dpkg -i cri-dockerd_0.3.15.3-0.ubuntu-focal_amd64.deb     <- installed
+ minikube start --kubernetes-version=v1.34.0 --driver=none ...  <- not used
! Using the 'containerd' runtime with the 'none' driver is an untested
  configuration!
X Exiting due to RUNTIME_ENABLE: Failed to start container runtime:
  validate service connection: validate CRI v1 runtime API ...
exit code 90
```

`kubectl-rook-ceph` and `odf-cli` both pass `--container-runtime=docker` and
neither hits this. So the fix was already written, in two of the eight copies,
and the six that needed it never got it. That is exactly the failure this
repo exists to prevent.

#### Eight copies become one

`scripts/common/setup-minikube.sh` holds the implementation **once**, for
all four repos. It takes the better half of each copy that existed:

| from | what it contributes |
|---|---|
| kubectl-rook-ceph / odf-cli | `--container-runtime=docker`, the fix the rook copies lack |
| kubectl-rook-ceph | raw-binary install, so the `sudo mv /usr/bin/minikube` hack is not needed |
| rook release-4.21 | the cni-plugin step, which release-4.14 never had |
| new here | crictl and minikube derived instead of pinned |

It lives in `scripts/common/` rather than under any one repo's directory
because provisioning a kubernetes cluster is not rook-specific -- all three
consumers call the same thing with the same single argument
(`v1.32.13` for kubectl-rook-ceph and odf-cli, the matrix version for rook).

Neither version is pinned. Both are derived from the kubernetes version the
caller passes, which is the only input that actually differs between these
branches:

- **crictl** tracks the kubernetes minor, so the skew above cannot recur.
- **minikube** is picked from its declared support window
  (`OldestKubernetesVersion`..`NewestKubernetesVersion` in each release's
  `constants.go`). minikube dropped everything below k8s v1.28 at v1.37.0, so
  two releases cover the whole range these branches use and a good deal
  either side:

  | minikube | supports |
  |---|---|
  | v1.36.0 | k8s v1.20.0 .. v1.33.1 |
  | v1.39.0 | k8s v1.28.0 .. v1.37.0 |

Checked against every branch:

| branch | k8s asks | → minikube | → crictl | in window |
|---|---|---|---|---|
| release-4.14 | v1.27.3 | v1.36.0 | v1.27.0 | yes |
| release-4.15 | v1.29.0 | v1.39.0 | v1.29.0 | yes |
| release-4.18 – 4.20 | v1.34.0 | v1.39.0 | v1.34.0 | yes |
| release-4.21 | v1.35.0 | v1.39.0 | v1.35.0 | yes |

Everything else -- runtime, cni, cri-dockerd, arch, memory, cpus -- is an
environment override for a branch that genuinely needs one.

#### Who keeps an `install_minikube_with_none_driver`, and who does not

| helper | has the function | why |
|---|---|---|
| `scripts/kubectl-rook-ceph/github-action-helper.sh` | yes, as an 11-line delegation | its `cluster-setup` action really calls it (`... install_minikube_with_none_driver v1.32.13`) |
| `scripts/odf-cli/github-action-helper.sh` | yes, as an 11-line delegation | same, same version |
| `scripts/rook/github-action-helper.sh` | **no** | this file tracks upstream master verbatim, and master provisions with kind -- it never calls it |

In kubectl-rook-ceph and odf-cli the delegation replaces a real, invoked
copy: 79 and 76 lines of duplicated logic deleted, plus the four stale pins
each carried at the top of the file. Their call sites change nothing.

It is deliberately **not** added to the rook helper. That file's only
permitted deltas from upstream master are the two environment flags above --
adding a function master does not have forks it for no gain, because the
only way an old branch could reach that function is by adopting master's
whole helper, and it cannot: release-4.18 carries 4 functions master lacks
and is missing 25 of master's.

So an old rook branch calls the script directly, which is a one-line change
at its single call site:

```diff
-        run: tests/scripts/github-action-helper.sh install_minikube_with_none_driver ${{ inputs.kubernetes-version }}
+        run: .ci/scripts/common/setup-minikube.sh ${{ inputs.kubernetes-version }}
```

That is the whole adoption cost for those branches -- they do not take the
shared helper at all yet, just this one script.

#### Why minikube, kind and microshift are still three things

Three provisioners are in play, and they do have the same goal -- give the
test a kubernetes cluster:

| | how it is invoked | where it lives |
|---|---|---|
| minikube | `install_minikube_with_none_driver <ver>` | a script, now shared |
| kind | `helm/kind-action` | a **GitHub Action**, not a script |
| microshift | `start_microshift` | a function, starts a docker container |

They are not merged behind one `setup-cluster.sh`, and that is deliberate.
kind is not a script at all -- it is a pinned marketplace action with
`node_image`, `config` and `wait` inputs, so a script wrapper could not
invoke it without reimplementing it. And the steps *around* each differ:
kind needs `prepare_kind_node` and `add_host_routes_to_cluster`, microshift
needs iSCSI disks created first and loads kernel modules. A dispatcher taking
`PROVIDER=minikube|kind|microshift` would not remove any of that; the caller
would still have to know which one it is using, and we would have added a
layer that hides nothing.

The duplication worth removing was the eight near-identical copies of **one**
provisioner, and that is removed. If kind ever grows a script-shaped setup,
the same treatment applies to it.

### Why kubectl-rook-ceph and odf-cli still have their own helper

The short answer: most of their helper is genuinely theirs, but the parts
that are not were **stale copies of rook's**, and those are now shared.

Measured by function name, the overlap looks tiny -- before this change rook
had 78 functions, kubectl-rook-ceph 29, odf-cli 11, and only 4 and 3 names
were common. But the
names understate it. Every shared-name function turns out to be *rook's code
at an earlier point in its life*:

| function | what the comparison shows |
|---|---|
| `use_local_disk` | rook and odf-cli are **byte-identical**, comments and all. kubectl-rook-ceph is the same file minus one line -- `sudo parted -s "$(block_dev)" mklabel gpt` -- that it never picked up |
| `create_extra_disk` | same intent, same tool (`targetcli-fb` + fileio + `iscsiadm`), even the same IQNs. rook's is a strict evolution: a `count` argument, idempotent re-invocation, multi-LUN. kubectl-rook-ceph's is the ancestor |
| `find_extra_block_dev` | kubectl-rook-ceph has the original standalone lsblk parser; rook has since split it into `find_extra_block_devs` (plural) and kept a one-line wrapper |
| `block_dev` | genuinely different contracts -- rook resolves through `block_dev_basename` into `DEFAULT_BLOCK_DEV`, kubectl-rook-ceph reads a `$BLOCK` variable |

The other 25 kubectl-rook-ceph functions are not rook's and should not be:
`create_stale_subvolume`, `create_consumer_context`, `deploy_rados_namespace`,
`get_ceph_credentials`, `wait_for_rbd_pvc_clone_to_be_bound` and the rest are
fixtures for testing **the plugin's own subcommands**. kubectl-rook-ceph
deploys rook as a dependency; rook deploys rook as the thing under test.
Those are different jobs and the code should stay different.

So there is a real shared layer -- prepare a runner's disks, start a cluster,
collect the logs -- and a real per-repo layer above it.

#### How they share it: they call rook's helper, they do not absorb it

rook/rook needs no change, and the other two inherit nothing.
`scripts/rook/github-action-helper.sh` is carried here verbatim and ends in a
dispatcher:

```bash
FUNCTION="$1"; shift; $FUNCTION "$@"
```

so **every function in it is already callable by name**. kubectl-rook-ceph
and odf-cli copy that file in beside their own as
`rook-github-action-helper.sh` and call exactly the two things they need.

Two, measured -- not seventy-eight:

| what they need | from where | how |
|---|---|---|
| `use_local_disk` | their workflow | `tests/rook-github-action-helper.sh use_local_disk` |
| `block_dev_basename` | inside their helper, to seed `BLOCK` | `: "${BLOCK:=$("${BASH_SOURCE%/*}/rook-github-action-helper.sh" block_dev_basename)}"` |

That is the whole coupling. The value comes back cleanly because rook's
helper writes its `set -x` trace and its discovery debug to stderr and only
the result to stdout, and -- unlike the other two -- it prints nothing after
the dispatcher returns.

An earlier draft of this had them `source` rook's helper instead. That works,
and the `:` argument needed to stop its dispatcher firing mid-source is a
genuinely neat trick, but it was the wrong call: to reach two functions they
would have absorbed all ~78, plus rook's `set -xeEo pipefail` and a
`REPO_DIR` computed for rook's directory layout, and any future name
collision would silently shadow. Calling the two by name costs one extra
process and keeps the dependency visible in the diff.

What this removed from the two helpers: `create_extra_disk`,
`find_extra_block_dev`, `block_dev` and `use_local_disk`, the four names that
were duplicated. kubectl-rook-ceph's helper goes 728 -> 606 lines, odf-cli's
330 -> 215.

Verified by laying the files out as the copy step would: the subprocess call
seeds `BLOCK=[sdb]` from the base, kubectl-rook-ceph's own 24 functions still
dispatch from its own file, and `use_local_disk` now runs rook's body --
**including the `sudo parted -s "$(block_dev)" mklabel gpt` line that
kubectl-rook-ceph's copy was missing.** The drift closes by itself.

One consequence: `use_local_disk` moves to a different script name at the
call site, so each of those two repos needs a one-line workflow edit. They
are single-branch, so that is two lines in total.

#### odf-cli calls `block_dev` without defining it

`tests/github-action-helper.sh` on `main` calls `block_dev` four times and
never defines it -- it copied rook's `use_local_disk` but not the function
that `use_local_disk` depends on. From the most recent run, which GitHub
reports as **green**:

```
tests/github-action-helper.sh: line 174: block_dev: command not found
+ BLOCK_DATA_PART=1
tests/github-action-helper.sh: line 184: block_dev: command not found
+ sudo sgdisk --zap-all -- ''
tests/github-action-helper.sh: line 185: block_dev: command not found
tests/github-action-helper.sh: line 186: block_dev: command not found
```

So `use_local_disk` zaps `''`, `dd`s to `''` and runs `parted -s '' mklabel
gpt`. The disk preparation does nothing at all, and the step still passes,
because a failed command substitution inside an assignment does not trip
`set -e`. `go-test.yaml:56` calls it on every run.

This is the copy-paste failure mode in its purest form, and sharing one file
is what prevents it.

Worth noting while in there: the same run shows
`egrep -v $'(sda\nsda|loop|nbd)'` → `grep: Unmatched ( or \(`, because
`grep boot | awk '{print $2}'` returns `sda` twice (for `/boot` and
`/boot/efi`) and the newline breaks the alternation. The device is then
reported as missing and an iSCSI disk is created even though `sdb` was free.
rook's copy has the same unquoted `$boot_dev` and masks it with `|| true`.
Deduplicating that line is a one-word fix that belongs in the extracted file.

### The log collectors were the same script, and the copy was leaking secrets

`scripts/common/collect-logs.sh` is rook's, now shared. kubectl-rook-ceph's
64-line copy is deleted: **40 of its 45 distinct lines appeared verbatim in
rook's**, including the comments. It is rook's collector at an earlier
revision.

The five lines that differ matter. kubectl-rook-ceph dumps **every Secret in
both namespaces in full**:

```bash
for secret in $(kubectl -n "$NAMESPACE" get secrets -o jsonpath='...'); do
    kubectl -n "$NAMESPACE" get -o yaml secret "$secret" > .../secret-describe--"$secret".txt
done
```

`LOG_DIR` defaults to `test`, and the collect-logs action uploads `path: test`
as a workflow artifact. So every Secret in `rook-ceph` -- including anything a
test created -- is published on each canary run.

Rook replaced exactly that block with `collects_secret_content` /
`SECRET_SUMMARY_TEMPLATE` / `format_secret_summary`: mon, mgr and mds keyrings
are still dumped in full because a cephx failure is unreadable without them,
and every other Secret is reduced to a name, type, and the byte length of
each key. Taking rook's file hands kubectl-rook-ceph that fix, plus `pvc` and
`sc` collection it did not have.

It is a drop-in. The env contract is identical -- `CLUSTER_NAMESPACE`,
`OPERATOR_NAMESPACE`, `LOG_DIR` -- plus `ADDITIONAL_NAMESPACE`, which defaults
to empty and is inert.

odf-cli has no collector script at all: its `collect-logs` action inlines
`kubectl` with `openshift-storage` hardcoded and never uploads an artifact.
It can adopt the same file by setting `CLUSTER_NAMESPACE=openshift-storage`.

### What the rest of the scripts look like

Every script was checked for the same failure mode -- a hardcoded version
that has to be bumped by hand in N places. Most do not have one. Of the four
that did, only one is a real problem, and the test was whether the value
actually differs between branches:

| pin | branches checked | verdict |
|---|---|---|
| `csiaddons.sh` `CSIADDONS_VERSION` | **7 distinct values**: u/s 1.19/1.20 v0.14.0, 1.21/master v0.15.1; d/s 4.16 v0.8.0, 4.18 v0.11.0, 4.20 v0.13.0, 4.22/5.0 v0.14.0, 5.1 v0.15.1 | **made an override** -- otherwise one copy cannot serve all of them |
| `yq` 3.4.1 | identical on all 10 refs | left alone |
| `kubectl-check-ownerreferences` v0.2.0 | identical on all 10 refs | left alone |
| `start_microshift` minc image | only exists on master / 5.1, no drift yet | left alone |

The last three are left verbatim on purpose. Parameterising a value that is
the same everywhere buys nothing and forks this copy from upstream for no
reason; the moment one of them does start to differ, it gets the csiaddons
treatment.

### Where centralising scripts does *not* help

Only one branch is blocked at the workflow layer. Counting every
`.github/**/*.yml` in each branch:

| ref | action refs | sha-pinned | mutable (`@main`/`@latest`) | `artifact@v3` (hard-blocked) | `checkout@v3` |
|---|---|---|---|---|---|
| all u/s; d/s 4.18 – 5.1 | 130–222 | nearly all | 0–4 | 0 | 0 |
| d/s release-4.17 | 132 | **0** | 11 | 0 | 0 |
| d/s release-4.16 | 132 | **0** | ~3 | 0 | 0 |
| d/s release-4.15 | 121 | **0** | 7 | 1 | 0 |
| d/s release-4.14 | 129 | **0** | 8 | **27** | **63** |

GitHub hard-fails a job that references `actions/upload-artifact@v3` before
any script runs:

```
##[error]This request has been automatically failed because it uses a
deprecated version of `actions/upload-artifact: v3`.
```

On `release-4.14` that takes out 2 of 20 canary jobs. The other 18, and all
of 4.15, 4.16 and 4.17, fail **at the script layer** -- `setup cluster
resources` and `use local disk` -- which is the layer this repo addresses.

So the shared scripts can reach **release-4.15 through release-4.21**: seven
branches. `release-4.14` needs its `upload-artifact@v3` and `checkout@v3`
references bumped first, and that is a two-job fix, not a blocker for the
rest.

Separately, and regardless of this repo: **4.14 – 4.17 have zero SHA-pinned
actions** and run `medyagh/setup-minikube@latest`,
`docker/setup-qemu-action@master` and `jlumbroso/free-disk-space@main` --
third-party actions on mutable refs, inside the downstream repo. Worth fixing
on its own merits.

### Can one shared helper serve every branch?

Not yet, and the numbers say why. Across the 15 rook refs in scope:

- the union of function names in `github-action-helper.sh` is **81**; master
  has 73
- **51 functions are byte-identical everywhere they appear** -- these can move
  today with zero reconciliation
- **30 have more than one body**: `deploy_cluster` has 7 variants,
  `deploy_first_rook_cluster` and `write_object_read_from_replica_cluster` 6
  each, `build_rook` 5

and the branches use three different cluster provisioners:

| refs | provisioner |
|---|---|
| u/s 1.20, 1.21, master; d/s 5.0, 5.1 | `helm/kind-action` |
| u/s 1.19; d/s 4.16, 4.17, 4.22 | `medyagh/setup-minikube` |
| d/s 4.14, 4.15, 4.18–4.21 | hand-rolled minikube `--driver=none` |

So "one file for everything" is not the next step. The 51 identical functions
are, and the per-function split above is the worklist for the other 30.

### odf-cli

Coverage below `release-4.22` is moot -- there is no CI there to centralise:

| branch | helper | nightly script | workflow runs ever |
|---|---|---|---|
| main, 5.1 | yes | yes | active |
| release-5.0 | yes (42 lines from main) | yes | active |
| release-4.22 | yes (126 lines from main) | yes | active |
| release-4.21 | no | yes | 15 |
| release-4.15 – 4.20 | no | no | **0** |

`release-4.15` has no `.github` directory at all. The useful finding is that
`download-odf-nightly.sh` is **byte-identical on all five branches that have
it** -- a free deduplication.

### kubectl-rook-ceph

Single branch (`master`), CI green. Already covered.

## What is deliberately left out

- **`build/csv/csv-gen.sh` is not here, on purpose.** This is the `csv.sh` you
  spotted downstream. Three reasons it is a bad fit. It is not a CI script:
  the workflow runs `make gen-csv`, which goes through `images/ceph/Makefile`
  to reach it, so no workflow ever names it. It is wired to its location --
  it does `source ../../build/common.sh` and reaches `../../deploy/examples/`,
  so moving it breaks every path. And it pins seven CSI image versions and an
  operator-sdk version that are *supposed* to differ per release branch, which
  is the opposite of shareable. Same for `build/crds/validate-csv-crd-list.sh`.
  What CI does call is `validate_modified_files.sh gen-csv`, and that one is
  here.
- **`build/release/validate-tag.sh` is not here.** It is identical in both and
  CI does call it, but it lives at `build/release/`, so it would need a second
  copy step to a second destination. Easy to add if you want it -- say the
  word.
- **`deploy/examples/create-external-cluster-resources*.py` is not here.** The
  canary actions call it, but it is shipped product tooling, not CI.
- **Old release branches are not migrated.** Upstream release-1.18 differs
  from master by 903 lines, downstream release-4.14 by 1113. Those branches
  would pin their own frozen version, which is the same thing as keeping their
  own copy with an extra repo in the way. No payoff.
- **No upstream refactor of rook's helper.** An earlier draft proposed
  extracting `use_local_disk`, `create_extra_disk`, `find_extra_block_dev` and
  `block_dev` into a sourceable file in `rook/rook`. That is dropped. rook's
  helper is the base and stays byte-identical to upstream master bar the two
  env flags; the other two repos reach those functions by **calling** the
  dispatcher, which needs no change upstream at all. See
  [How they share it](#how-they-share-it-they-call-rooks-helper-they-do-not-absorb-it).

## Note for kubectl-rook-ceph and odf-cli maintainers

Their `upterm_debug` runs `owenthereal/action-upterm` v1.14.0 with
`limit-access-to-actor: false`, which lets anyone SSH to the runner while a
debug session is live. Rook pins v2.8.1 and restricts access to the triggering
actor. Worth fixing in those repos whether or not they adopt this one.

## Pinning, and how a consumer picks up a fix

A consumer pins the 40-char SHA of this repo, so nothing here changes what
they run until they say so:

```yaml
- uses: actions/checkout@3d3c42e5... # v7.0.1
  with:
    repository: subhamkrai/test-centralised-ci
    ref: aaaaaaa...        # 40-char sha
    path: .ci
```

**Bumping that pin is manual, on purpose, for now.** When a fix lands here it
does not reach anyone until someone edits that `ref:` in each consumer.

Be aware of the quiet failure mode: a fix can be merged here and feel done
while every consumer still runs the old script. Check the pins when you fix
something that matters.

No bot will do this for us as things stand. Dependabot, which rook already
runs, only reads `uses:` lines, and our pin is a `ref:` input to
`actions/checkout`. Renovate could with a custom rule, but rook does not use
Renovate.

If manual bumps start getting forgotten, the upgrade path is to make this repo
a **git submodule** at `.ci/` in each consumer. A submodule pointer is a
commit sha, so Dependabot's `gitsubmodule` ecosystem opens the bump PRs
automatically. It needs no change to this repo at all -- only
`submodules: true` on the consumer's existing checkout step. The cost is that
a plain `git clone` leaves `.ci/` empty until `git submodule update --init`,
which confuses contributors who have not met submodules.

Every action used by this repo's own linting is SHA-pinned; the `sha-pins`
job in `actionlint.yaml` fails if one is not.

`main` still needs branch protection and `v*` tag protection before any real
consumer points at this. `CODEOWNERS` does nothing until then.
