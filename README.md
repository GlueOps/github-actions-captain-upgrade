# github-actions-captain-upgrade

A reusable GitHub Actions workflow that diffs or upgrades a GlueOps captain's platform CRDs, Argo CD and
platform Helm chart to the versions pinned in the captain repo's `VERSIONS/glueops.yaml`. Every upgrade
waits for an approval in an issue.

It runs `captain-utils` and `gluekube-ssh` from the codespaces image the captain pins (`codespace_version`),
so CI uses the same tools as a codespace.

## Use

multy (`terraform-module-cloud-multy-prerequisites`) writes the caller into each captain repo as
`.github/workflows/captain-upgrade.yml`:

```yaml
name: Captain upgrade
run-name: ${{ inputs.mode }} ${{ inputs.component }} (by ${{ github.triggering_actor }})

on:
  workflow_dispatch:
    inputs:
      mode:
        type: choice
        options: [diff, upgrade]
        default: diff
      component:
        description: upgrade needs one component, not all
        type: choice
        options: [all, crds, argocd, platform]
        default: all

permissions:
  contents: read
  issues: write # the approval issue

jobs:
  captain-upgrade:
    uses: GlueOps/github-actions-captain-upgrade/.github/workflows/captain-upgrade.yml@<commit sha> # vX.Y.Z
    with:
      mode: ${{ inputs.mode }}
      component: ${{ inputs.component }}
      cluster-type: gluekube
      autoglue-endpoint: ${{ vars.AUTOGLUE_ENDPOINT }}
    secrets:
      autoglue-api-key: ${{ secrets.AUTOGLUE_API_KEY }}
```

Then open **Actions** -> **Captain upgrade** -> **Run workflow**.

- `diff` (the default) shows, in the run log, what an upgrade of each chosen component would change. It
  changes nothing.
- `upgrade` shows the diff of one component, opens an issue, and waits up to 60 minutes for whoever started the
  run to comment `approve` or `deny`. After `approve` it upgrades that component.

## Inputs

| Input | Meaning |
|---|---|
| `mode` | `diff` (default) or `upgrade` |
| `component` | `all` (default), `crds`, `argocd` or `platform`. `upgrade` needs one component. |
| `cluster-type` | How the workflow connects: `gluekube` (GlueKube clusters, reached with `gluekube-ssh` through AutoGlue and the bastion) or `aws-eks` (not supported yet: it fails with that error). Any other value fails. |
| `autoglue-endpoint` | `gluekube`: the AutoGlue API URL, `https://<host>/api/v1` |
| `autoglue-api-key` (secret) | `gluekube`: an AutoGlue API key that can see the cluster's organization |

The cluster is the captain repo's name (for example `nonprod.example.com`); its AutoGlue organization is
that name without the first label (`example.com`).

## What to know

- **Full diffs are in the run log.** They can contain credentials from the Helm values, so keep captain repos
  private and their log retention short. The approval issue only links to the run.
- **Nothing is checked first.** CRD drift, a missing release (Helm installs it), the branch the run started
  from and re-runs don't stop an upgrade. The approval is the check: read the diff before approving.
- **Green means Helm applied the manifests.** Nothing waits for pods; check Argo CD afterwards.
- **Nothing is rolled back.** If an upgrade fails or is cancelled, Helm records the release as `failed`; fix
  the cause and run the upgrade again. See "When a step fails or is interrupted" in the captain-utils
  README for `pending-upgrade` and partial CRD applies.
- **One upgrade at a time.** Upgrades queue behind each other, and GitHub keeps only one waiting run: starting
  a third replaces the queued one. Diffs don't wait for upgrades.
- **Org settings:** captain repos need Issues enabled, and an org that allows only selected actions must allow
  this workflow, `GlueOps/github-actions-opentofu-continuous-delivery` and `actions/checkout`.
- **Cancelling is safe** while `captain-utils` runs: the signal reaches it, and it records the failure before
  it exits. Don't replace the `exec` calls in the workflow: without them the signal stops at a shell and Helm
  stays locked in `pending-upgrade`.

## Development

- `tests/lib.sh` runs the workflow's `LIB` block (read from the workflow file) against stand-in `gluekube-ssh` and
  `captain-utils`. It needs bash 4+ and mikefarah yq v4: `tests/lib.sh`, or in Docker:
  `docker run --rm -v "$PWD":/w -w /w --entrypoint bash ghcr.io/glueops/codespaces:<version> tests/lib.sh`.
- `tests/lib.sh` also checks the workflow's guard rails on the file itself: the approval step, its pin and timeout,
  the Upgrade condition, and that the key reaches only the Diff and Upgrade steps.
- `tests/e2e.sh` runs the workflow's own step commands, as the runner does, with the real `captain-utils` from a
  codespaces image against a throwaway kind cluster: diffs, a CRD apply, an Argo CD install, a cancel mid-upgrade
  (Helm must record `failed`, exit 130) and the re-run that repairs it. Only the connection differs (kind instead of
  `gluekube-ssh`), and the platform chart is diffed but not upgraded (it fails early on an empty cluster). It needs
  docker, kind and yq: `CODESPACES_TAG=<version> tests/e2e.sh`. CI uses the latest codespaces release.
- Lint: `docker run --rm -v "$PWD":/w -w /w rhysd/actionlint:1.7.7` and
  `docker run --rm -v "$PWD":/w -w /w koalaman/shellcheck:v0.11.0 tests/lib.sh tests/e2e.sh` (CI also shellchecks
  `LIB`, extracted with `yq '.env.LIB' .github/workflows/captain-upgrade.yml`).
- Changes to connecting, upgrading or cancelling are proven on a nonprod captain before release.
