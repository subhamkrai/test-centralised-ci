# rook-ci

> **Prototype.** Every repository reference in this repo currently points at
> `subhamkrai/test-centralised-ci`. When this moves to its permanent home
> (likely under `rook/`), search and replace that string — it appears in the
> `repository:` of every checkout step, in every example's `uses:` line, and
> as the `CI_REPO` default in `scripts/lint/check-pins.sh` and
> `check-examples.sh`. Relocating also rewrites `uses:` in every consumer
> branch, so prototype against **forks** until the home is decided.

Shared CI for `rook/rook`, `red-hat-storage/rook`, `rook/kubectl-rook-ceph` and
`red-hat-storage/odf-cli` — all branches of each.

**rook-ci is mechanism, not policy.** It holds no opinion about which Go
version, Kubernetes version, Ceph image or linter release a branch should use.
Every one of those is a `required: true` input, supplied by the consumer
branch. Bumping your pin to rook-ci brings new CI *code* and can never silently
change what your branch tests.

## The three rules

**1. No policy defaults.**
An input whose default picks a *version* or a *target* makes a decision on the
consumer's behalf, inherited without consent — unacceptable when two of the
four repos are community-governed and when `release-4.14` must stay frozen. So:

| | Rule | Examples |
|---|---|---|
| **Policy — always `required: true`** | the value picks a version or a target | `go-version-file`, `runner`, `k8s-versions`, `suites`, `ceph-image`, `golangci-version`, `timeout-minutes`, `packages` |
| **Inert — may have a default** | the default means "do nothing extra" | `coverage: false`, `fork-prs: false`, `codespell: false`, `retries: 0`, `go-versions: '[]'`, `go-version: ""` |

The inert carve-out is what keeps the contract extensible. If *everything* were
required, you could never add an input without a lockstep change across 20+
branches. A new feature flag defaulting to off breaks nobody.

There is no `enabled` input anywhere. A repo opts out of a pipeline stage by
not calling its workflow.

**2. Logic lives in `scripts/`, not in YAML.**
The workflows are thin wrappers that check this repo out and call bash. That is
not a style preference: GitHub forbids expressions in `uses:`, so a composite
action referenced *inside* a reusable workflow is stuck on a hardcoded ref and
cannot follow the SHA the caller pinned. Checking out rook-ci at
`inputs.ci-ref` and calling scripts by path is the only way a SHA pin means
anything. It also means every script runs on a laptop.

**3. Test code stays in the consumer repo; orchestration lives here.**
Rook's integration tests are Go code in `rook/rook/tests/`. They stay there.
What moves here is cluster bring-up, invocation, retry, log collection,
artifact upload. `scripts/test/integration.sh` calls `make test-integration
SUITE=<name>` — a stable entrypoint each repo owns — rather than hardcoding
per-repo `go test` lines. If you find yourself copying a Rook test helper into
this repo, stop.

## What a caller looks like

Everything a branch's CI does is visible in that branch:

```yaml
  integration:
    uses: subhamkrai/test-centralised-ci/.github/workflows/integration.yml@<sha> # v0.1.0
    with:
      ci-ref: "<sha>"
      go-version-file: go.mod
      runner: ubuntu-22.04-16core
      k8s-provider: kind
      k8s-versions: '["v1.27.3","v1.28.9"]'
      suites: '["smoke","multus","external-cluster"]'
      ceph-image: quay.io/ceph/ceph:v18.2.4
      timeout-minutes: 120
      retries: 1
```

~30 lines per branch instead of ~12. That cost is duplicated **data**, which
genuinely differs per branch anyway. The duplicated **logic** — the thing this
repo exists to remove — is gone. If the verbosity ever bites, the fix is a
generator that renders these files from a small per-branch values list and
opens PRs; it is not to reintroduce defaults.

See `examples/` for three real callers: an upstream `main`, a frozen downstream
release branch, and a CLI repo.

## Rolling a change out to everything

Without central defaults there is no one-merge lever. Two mechanisms replace it,
and both are better where it counts:

- **Derive instead of configure.** `go-version-file: go.mod` means the Go
  version was never CI config. Renovate bumps `go.mod`; CI follows. Nothing to
  roll out.
- **Bot-driven rollout.** For values that really are CI config
  (`golangci-version`, `k8s-versions`), a Renovate `customManager` with a
  `# renovate: datasource=...` comment opens the same PR everywhere. Rollout
  becomes N reviewed PRs instead of one silent inherit — the right trade when
  the N repos have different owners.

## The two-SHA wart

Each caller writes the rook-ci SHA twice: in `uses:` (which cannot take an
expression) and in `ci-ref:` (which the checkout step needs). If they drift,
the workflow definition and the scripts come from different commits — and it
usually still runs, just behaves oddly.

Two defences: `examples/renovate.json` updates both in one PR, and
`scripts/lint/check-pins.sh` fails CI if they ever disagree. **Run check-pins
in every consumer repo.**

## Security

Four repos execute this code, so write access here is effectively write access
to four repos' CI.

- **No `secrets: inherit`.** `integration.yml` declares no `secrets:` block at
  all. Anything needing credentials goes in a push-triggered release workflow.
- **Never `pull_request_target` with a checkout of PR code.**
- **No self-hosted runners on `pull_request` in a public repo.** For a
  `pull_request` event the workflow definition comes from the PR head, so a
  fork can change `runner:`. Gate self-hosted capacity behind
  `workflow_dispatch` or a maintainer-applied label instead.
- **Values reach bash through the environment**, never interpolated into a
  `run:` line. The scripts re-validate their own arguments (`--k8s` must match
  `v1.2.3`, `--suite` must match `[a-z0-9-]+`). Validation lives next to the
  use, not in a separate schema.
- Protect `main`, protect tags, require CODEOWNERS review.

## Pinning

Single branch `main`, plus semver tags for human reference. Consumers pin the
**40-character SHA**, with the tag in a trailing comment:

```yaml
uses: subhamkrai/test-centralised-ci/.github/workflows/lint.yml@3f7a9c2... # v1.4.0
```

Contract: inputs may be **added as inert-optional**, never removed, never
repurposed, and never promoted to `required` without a major version bump.

## Layout

```
.github/workflows/   reusable workflows — must be here, GitHub forbids subdirs
  lint.yml           golangci-lint (always) + codespell, shellcheck (opt-in)
  build-unit.yml     go build/vet/test, optional multi-Go matrix
  integration.yml    cluster bring-up + suite matrix + log collection
  self-test.yml      rook-ci's own CI, incl. contract tests and the canary
configs/             shared baselines (golangci, codespell ignore)
scripts/
  lib/common.sh      log / group / retry / require_cmd helpers
  setup/kind.sh      cluster provisioning
  lint/              golangci.sh, shellcheck.sh, check-pins.sh, check-examples.sh
  test/              unit.sh, integration.sh
  collect-logs.sh    post-failure cluster dump (always exits 0)
examples/            three caller workflows + renovate.json
```

## rook-ci's own CI

`self-test.yml` runs actionlint, shellcheck and shfmt, plus two contract tests
that exist specifically because there are no defaults:

- `check-pins.sh` — the two SHAs in every example agree, and are SHAs not tags.
- `check-examples.sh` — every `required: true` input is passed by every example
  that calls that workflow. **Adding a required input fails the PR that adds
  it**, in the repo that adds it, which is the only place the fix is cheap.

Plus a nightly canary that dispatches each consumer's CI against `rook-ci@main`,
so breakage shows up here before a tag is cut rather than in 20+ Renovate PRs.

## Running locally

```sh
./scripts/setup/kind.sh --k8s v1.32.0
cd ~/src/rook && ~/src/rook-ci/scripts/test/unit.sh --packages ./pkg/...
~/src/rook-ci/scripts/lint/check-pins.sh          # run this in consumers too
```

## Before onboarding a real repo

1. `rook/rook` and `red-hat-storage/rook` need **Settings → Actions → General →
   "Allow actions and reusable workflows from outside this organization"**
   (or an allowlist entry). Org-admin action, on both sides.
2. Decide the final home first. Relocating this repo rewrites `uses:` in every
   consumer branch. Prototype against **forks** only.

## Status

Skeleton. Every `TODO(port)` marks logic that must be lifted out of the
consumers' existing workflows:

- `scripts/setup/kind.sh` — raw block devices for OSDs
- `scripts/test/integration.sh` — the real suite entrypoint
- `scripts/collect-logs.sh` — Ceph status / must-gather
- `configs/golangci.default.yml` — reconcile with the four existing configs
- `self-test.yml` canary — needs a `ci-canary.yml` in each consumer and a
  `CANARY_DISPATCH_TOKEN`
- Not yet written: `release.yml`, `canary.yml`, `scripts/setup/minikube.sh`
