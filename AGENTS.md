# AGENTS.md

A reusable GitHub Actions workflow (`on: workflow_call`) that diffs or upgrades a GlueOps captain's CRDs,
Argo CD, platform chart and (on EKS) Calico with `captain-utils`, connecting with `gluekube-ssh` or the AWS CLI, all from the slim
codespaces image (`<codespace_version>-slim`) of the version the captain pins. multy writes the caller into each captain repo. README.md has the caller and the inputs.

## Repo map

- `.github/workflows/captain-upgrade.yml`: the reusable workflow. The shell lives in its `env.LIB` block and runs
  inside the slim codespaces container.
- `examples/captain-upgrade.yml`: the caller multy copies; CI lints it against the workflow.
- `tests/lib.sh`: runs `LIB` (read from the workflow file) against stand-in binaries, and checks the workflow's guard
  rails (approval, key scope).
- `tests/e2e.sh`: the workflow's step commands with the real `captain-utils` against kind, including a cancel
  and a release stuck in `pending-upgrade` by a hard kill.
- `.github/workflows/ci.yml`: actionlint, zizmor (offline, default level), shellcheck (tests and the extracted
  `LIB`), `tests/lib.sh`, and `tests/e2e.sh` with the latest codespaces release. `release-please.yaml`: releases.

## Build and test

All in Docker or CI; see README "Development". Run actionlint, zizmor, shellcheck, `tests/lib.sh` and
`tests/e2e.sh` before every push.

## Rules

- Public repo: no tenant, customer, cluster or person names, IPs or endpoints. Examples use `example.com`.
- Conventional Commits; release-please cuts releases (`feat` = minor, `fix` = patch).
- A new command in `LIB` must be in the slim image first: add it to GlueOps/codespaces' `.devcontainer/Dockerfile.slim`,
  release that, and raise the minimum version in the README and the Pull step's error.
- Changes to connecting, upgrading or cancelling are proven on a nonprod captain before release.

## Decisions

- The shell is inline in the workflow (`LIB`), not a script file: a reusable workflow can't easily fetch files from
  its own repo at the pinned commit.
- Cluster steps run `exec docker run --rm --init` from a normal step, and `upgrade()` ends in `exec captain-utils`.
  Tested on a real cluster: job containers (`container:`) get no signal on cancel, and a shell between tini and
  `captain-utils` keeps the signal from it; both leave Helm in `pending-upgrade`. With both execs, Helm records
  `failed` about 1.5 s after a cancel.
- Upgrade mode always asks for approval, through the same manual-approval image (pinned by digest) as
  GlueOps/github-actions-opentofu-continuous-delivery (bump it only to that action's pin), approved by whoever
  started the run, with the action's own 15-minute timeout. Upgrade runs only on `approval-status == 'approved'`.
- Full diffs go to the run log, as when running locally, and to a `captain-diff.txt` artifact on every run. The
  approval issue only links to the artifact and the run (issues are emailed).
- No validation of its own: the CLIs report a missing key, endpoint or an unknown component. Nothing blocks an
  upgrade: not CRD drift, a missing release (except Calico's), re-runs or the branch. No rollout wait: green means Helm applied it.
- The report uses the CLIs' own output, not their JSON (Calico's diff is the exception, see below). Problems come first, but the full lists stay, at the end: they
  prove the check ran and allow comparing runs. Reading the state only warns and never fails the run.
- `versions diff` gets only `VERSIONS/glueops.yaml`: with the whole captain repo it adds EKS rows on every cluster type.
- `crds check` only counts changes, so on drift the diff also runs `crds apply` without `--yes`: with no terminal it
  prints the changes and stops before applying (exit 2). `tests/e2e.sh` proves it applies nothing.
- `show_diff` checks every chosen component even after one fails, then fails. `crds check` exit 1 is drift, not a
  failure.
- Pins are matched with `==`: YAML itself drops the trailing space multy writes after one pin name (unquoted scalar);
  `tests/lib.sh` keeps that space in its fixture.
- The codespaces image is pulled through `ghcr.repo.gpkg.io`, a pull-through proxy of ghcr.io, hardcoded (not an
  input). Its tag is the captain's `codespace_version` plus `-slim`, with no fallback to the full image: that would hide
  a release whose slim image failed.
- Keys, secrets and the endpoint variable are managed by hand in the captain orgs, not by this repo or multy.
- The job sets `shell: bash` (GitHub's default `bash -e` has no pipefail, so the Diff step's `tee` would hide a failed
  diff). `tests/e2e.sh` runs steps as the runner does (a file under `bash --noprofile --norc -eo pipefail`), never `bash -c`:
  bash execs a `-c` string's last command itself, which hid a missing step `exec` in testing.
- `cluster-type` is `gluekube` or `aws-eks`; `connect` rejects anything else (`workflow_call` has no choice type). The
  example caller asks for it in the run form with no default: a choice always shows an option, so the first one is a
  `choose-one` placeholder that fails the run. Picking the wrong type fails at connect, before any approval or upgrade.
- `aws-eks` logs in with aws-actions/configure-aws-credentials, outputs only: exported keys would reach every
  later step. In the cluster container, keys in the environment would override the profile kubectl uses, so `connect_eks` unsets them. It logs in again after the approval, for a full hour.
- The approval container could get AWS access: the job has `id-token: write`, and step outputs stay in runner files it can read. Accepted for nonprod: the
  image is GlueOps' own, pinned by digest. For production, move the approval to its own job.
- The hub roles are hardcoded, not an input or a variable: nothing to set per org or repo. The hub account IDs are already public
  (GlueOps/aws-customer-access, the EKS module's tests).
- `calico` is `aws-eks` only. `captain-utils` has no diff for it, so the diff runs `aws calico upgrade` without `--yes`, which always ends
  in exit 2. Only its JSON tells a diff (`changed` true or false) from a stop before it (`null`). `null` fails the diff on purpose: with
  no `calico` release, the upgrade would remove `aws-node` first, and a failed install would leave the cluster without a network.
- An EKS cluster whose captain domain isn't the repo's is reported (`WRONG CLUSTER?`), not blocked, like everything else.
- The branch isn't checked here: the hub role's trust policy only accepts `main`, and the failed login's message says so.
- Release-please follows the GlueOps/skills `release-please` templates. Its App token asks only for contents and
  pull-requests write: the `public-release-please` App is installed with exactly those, and asking for more (e.g.
  issues) fails the token step with a 422.
- Renovate PRs run no CI: the org Renovate preset puts its skip-CI marker in every commit body. Kept on purpose, with
  no `commitBody` override here. Before merging a Renovate PR, push a commit to it so
  CI runs. Releases are unaffected: squash merges use the PR body, which has no marker.
