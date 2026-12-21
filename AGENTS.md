# AGENTS.md

A reusable GitHub Actions workflow (`on: workflow_call`) that diffs or upgrades a GlueOps captain's CRDs,
Argo CD and platform chart with `captain-utils`, connecting with `gluekube-ssh`, both from the codespaces image
the captain pins. multy writes the caller into each captain repo. README.md has the caller and the inputs.

## Repo map

- `.github/workflows/captain-upgrade.yml`: the reusable workflow. The shell lives in its `env.LIB` block and runs
  inside the codespaces container.
- `tests/lib.sh`: runs `LIB` (read from the workflow file) against stand-in binaries.
- `.github/workflows/ci.yml`: actionlint, shellcheck (tests and the extracted `LIB`), `tests/lib.sh`. `release-please.yml`: releases.

## Build and test

All in Docker or CI; see README "Development". Run actionlint, shellcheck and `tests/lib.sh` before every push.

## Rules

- Public repo: no tenant, customer, cluster or person names, IPs or endpoints. Examples use `example.com`.
- Conventional Commits; release-please cuts releases (`feat` = minor, `fix` = patch).
- Changes to connecting, upgrading or cancelling are proven on a nonprod captain before release.

## Decisions

- The shell is inline in the workflow (`LIB`), not a script file: a reusable workflow can't easily fetch files from
  its own repo at the pinned commit.
- Cluster steps run `exec docker run --rm --init` from a normal step, and `upgrade()` ends in `exec captain-utils`.
  Tested on a real cluster: job containers (`container:`) get no signal on cancel, and a shell between tini and
  `captain-utils` keeps the signal from it; both leave Helm in `pending-upgrade`. With both execs, Helm records
  `failed` about 1.5 s after a cancel.
- Upgrade mode always asks for approval, through the same vendored manual-approval ref as
  GlueOps/github-actions-opentofu-continuous-delivery (bump it only to that action's ref), approved by whoever
  started the run.
- Full diffs go to the run log, as when running locally. The approval issue only links to the run (issues are
  emailed).
- No validation of its own: the CLIs report a missing key, endpoint or an unknown component. Nothing blocks an
  upgrade: not CRD drift, a missing release, re-runs or the branch. No rollout wait: green means Helm applied it.
- `show_diff` checks every chosen component even after one fails, then fails. `crds check` exit 1 is drift, not a
  failure.
- Pins are matched with `==`: YAML itself drops the trailing space multy writes after one pin name (unquoted scalar);
  `tests/lib.sh` keeps that space in its fixture.
- Keys, secrets and the endpoint variable are managed by hand in the captain orgs, not by this repo or multy.
- `connection` selects `connect_<name>` in `LIB`; only `gluekube` exists. EKS (`aws eks update-kubeconfig`) comes
  later as `connect_eks` with its own inputs.
