# github-actions-captain-upgrade

A reusable GitHub Actions workflow that diffs or upgrades a GlueOps captain's platform CRDs, Argo CD,
platform Helm chart and (on EKS) Calico to the versions pinned in the captain repo's `VERSIONS/glueops.yaml`. Every upgrade
waits for an approval in an issue.

It runs `captain-utils`, `gluekube-ssh` and the AWS CLI from the slim codespaces image (`<codespace_version>-slim`) of the version the captain
pins, pulled through the `ghcr.repo.gpkg.io` proxy of ghcr.io, so CI uses the same tools as a codespace.
The captain's `codespace_version` must be v0.173.0 or newer: older releases have no slim image.

## Use

multy (`terraform-module-cloud-multy-prerequisites`) writes the caller into each captain repo as
`.github/workflows/captain-upgrade.yml`: a copy of
[`examples/captain-upgrade.yml`](examples/captain-upgrade.yml), with `<commit sha>` pinned to a release of this repo.

Then open **Actions** -> **Captain upgrade** -> **Run workflow**.

- `diff` (the default) shows what an upgrade of each chosen component would change. It changes nothing.
- `upgrade` shows the diff of one component, opens an issue, and waits up to 15 minutes for whoever started the
  run to comment `approve` or `deny`. After `approve` it upgrades that component. A timeout or a cancel closes
  the issue and upgrades nothing.

Every run, in both modes, writes the same report to the run log and to its `captain-diff.txt` artifact:

1. **Versions**: installed and pinned.
2. **Problems**: releases that aren't `deployed` (stuck `pending-*` ones too), Argo CD applications that aren't
   `Synced` and `Healthy`, pods in any namespace that aren't ready, and on EKS, unhealthy Calico components. They were there before any upgrade. If one of
   these can't be read, the run warns and goes on.
3. **Diffs**: for each component, the objects that change, then the full diff.
4. **Lists**: all applications, pods and releases, and on EKS, the Calico components.

## Inputs

| Input | Meaning |
|---|---|
| `mode` | `diff` (default) or `upgrade` |
| `component` | `all` (default), `crds`, `argocd`, `platform`, or `calico` (`aws-eks` only). `upgrade` needs one component. |
| `cluster-type` | How the workflow connects: `gluekube` (GlueKube clusters, reached with `gluekube-ssh` through AutoGlue and the bastion) or `aws-eks` (EKS clusters, reached through the AWS hub account). Any other value fails. The example caller asks for it in the run form, with no default: its first option, `choose-one`, fails the run. |
| `autoglue-endpoint` | `gluekube`: the AutoGlue API URL, `https://<host>/api/v1` |
| `autoglue-api-key` (secret) | `gluekube`: an AutoGlue API key that can see the cluster's organization |

The cluster is the captain repo's name (for example `nonprod.example.com`); its AutoGlue organization is
that name without the first label (`example.com`).

## EKS captains

The run uses the same two hops as a local login: into the hub account (with GitHub OIDC instead of SSO), then into the cluster's
own role, with its external ID. It needs:

- A role in the hub account that trusts the repo on `main`, so start the run from `main`. The workflow picks it by GitHub
  organization: `development-captains` repos share `github-oidc-development-captains` in the nonprod hub, and every other captain
  uses its own `github-oidc-<repo name>` in the production hub.
- `terraform/kubernetes/main.tf` with literal `region`, `iam_role_to_assume` and `iam_role_external_id` values in
  `module "captain"` (terraform-module-cloud-aws-kubernetes-cluster v0.57.0 or newer). The cluster is always `captain-cluster`.
- `id-token: write` in the caller's permissions. A caller without it can't start any run, GlueKube ones included.

**Check the top of the report before approving.** Every EKS cluster has the same name, so a `main.tf` copied from another captain
connects to that captain's cluster. The report starts with the AWS role and the cluster's own captain domain, and says
`WRONG CLUSTER?` if that isn't the repo's.

If a run can't connect, its error annotation says what to check. After fixing `main.tf`, start a new run: **Re-run** uses the old
commit.

### Calico

On EKS, Calico is the cluster's network. Upgrade it first, and let it finish before you upgrade anything else.

- **Helm only updates the Tigera operator.** The operator then updates Calico's CRDs and restarts `calico-node` on every node, one at a
  time by default. The diff can't show that.
- **It is finished** when a new diff shows the pinned version under "Calico version the nodes run" and all Calico components healthy.
  Check both: right after the upgrade, the components still look healthy because the rollout hasn't reached the nodes yet. It takes
  about a minute per node.
- **`calico` can show `DEGRADED` during the rollout** ("failed to wait for calico-node daemonset to be ready"): the operator stopped
  waiting and tries again. It is only a problem if it stays after the last node, or if nodes stop updating.
- **A cancel doesn't stop a rollout** once the operator has the new version.
- **To go back,** pin the previous versions (`calico_helm_chart_version`, and the operator and calicoctl versions in `calico.yaml`)
  and upgrade again. That is fine within a minor version; for another minor, read Calico's upgrade notes before you upgrade, because
  some can't be undone. Never `helm uninstall` it: that removes the cluster's network.
- **First installs are done by hand.** With no `calico` release the diff fails, so there is nothing to approve: the install
  removes `aws-node` first.

## What to know

- **Full diffs are in the run log** and in the `captain-diff.txt` artifact. They can
  contain credentials from the Helm values, so keep captain repos private and their log and artifact retention
  short. The approval issue only links to the artifact and the run.
- **Nothing is checked first.** CRD drift, a missing release (Helm installs it, except Calico's), the branch the run started
  from and re-runs don't stop an upgrade. The approval is the check: read the diff before approving.
- **Green means Helm applied the manifests.** Nothing waits for pods; check Argo CD afterwards.
- **Nothing is rolled back.** If an upgrade fails or is cancelled, Helm records the release as `failed`; fix
  the cause and run the upgrade again. The diff then compares with that failed release, so it can show no
  changes even though part of it never reached the cluster: run the upgrade anyway. See "When a step fails or
  is interrupted" in the captain-utils README for partial CRD applies and for a release stuck in `pending-upgrade`
  (after a lost runner, not a cancel). A stuck release shows under the report's problems, and every upgrade fails on
  it until its pending record is deleted.
- **Big releases are slow.** Helm writes each object one by one (on GlueKube, through the bastion tunnel); a few hundred objects take
  minutes to diff and to apply.
- **One upgrade at a time.** Upgrades queue behind each other, and GitHub keeps only one waiting run: starting
  a third replaces the queued one. Diffs don't wait for upgrades.
- **Org settings:** captain repos need Issues enabled, and an org that allows only selected actions must allow
  this workflow, `actions/checkout`, `actions/upload-artifact` and `aws-actions/configure-aws-credentials`; the approval runs the
  `ghcr.repo.gpkg.io/glueops/manual-approval` image.
- **Cancelling is safe.** While connecting, nothing has started. While `captain-utils` runs, the signal reaches it, and it records the failure before
  it exits. Don't replace the `exec` calls in the workflow: without them the signal stops at a shell and Helm
  stays locked in `pending-upgrade`.

## Development

- `tests/lib.sh` runs the workflow's `LIB` block (read from the workflow file) against stand-in `gluekube-ssh` and
  `captain-utils`. It needs bash 4+ and mikefarah yq v4: `tests/lib.sh`, or in Docker:
  `docker run --rm -v "$PWD":/w -w /w --entrypoint bash ghcr.repo.gpkg.io/glueops/codespaces:<version>-slim tests/lib.sh`.
- `tests/lib.sh` also checks the workflow's guard rails on the file itself: the approval step, its pin and timeout,
  the Upgrade condition, and that the key reaches only the Diff and Upgrade steps.
- `tests/e2e.sh` runs the workflow's own step commands, as the runner does, with the real `captain-utils` from a
  slim codespaces image against a throwaway kind cluster: diffs, a CRD apply, an Argo CD install, a cancel mid-upgrade
  (Helm must record `failed`, exit 130) and the re-run that repairs it, and a release left `pending-upgrade` by a hard
  kill: shown in the report, blocking upgrades, cleared by the documented fix. It also diffs and upgrades the Calico chart, with Calico
  itself switched off, and checks that the diffs change nothing. Only the connection differs (kind instead of
  `gluekube-ssh`), and the platform chart is diffed but not upgraded (it fails early on an empty cluster). It needs
  docker, kind and yq: `CODESPACES_TAG=<version> tests/e2e.sh`. CI uses the latest codespaces release.
- Lint: run the actionlint, zizmor and shellcheck steps of `.github/workflows/ci.yml`, with the images it pins
  (Renovate keeps those current). shellcheck also covers `LIB`, extracted with
  `yq '.env.LIB' .github/workflows/captain-upgrade.yml`.
- Changes to connecting, upgrading or cancelling are proven on a nonprod captain before release.
