#!/usr/bin/env bash
# Runs the workflow's own Diff and Upgrade step commands, with the real captain-utils from the slim codespaces image,
# against a throwaway kind cluster: diffs, a CRD apply, an Argo CD install, a cancel mid-upgrade (Helm must record
# failed, not pending-upgrade) and the re-run that repairs it, and a release left stuck in pending-upgrade by a hard kill
# (shown under the diff's PROBLEMS, blocks upgrades) and its documented fix. Only the connection differs: kind instead of
# gluekube-ssh.
# Needs docker, kind and yq v4 on PATH. Usage: CODESPACES_TAG=vX.Y.Z tests/e2e.sh
set -euo pipefail
: "${CODESPACES_TAG:?set CODESPACES_TAG to a GlueOps/codespaces release, e.g. the latest}"

root=$(cd "$(dirname "$0")/.." && pwd)
wf="$root/.github/workflows/captain-upgrade.yml"
name="cu-e2e-$$"
# Under the repo, not /tmp: the bind mounts must exist where the Docker daemon runs.
work=$(mktemp -d "$root/.e2e.XXXXXX")
export KUBECONFIG="$work/kind-kubeconfig" # kind would otherwise rewrite ~/.kube/config and its current context
pid=""
cleanup() {
  [ -z "$pid" ] || kill "$pid" 2>/dev/null || true
  kind delete cluster --name "$name" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

log() { echo "== $(date +%T) $*"; }
fail() { echo "FAIL $*"; exit 1; }
k() { docker exec -i "$name-control-plane" kubectl --kubeconfig /etc/kubernetes/admin.conf "$@"; }
release_status() { k get secret -n glueops-core -l "owner=helm,name=argocd,version=$1" -o jsonpath='{.items[0].metadata.labels.status}'; }

log "e2e: workflow steps against kind with ghcr.repo.gpkg.io/glueops/codespaces:$CODESPACES_TAG-slim"
kind create cluster --name "$name" --wait 120s >/dev/null
kind get kubeconfig --internal --name "$name" >"$work/kubeconfig"

# The captain repo. Argo CD gets 300 extra ConfigMaps so its upgrade takes long enough to cancel mid-apply.
mkdir -p "$work/captain/VERSIONS"
cat >"$work/captain/VERSIONS/glueops.yaml" <<EOF
versions:
  - name: glueops_platform_helm_chart_version
    version: v0.86.0
  - name: argocd_helm_chart_version
    version: 10.2.2
  - name: codespace_version
    version: $CODESPACES_TAG
  - name: platform_crds_version
    version: v0.1.8
EOF
echo "kubeadm: {enabled: true}" >"$work/captain/platform.yaml" # crds picks its CRD profiles from it
{
  echo "crds: {install: false} # as in captain repos: the CRDs come from the platform-crds bundle"
  echo "extraObjects:"
  for i in $(seq 1 300); do printf '  - {apiVersion: v1, kind: ConfigMap, metadata: {name: e2e-%s}, data: {i: "%s"}}\n' "$i" "$i"; done
} >"$work/captain/argocd.yaml"

# The workflow's env and steps, as GitHub would run them. The kind connection is the only addition.
RUN=$(yq '.env.RUN' "$wf")
# shellcheck disable=SC2016 # the literal expression text
RUN=${RUN//'${{ github.workspace }}'/$work/captain}
RUN="$RUN --network kind -v $work/kubeconfig:/kube/config:ro"
LIB="$(yq '.env.LIB' "$wf")
connect() { export KUBECONFIG=/kube/config; }"
# Runs a step's run block the way the runner does with the job's shell: bash, written to a file, then
# bash --noprofile --norc -eo pipefail <file>.
# (Not bash -c: that execs a script's last command by itself and would hide a missing exec.)
step() {
  local f
  f="$work/step-${1// /-}.sh"
  yq ".jobs.captain-upgrade.steps[] | select(.name == \"$1\") | .run" "$wf" >"$f"
  echo "$f"
}
mkdir -p "$work/runner_temp"
export RUN LIB CLUSTER_TYPE=gluekube CLUSTER=nonprod.example.com RUNNER_TEMP="$work/runner_temp"

(cd "$work/captain" && GITHUB_ENV="$work/github_env" bash --noprofile --norc -eo pipefail "$(step "Pick the slim codespaces image of the version the captain pins")")
IMAGE=$(sed -n 's/^IMAGE=//p' "$work/github_env")
[ "$IMAGE" = "ghcr.repo.gpkg.io/glueops/codespaces:$CODESPACES_TAG-slim" ] || fail "image step picked '$IMAGE'"
export IMAGE
log "ok   image step picked $IMAGE"

# run_step <Diff|Upgrade> <component> <expected exit>: the step's run block, in the captain repo, output in $work/out
run_step() {
  local rc=0
  (cd "$work/captain" && COMPONENT=$2 bash --noprofile --norc -eo pipefail "$(step "$1")") >"$work/out" 2>&1 || rc=$?
  [ "$rc" = "$3" ] || { cat "$work/out"; fail "$1 $2: exit $rc, want $3"; }
  log "ok   $1 $2 exit $rc"
}
expect_out() { grep -qE -- "$1" "$work/out" || { cat "$work/out"; fail "output has no '$1'"; }; }

log "diff all on an empty cluster: CRD drift is a result, Argo CD diffs as an install, platform fails (its AppProject CRD is not there yet)"
run_step Diff all 1
expect_out 'could not list the applications' # no Application CRD yet; a warning, not a failure
expect_out '^\+    name: applications.argoproj.io$' # what the CRD upgrade would change, line by line
expect_out '^Failed: platform$'
[ -z "$(k get crd -o name)" ] || fail "the diff created CRDs"
log "ok   the diff shows the CRD changes and applies none"
# The Diff step also saves its report for the artifact, without the run log's group markers.
grep -q '^  ALL releases$' "$RUNNER_TEMP/captain-diff.txt" || fail "captain-diff.txt is not complete"
! grep -q '^::' "$RUNNER_TEMP/captain-diff.txt" || fail "captain-diff.txt has workflow commands in it"
grep -q 'e2e-300, ConfigMap (v1) has been added' "$RUNNER_TEMP/captain-diff.txt" || fail "captain-diff.txt has no Argo CD diff"
log "ok   captain-diff.txt holds the whole diff"

log "upgrade crds, then diff them: in sync"
run_step Upgrade crds 0
run_step Diff crds 0
expect_out 'in sync with platform-crds v0.1.8'

log "upgrade argocd: install (revision 1)"
run_step Upgrade argocd 0
[ "$(release_status 1)" = deployed ] || fail "revision 1 is $(release_status 1)"
run_step Diff argocd 0
expect_out '^argocd[[:space:]]+glueops-core[[:space:]]+1[[:space:]].*deployed'
expect_out '^NAMESPACE[[:space:]]+NAME[[:space:]]+READY[[:space:]]+STATUS'
expect_out '^All 1 releases are healthy$'
expect_out 'argocd_version .* 10.2.2 .* 10.2.2 .*✅'
! grep -q 'could not list' "$work/out" || { cat "$work/out"; fail "state warned once the CRDs were in"; }
log "ok   state shows the argocd release deployed, and lists apps and pods"

# upgrade_until_pending <revision>: starts the Upgrade step for argocd in the background ($pid) and returns once Helm
# has marked <revision> pending-upgrade, i.e. it is applying.
upgrade_until_pending() {
  local upgrade_step
  upgrade_step=$(step Upgrade)
  (cd "$work/captain" && COMPONENT=argocd exec bash --noprofile --norc -eo pipefail "$upgrade_step") >"$work/out" 2>&1 &
  pid=$!
  for _ in $(seq 1 600); do
    [ "$(release_status "$1" 2>/dev/null)" = pending-upgrade ] && return
    kill -0 "$pid" 2>/dev/null || { cat "$work/out"; fail "the upgrade ended before Helm started applying revision $1"; }
    sleep 0.2
  done
  fail "Helm never started revision $1"
}

log "upgrade argocd and cancel it mid-apply, as GitHub does (SIGINT to the step's process)"
upgrade_until_pending 2
kill -INT "$pid"
rc=0
wait "$pid" || rc=$?
pid=""
[ "$rc" = 130 ] || { cat "$work/out"; fail "cancelled upgrade: exit $rc, want 130"; }
expect_out 'interrupted after helm started applying'
for _ in $(seq 1 50); do [ "$(release_status 2)" = failed ] && break; sleep 0.2; done
[ "$(release_status 2)" = failed ] || fail "after the cancel revision 2 is $(release_status 2), want failed"
log "ok   cancel: exit 130 and revision 2 is failed, not pending-upgrade"

log "re-run the upgrade: it repairs the release (revision 3)"
run_step Upgrade argocd 0
[ "$(release_status 3)" = deployed ] || fail "revision 3 is $(release_status 3)"

log "upgrade argocd and kill it outright mid-apply, as a lost runner would: Helm stays pending-upgrade"
upgrade_until_pending 4
c=$(docker ps -q --filter "ancestor=$IMAGE" --filter network=kind)
[ "$(wc -w <<<"$c")" -eq 1 ] || fail "want exactly one upgrade container to kill, found: ${c:-none}"
docker kill "$c" >/dev/null
rc=0
wait "$pid" || rc=$?
pid=""
[ "$rc" != 0 ] || fail "the killed upgrade exited 0"
[ "$(release_status 4)" = pending-upgrade ] || fail "after the kill revision 4 is $(release_status 4), want pending-upgrade"
log "ok   killed: revision 4 is stuck in pending-upgrade"

log "the diff's PROBLEMS show the stuck release, and the diff itself still runs"
run_step Diff argocd 0
expect_out '^UNHEALTHY releases:$'
expect_out '^argocd[[:space:]]+glueops-core[[:space:]]+4[[:space:]].*pending-upgrade'

log "an upgrade fails on the lock until it is cleared"
run_step Upgrade argocd 1
expect_out 'another operation \(install/upgrade/rollback\) is in progress'

log "the documented fix: delete the pending revision's record, then upgrade again"
k delete secret -n glueops-core sh.helm.release.v1.argocd.v4 >/dev/null
run_step Upgrade argocd 0
[ "$(release_status 4)" = deployed ] || fail "after the fix revision 4 is $(release_status 4), want deployed"
log "ok   stuck release: shown by the diff, blocks upgrades, fixed by deleting its record"

log "calico (aws-eks): with no calico release the diff fails, so there is nothing to approve, and aws-node stays"
export CLUSTER_TYPE=aws-eks
sed -i '$a\  - name: calico_helm_chart_version\n    version: v3.31.7' "$work/captain/VERSIONS/glueops.yaml"
# The operator alone: Calico itself would replace kind's own networking.
printf '%s: {enabled: false}\n' installation apiServer goldmane whisker >"$work/captain/calico.yaml"
k create -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: aws-node, namespace: kube-system}
spec:
  selector: {matchLabels: {app: aws-node}}
  template:
    metadata: {labels: {app: aws-node}}
    spec: {nodeSelector: {none: matches}, containers: [{name: pause, image: registry.k8s.io/pause:3.10}]}
EOF
run_step Diff calico 1
expect_out 'No Calico diff to approve'
k get ds aws-node -n kube-system >/dev/null || fail "the diff removed aws-node"

log "calico: a diff changes nothing, the upgrade applies it"
docker run --rm --network kind -v "$work/kubeconfig:/kube/config:ro" -v "$work/captain:/repo:ro" -e KUBECONFIG=/kube/config \
  -e HELM_REPOSITORY_CONFIG=/tmp/none --entrypoint helm "$IMAGE" \
  install calico tigera-operator --repo https://docs.tigera.io/calico/charts --version v3.31.4 -n tigera-operator --create-namespace -f /repo/calico.yaml >/dev/null
calico_revisions() { k get secret -n tigera-operator -l owner=helm,name=calico --no-headers | wc -l; }
run_step Diff calico 0
expect_out 'tigera-operator, tigera-operator, Deployment \(apps\) has changed:'
expect_out '^Not in this diff'
[ "$(calico_revisions)" = 1 ] || fail "the diff made a calico revision"
k get ds aws-node -n kube-system >/dev/null || fail "the diff removed aws-node"
run_step Upgrade calico 0
[ "$(calico_revisions)" = 2 ] || fail "want 2 calico revisions, got $(calico_revisions)"
! k get ds aws-node -n kube-system >/dev/null 2>&1 || fail "the upgrade left aws-node"
run_step Diff calico 0
expect_out 'no changes for calico'

log "all passed"
