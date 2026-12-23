#!/usr/bin/env bash
# Runs the workflow's LIB (taken from the workflow file itself) against stand-in gluekube-ssh and captain-utils.
# Needs bash 4+ and mikefarah yq v4. Usage: tests/lib.sh
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
yq '.env.LIB' "$root/.github/workflows/captain-upgrade.yml" >"$work/lib.sh"

# A captain repo with the pins as multy writes them, trailing space included.
mkdir -p "$work/captain/VERSIONS" "$work/bin"
cat >"$work/captain/VERSIONS/glueops.yaml" <<'EOF'
versions:
  - name: glueops_platform_helm_chart_version 
    version: v0.86.0
  - name: argocd_helm_chart_version
    version: 10.2.2
  - name: codespace_version
    version: v0.171.0
  - name: platform_crds_version
    version: v0.1.8
EOF

# Stand-ins: log every call; exit codes come from STUB_<sub>_<cmd> (e.g. STUB_crds_check=1).
for b in gluekube-ssh captain-utils helm kubectl docker; do
  cat >"$work/bin/$b" <<'EOF'
#!/usr/bin/env bash
name=$(basename "$0")
stdin=""; [ -t 0 ] || stdin=$(cat)
echo "$name $* | stdin=${stdin:+set} key_env=${AUTOGLUE_API_KEY:+set}" >>"$CALLS"
var=STUB_$(printf %s "${1}_${2:-}" | tr -c "A-Za-z0-9_" _)
exit "${!var:-0}"
EOF
  chmod +x "$work/bin/$b"
done

fails=0
# run <name> <expected exit> <env...> -- <commands>
run() {
  local name=$1 want=$2 got=0
  shift 2
  local envs=()
  while [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  : >"$work/calls"
  (cd "$work/captain" && env -i PATH="$work/bin:$PATH" HOME="$work" CALLS="$work/calls" \
    CLUSTER_TYPE=gluekube CLUSTER=nonprod.example.com AUTOGLUE_ENDPOINT=https://autoglue.example.com/api/v1 \
    AUTOGLUE_API_KEY=fake-key-for-tests COMPONENT=all "${envs[@]}" \
    bash -c "source '$work/lib.sh'; $*" </dev/null) >"$work/out" 2>&1 || got=$?
  if [ "$got" = "$want" ]; then echo "ok   $name"; else echo "FAIL $name: exit $got, want $want"; cat "$work/out"; fails=$((fails + 1)); fi
}
# expect <name> <grep -E pattern> [file]: the pattern must match a line of the calls log (or the given file)
expect() {
  if grep -qE -- "$2" "${3:-$work/calls}"; then echo "ok   $1"; else echo "FAIL $1: no line matches '$2'"; cat "${3:-$work/calls}"; fails=$((fails + 1)); fi
}
refute() {
  if grep -qE -- "$2" "${3:-$work/calls}"; then echo "FAIL $1: a line matches '$2'"; cat "${3:-$work/calls}"; fails=$((fails + 1)); else echo "ok   $1"; fi
}

run "pins are read" 0 -- 'pin crds; pin argocd; pin platform'
expect "pin values" '^v0.1.8$' "$work/out"
expect "pin values" '^10.2.2$' "$work/out"
expect "pin values" '^v0.86.0$' "$work/out"

run "connect: key on stdin, then out of the environment" 0 -- 'connect; captain-utils after connect'
expect "profile add gets the endpoint and the key on stdin" '^gluekube-ssh profile add ci --endpoint https://autoglue.example.com/api/v1 --api-key-stdin \| stdin=set'
expect "kubectl gets the cluster and its org" '^gluekube-ssh kubectl nonprod.example.com --profile ci --org example.com .*--detach \| stdin= key_env= *$'
expect "the key is gone after connect" '^captain-utils after connect \| stdin= key_env= *$'

run "aws-eks is not supported yet" 1 CLUSTER_TYPE=aws-eks -- 'connect'
expect "it says so" '::error::cluster-type aws-eks is not supported yet' "$work/out"
refute "and connects nothing" 'gluekube-ssh'
run "an unknown cluster type fails" 1 CLUSTER_TYPE=kubeadm -- 'connect'
expect "it lists the options" "Pick a cluster-type: gluekube or aws-eks \\(got 'kubeadm'\\)" "$work/out"
run "the example's placeholder fails" 1 CLUSTER_TYPE=choose-one -- 'connect'
expect "it asks for a pick" "Pick a cluster-type: gluekube or aws-eks \\(got 'choose-one'\\)" "$work/out"

run "state lists releases, apps and core pods" 0 -- 'show_state'
expect "helm list -A --all (pending releases too)" '^helm list -A --all '
expect "the Argo CD applications" '^kubectl get applications.argoproj.io -A '
expect "the glueops-core pods" '^kubectl get pods -n glueops-core '
run "state never fails the run" 0 STUB_list__A=1 STUB_get_applications_argoproj_io=1 STUB_get_pods=1 -- 'show_state'
expect "it warns instead" '::warning::could not list the Argo CD applications' "$work/out"
check_diff_step() { yq '.jobs.captain-upgrade.steps[] | select(.name == "Diff") | .run' "$root/.github/workflows/captain-upgrade.yml" | grep -q 'connect; show_state; show_diff'; }
if check_diff_step; then echo "ok   the Diff step shows the state before the diff"; else echo "FAIL the Diff step does not run show_state before show_diff"; fails=$((fails + 1)); fi

run "diff all in sync" 0 -- 'show_diff'
expect "crds checked" '^captain-utils crds check --version v0.1.8'
expect "argocd diffed" '^captain-utils argocd diff --version 10.2.2'
expect "platform diffed" '^captain-utils platform diff --version v0.86.0'

run "diff all, CRD drift is a result" 0 STUB_crds_check=1 -- 'show_diff'

run "diff all goes on past a failure, then fails" 1 STUB_crds_check=1 STUB_argocd_diff=2 -- 'show_diff'
expect "platform still diffed after argocd failed" '^captain-utils platform diff'
expect "the failure is reported" 'The argocd diff failed \(exit 2\)' "$work/out"

run "a failed CRD check fails the diff" 1 STUB_crds_check=2 -- 'show_diff'

run "diff one component" 0 COMPONENT=platform -- 'show_diff'
refute "only that component" 'crds check|argocd diff'

run "upgrade crds" 0 COMPONENT=crds -- 'upgrade; echo after-upgrade'
expect "crds apply with the pin" '^captain-utils crds apply --version v0.1.8 --yes'
refute "crds apply is exec'd: no chart upgrade after it" 'crds upgrade'
refute "crds apply is exec'd: nothing runs after it" 'after-upgrade' "$work/out"

run "upgrade argocd" 0 COMPONENT=argocd -- 'upgrade; echo after-upgrade'
refute "argocd upgrade is exec'd: nothing runs after it" 'after-upgrade' "$work/out"
expect "argocd upgrade with the pin" '^captain-utils argocd upgrade --version 10.2.2 --yes'

run "upgrade passes the CLI's exit code on" 1 COMPONENT=platform STUB_platform_upgrade=1 -- 'upgrade'

# The Pull step, with a stand-in docker
yq '.jobs.captain-upgrade.steps[] | select(.name == "Pull the image") | .run' "$root/.github/workflows/captain-upgrade.yml" >"$work/pull.sh"
run "pull the image" 0 IMAGE=example.com/image:v1-slim -- "source '$work/pull.sh'"
expect "it pulls the picked image" '^docker pull -q example.com/image:v1-slim '
run "a failed pull stops the job" 1 IMAGE=example.com/image:v1-slim STUB_pull__q=1 -- "source '$work/pull.sh'"
expect "it says what to check" '::error::Could not pull example.com/image:v1-slim.*codespace_version' "$work/out"

# The workflow's guard rails, checked on the file itself.
wf="$root/.github/workflows/captain-upgrade.yml"
steps='.jobs.captain-upgrade.steps[]'
check() { # check <name> <yq expression that must print true>
  if [ "$(yq "$2" "$wf")" = true ]; then echo "ok   $1"; else echo "FAIL $1: $2"; fails=$((fails + 1)); fi
}
check "Approve runs for every upgrade" "$steps | select(.name == \"Approve\") | .if == \"inputs.mode == 'upgrade'\""
check "Approve uses the OpenTofu CD action's manual-approval image" \
  "$steps | select(.name == \"Approve\") | .uses == \"docker://ghcr.repo.gpkg.io/glueops/manual-approval:v2.1.2@sha256:122d8d4d85f1081a7b9cc57d4d030b082c325a98f19b74aeca7c6556ac5bc289\""
check "Approve waits 15 minutes" "$steps | select(.name == \"Approve\") | .with[\"timeout-minutes\"] == 15"
check "Approve's step timeout is longer than its own" "$steps | select(.name == \"Approve\") | .[\"timeout-minutes\"] > .with[\"timeout-minutes\"]"
check "Upgrade needs an approved Approve" "$steps | select(.name == \"Upgrade\") | .if == \"inputs.mode == 'upgrade' && steps.approve.outputs.approval-status == 'approved'\""
check "the approval issue links the diff artifact, not the diff" "$steps | select(.name == \"Approve\") | .with[\"issue-body\"] | contains(\"steps.diff.outputs.artifact-url\")"
check "the key reaches only the Diff and Upgrade steps" \
  "([$steps | select(tostring | test(\"secrets\\\\.autoglue-api-key\")) | .name] | join(\",\")) == \"Diff,Upgrade\""
check "the key appears nowhere outside those steps" \
  "(del(.jobs.captain-upgrade.steps) | tostring | test(\"secrets\\\\.autoglue-api-key\") | not)"
check "steps run with pipefail (shell: bash)" ".jobs.captain-upgrade.defaults.run.shell == \"bash\" and ([$steps | select(has(\"shell\"))] | length == 0)"
check "Upgrade execs docker" "$steps | select(.name == \"Upgrade\") | .run | contains(\"exec \$RUN \")"
job_perms=$(yq -o json -I0 '.jobs.captain-upgrade.permissions' "$wf")
ct=$(yq -o json -I0 '.on.workflow_dispatch.inputs.cluster-type | {"options": .options, "default": .default}' "$root/examples/captain-upgrade.yml")
passed=$(yq '.jobs.captain-upgrade.with.cluster-type' "$root/examples/captain-upgrade.yml")
# shellcheck disable=SC2016 # a literal GitHub expression
if [ "$ct" = '{"options":["choose-one","gluekube","aws-eks"],"default":null}' ] && [ "$passed" = '${{ inputs.cluster-type }}' ]; then
  echo "ok   the example asks for cluster-type, placeholder first, no default, and passes it on"
else echo "FAIL the example's cluster-type input is $ct, passed as $passed"; fails=$((fails + 1)); fi
example_perms=$(yq -o json -I0 '.permissions' "$root/examples/captain-upgrade.yml")
if [ "$job_perms" = "$example_perms" ]; then echo "ok   the example caller grants the job's permissions"
else echo "FAIL the example caller grants $example_perms, the job asks for $job_perms"; fails=$((fails + 1)); fi

if [ "$fails" -gt 0 ]; then echo "$fails failed"; exit 1; fi
echo "all passed"
