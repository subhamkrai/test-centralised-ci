# Consumer snippets

Workflows stay in each repo. Only the scripts move here.

## You edit a consumer branch once

That is the whole design goal, so it is worth being explicit about what the
one-time edit is and what it is *not*.

**Once, per branch:** add two steps -- a checkout of this repo, and a copy of
the scripts into the directory the branch already calls. Two steps, one place,
never touched again.

**After that, forever:** every script change here reaches the branch by
bumping one string -- the `ref:` sha. No workflow edit, no `run:` line edit,
no new inputs. A fix to the minikube setup, a new helper function, a changed
flag: all of it arrives through that one pin.

The reason this works is that the copy lands **at** the path the branch
already uses (`tests/scripts/` for rook, `tests/` for kubectl-rook-ceph), so
every existing `run:` line keeps working verbatim. Nothing in the branch
learns a new path. If instead each script were called from a new location,
you would be editing every call site in every branch -- which is the thing to
avoid.

For kubectl-rook-ceph and odf-cli, rook's helper is copied in beside their
own under a distinct name. They do not source it -- they call the two
functions they need from it by name:

```yaml
- run: |
    cp .ci/scripts/rook/github-action-helper.sh tests/rook-github-action-helper.sh
    cp .ci/scripts/common/*.sh                  tests/
    cp .ci/scripts/kubectl-rook-ceph/*.sh       tests/
```

and one workflow line changes, because `use_local_disk` now comes from the
base:

```diff
-        run: tests/github-action-helper.sh use_local_disk
+        run: tests/rook-github-action-helper.sh use_local_disk
```

rook's own branches need neither: their helper *is* the base. A branch that
only wants the minikube fix calls the script where it is checked out and
copies nothing.

## rook/rook, master

```diff
       - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
         with:
           fetch-depth: 0
+
+      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
+        with:
+          repository: subhamkrai/test-centralised-ci
+          ref: 0000000000000000000000000000000000000000 # v0.1.0
+          path: .ci
+          persist-credentials: false
+
+      - run: cp -r .ci/scripts/rook/. tests/scripts/

       - run: tests/scripts/github-action-helper.sh deploy_cluster
```

The last line is unchanged -- that is the point. Every workflow and every
composite action under `.github/workflows/canary-tests/` keeps calling
`tests/scripts/...` exactly as it does today.

Upstream needs no flags: the defaults in the script are upstream's behaviour.

## red-hat-storage/rook, release-5.1

Same two added steps, plus the two deltas that used to be edits to the file:

```yaml
      - run: tests/scripts/github-action-helper.sh deploy_cluster
        env:
          DEPLOY_NETWORK_POLICY: "false"   # no networkpolicy.yaml downstream
          REQUIRE_CLIENTPROFILE: "false"   # tolerate a missing clientprofile
```

Downstream also keeps `make gen-csv` and `build/csv/csv-gen.sh` exactly where
they are -- see the README for why that one does not move.

## red-hat-storage/rook, release-4.14 - release-4.21 (the minikube branches)

These do not take the shared helper yet -- their function sets are too far
from master's. They take one script, and change one line:

```yaml
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          repository: subhamkrai/test-centralised-ci
          ref: 0000000000000000000000000000000000000000 # v0.1.0
          path: .ci
          persist-credentials: false
```

```diff
-        run: tests/scripts/github-action-helper.sh install_minikube_with_none_driver ${{ inputs.kubernetes-version }}
+        run: .ci/scripts/common/setup-minikube.sh ${{ inputs.kubernetes-version }}
```

No copy step, because nothing else in the branch calls into it.

## rook/kubectl-rook-ceph, master

Its scripts live at `tests/`, not `tests/scripts/`:

```yaml
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          repository: subhamkrai/test-centralised-ci
          ref: 0000000000000000000000000000000000000000 # v0.1.0
          path: .ci
          persist-credentials: false

      - run: |
          cp .ci/scripts/rook/github-action-helper.sh tests/rook-github-action-helper.sh
          cp .ci/scripts/common/*.sh                  tests/
          cp .ci/scripts/kubectl-rook-ceph/*.sh       tests/
```

`.github/workflows/cluster-setup/action.yaml` and `collect-logs/action.yaml`
then run unchanged. `tests/collect-logs.sh` is now rook's, so the Secret
dump is replaced by the summary.

## red-hat-storage/odf-cli, main

```yaml
      - run: |
          cp .ci/scripts/rook/github-action-helper.sh    tests/rook-github-action-helper.sh
          cp .ci/scripts/common/*.sh                     tests/
          cp .ci/scripts/odf-cli/github-action-helper.sh tests/
          cp .ci/scripts/odf-cli/download-odf-nightly.sh scripts/
```

## Bumping the pin

Manual for now. When a fix lands in the shared repo, edit the `ref:` in each
consumer workflow to the new sha. Nothing picks it up until you do.

```sh
# in the shared repo
git rev-parse HEAD
# then replace the ref: value in each consumer
```

See the README for why no bot does this yet, and the submodule option if that
becomes annoying.
