#!/usr/bin/env bash
# Runs the workflow's LIB (taken from the workflow file itself) against stand-ins for the tools it calls.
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

# Stand-ins: log every call; exit codes come from STUB_<sub>_<cmd> (e.g. STUB_crds_check=1), stdout from OUT_...,
# stderr from ERR_....
for b in gluekube-ssh captain-utils helm kubectl docker aws; do
  cat >"$work/bin/$b" <<'EOF'
#!/usr/bin/env bash
name=$(basename "$0")
stdin=""; [ -t 0 ] || stdin=$(cat)
echo "$name $* | stdin=${stdin:+set} key_env=${AUTOGLUE_API_KEY:+set}${AWS_SECRET_ACCESS_KEY:+aws}" >>"$CALLS"
var=STUB_$(printf %s "${1}_${2:-}" | tr -c "A-Za-z0-9_" _)
err=ERR_${var#STUB_}; [ -z "${!err:-}" ] || echo "${!err}" >&2
out=OUT_${var#STUB_}; [ -z "${!out:-}" ] || printf '%b\n' "${!out}"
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

mkdir -p "$work/captain/terraform/kubernetes"
main_tf="$work/captain/terraform/kubernetes/main.tf"
cat >"$main_tf" <<'EOF'
module "captain" {
  # region = "commented-out"
  region               = "eu-west-1"
  iam_role_to_assume   = "arn:aws:iam::111122223333:role/glueops-captain-role"
  iam_role_external_id = "00000000-0000-0000-0000-000000000000"
  node_pools = [{ "name" : "a", "spot" : false }]
}
EOF
# In sync Calico: the diff ends in exit 2, because the command stops where it would ask to confirm.
calico_ok=(STUB_aws_calico=2 OUT_aws_calico='{"changed": false}')
eks=(CLUSTER_TYPE=aws-eks "${calico_ok[@]}" AWS_ACCESS_KEY_ID=fake-id AWS_SECRET_ACCESS_KEY=fake-secret AWS_SESSION_TOKEN=fake-token)
# shellcheck disable=SC2016 # expands in the LIB shell
run "connect to EKS" 0 "${eks[@]}" -- 'connect; cat "$AWS_CONFIG_FILE"; captain-utils after connect'
expect "through the captain profile" '^aws eks update-kubeconfig --name captain-cluster --profile captain \|'
expect "the AWS keys are gone after connect" '^captain-utils after connect \| stdin= key_env=(set)?$'
for l in 'source_profile = hub' 'role_arn = arn:aws:iam::111122223333:role/glueops-captain-role' \
  'external_id = 00000000-0000-0000-0000-000000000000' 'region = eu-west-1' 'aws_session_token = fake-token'; do
  expect "the profiles have $l" "^$l\$" "$work/out"
done
refute "nothing of gluekube runs" 'gluekube-ssh'
run "EKS: AWS refuses" 1 "${eks[@]}" STUB_eks_update_kubeconfig=254 -- 'connect'
expect "it says what to check" '::error::Logged in to the hub, but could not reach captain-cluster in eu-west-1' "$work/out"
run "EKS report: the right cluster" 0 "${eks[@]}" OUT_get_values='captain_domain: nonprod.example.com' OUT_sts_get_caller_identity=the-role -- 'report 2>/dev/null'
expect "it shows the role" '^AWS role: the-role$' "$work/out"
expect "it shows the cluster's domain" '^Captain domain on the cluster: nonprod.example.com$' "$work/out"
refute "and no error" 'WRONG CLUSTER' "$work/out"
run "EKS report: another captain's cluster" 0 "${eks[@]}" OUT_get_values='captain_domain: other.example.com' -- 'report 2>/dev/null'
expect "it says so" '::error::WRONG CLUSTER.*other.example.com, not nonprod.example.com' "$work/out"
run "EKS report: no platform yet" 0 "${eks[@]}" STUB_get_values=1 -- 'report 2>/dev/null'
expect "the domain is unknown" 'on the cluster: unknown' "$work/out"
refute "which is not an error" 'WRONG CLUSTER' "$work/out"
sed -i '/iam_role_external_id/d' "$main_tf"
run "EKS: main.tf without the external ID" 1 "${eks[@]}" -- 'connect'
expect "it names what is needed" '::error::terraform/kubernetes/main.tf needs .*iam_role_external_id' "$work/out"
refute "and calls nothing" '^aws '
rm "$main_tf"
run "EKS: no main.tf" 1 "${eks[@]}" -- 'connect'
expect "it asks about gluekube" 'Is this a gluekube captain' "$work/out"
run "a gluekube report has no AWS part" 0 -- 'report 2>/dev/null'
refute "no aws call" '^aws '

run "an unknown cluster type fails" 1 CLUSTER_TYPE=kubeadm -- 'connect'
expect "it lists the options" "Pick a cluster-type: gluekube or aws-eks \\(got 'kubeadm'\\)" "$work/out"
run "the example's placeholder fails" 1 CLUSTER_TYPE=choose-one -- 'connect'
expect "it asks for a pick" "Pick a cluster-type: gluekube or aws-eks \\(got 'choose-one'\\)" "$work/out"

run "problems: everything is healthy" 0 \
  OUT_list__A='NAME\tNAMESPACE\tREVISION\tUPDATED\tSTATUS\tCHART\nargocd\tglueops-core\t1\tnow\tdeployed\targo-cd' \
  OUT_get_applications_argoproj_io='NAMESPACE  NAME  SYNC STATUS  HEALTH STATUS\nglueops-core  a  Synced  Healthy' \
  OUT_get_pods='NAMESPACE  NAME  READY  STATUS\nx  up  1/1  Running\nx  job  0/1  Completed' -- 'show_problems; show_lists'
expect "helm list -A --all (pending releases too)" '^helm list -A --all '
expect "the Argo CD applications" '^kubectl get applications.argoproj.io -A '
expect "pods in every namespace" '^kubectl get pods -A '
expect "it says how many were checked" '^All 2 pods are healthy$' "$work/out"
refute "and flags nothing" 'UNHEALTHY' "$work/out"
expect "the full lists follow" '^x  job  0/1  Completed$' "$work/out"
run "problems: only the unhealthy rows" 0 \
  OUT_list__A='NAME\tNAMESPACE\tREVISION\tUPDATED\tSTATUS\tCHART\nok\tx\t1\tnow\tdeployed\tc\nstuck\tx\t2\tnow\tpending-upgrade\tc' \
  OUT_get_applications_argoproj_io='NAMESPACE  NAME  SYNC STATUS  HEALTH STATUS\nx  good-app  Synced  Healthy\nx  bad-app  OutOfSync  Healthy\nx  slow-app  Synced  Progressing' \
  OUT_get_pods='NAMESPACE  NAME  READY  STATUS\nx  good-pod  1/1  Running\nx  unready-pod  0/1  Running\nx  crash-pod  0/1  CrashLoopBackOff\nx  ending-pod  1/1  Terminating' ERR_get_pods='E1223 memcache.go: noise' -- 'show_problems'
for n in 'stuck.*pending-upgrade' bad-app slow-app unready-pod crash-pod ending-pod; do expect "flags $n" "$n" "$work/out"; done
refute "leaves the healthy rows out" 'good-|^ok' "$work/out"
refute "kubectl's own messages don't shift the header" '^NAMESPACE' <(grep -A2 '^UNHEALTHY pods' "$work/out" | tail -1)
run "state never fails the run" 0 STUB_list__A=1 STUB_get_applications_argoproj_io=1 STUB_get_pods=1 STUB_versions_diff=1 -- 'show_versions; show_problems; show_lists'
expect "it warns instead" '::warning::could not list the applications' "$work/out"
refute "a failed read is not called healthy" 'are healthy' "$work/out"

run "report" 0 -- 'report 2>/dev/null'
expect "versions, problems, diffs, then the lists" '^VERSIONS PROBLEMS DIFF DIFF DIFF ALL ALL ALL $' <(sed -nE 's/^  (VERSIONS|PROBLEMS|DIFF|ALL)[: ].*/\1/p' "$work/out" | tr '\n' ' '; echo)
refute "a good connection is not reported as failed" 'Could not connect' "$work/out"
run "report: a failed diff still shows the rest, then fails" 1 STUB_argocd_diff=1 ERR_argocd_diff='the reason' -- 'report 2>/dev/null'
expect "the artifact has the reason" '^the reason$' "$work/out"
expect "the lists are there" '^  ALL releases$' "$work/out"
run "report: a failed connection stops it" 3 STUB_profile_add=3 -- 'report 2>/dev/null'
expect "the artifact says so" '^Could not connect to the cluster' "$work/out"
refute "nothing else ran" 'captain-utils|kubectl get'

run "diff all in sync" 0 -- 'show_diff'
expect "crds checked" '^captain-utils crds check --version v0.1.8'
expect "argocd diffed" '^captain-utils argocd diff --version 10.2.2'
expect "platform diffed" '^captain-utils platform diff --version v0.86.0'

refute "in sync: no crds apply" 'crds apply'

run "diff all, CRD drift is a result" 0 STUB_crds_check=1 STUB_crds_apply=2 \
  OUT_crds_apply='  1 new, 0 changed\n  migrate: labels are DROPPED\ndiff -u -N LIVE/v1.CustomResourceDefinition..foos.example.com MERGED/v1.CustomResourceDefinition..foos.example.com\n+spec: new' -- 'show_diff'
expect "the CRD changes come from apply without --yes" '^captain-utils crds apply --version v0.1.8 \|'
refute "a diff never says yes" '--yes'
expect "it keeps the warning about what the diff leaves out" '^  migrate: labels are DROPPED$' "$work/out"
expect "it names the CRD" '^  CustomResourceDefinition foos.example.com$' "$work/out"
expect "and shows its changes" '^\+spec: new$' "$work/out"
run "CRD drift without changes to show" 0 COMPONENT=crds STUB_crds_check=1 STUB_crds_apply=1 -- 'show_diff'
expect "it says so" '::warning::no line-by-line CRD changes' "$work/out"

run "objects are listed, then spaced out" 0 COMPONENT=argocd \
  OUT_argocd_diff='ns, a, ConfigMap (v1) has changed:\n  x (y) has changed: no\n- i: 1\n+ i: 2\nns, b, ConfigMap (v1) has been removed:\n- i: 1' -- 'show_diff'
expect "only object headers are listed" '^OBJECTS THAT CHANGE: 2$' "$work/out"
expect "a blank line and a rule before each object" '^2$' <(grep -A1 -E '^-{100}$' "$work/out" | grep -c '^ns, ')
expect "the diff is complete" '^\+ i: 2$' "$work/out"

run "diff all goes on past a failure, then fails" 1 STUB_crds_check=1 STUB_argocd_diff=2 -- 'show_diff'
expect "platform still diffed after argocd failed" '^captain-utils platform diff'
expect "the failure is reported" 'The argocd diff failed \(exit 2\)' "$work/out"

run "a failed CRD check fails the diff" 1 STUB_crds_check=2 -- 'show_diff'

run "diff one component" 0 COMPONENT=platform -- 'show_diff'
refute "only that component" 'crds check|argocd diff'

run "all on EKS starts with calico" 0 CLUSTER_TYPE=aws-eks "${calico_ok[@]}" -- 'show_diff'
expect "calico, crds, argocd, platform" '^calico crds argocd platform $' <(sed -nE 's/^  DIFF: ([a-z]+),.*/\1/p' "$work/out" | tr '\n' ' '; echo)
expect "the calico diff never says yes" '^captain-utils aws calico upgrade -o json \|'
run "all on gluekube has no calico" 0 -- 'show_diff'
refute "no calico call" 'calico'
run "calico changes" 0 COMPONENT=calico CLUSTER_TYPE=aws-eks STUB_aws_calico=2 \
  OUT_aws_calico='{"changed": true, "diff": "ns, op, Deployment (apps) has changed:\\n- image: old\\n+ image: new\\n"}' -- 'show_diff'
expect "it lists the objects" '^OBJECTS THAT CHANGE: 1$' "$work/out"
expect "and the diff" '^\+ image: new$' "$work/out"
expect "and what the diff leaves out" '^Not in this diff: the operator' "$work/out"
run "no calico release: nothing to approve" 1 COMPONENT=calico CLUSTER_TYPE=aws-eks STUB_aws_calico=2 OUT_aws_calico='{"changed": null}' -- 'show_diff'
expect "it says to install by hand" '::error::No Calico diff to approve' "$work/out"
run "the running calico version" 0 CLUSTER_TYPE=aws-eks OUT_get_installations_operator_tigera_io=v3.31.4 -- 'show_versions'
expect "it is read from the operator" '^Calico version the nodes run: v3.31.4$' "$work/out"
expect "from its status" "^kubectl get installations.operator.tigera.io default -o jsonpath=\{.status.calicoVersion\}"
run "a failed calico diff" 1 COMPONENT=calico CLUSTER_TYPE=aws-eks STUB_aws_calico=1 OUT_aws_calico='{"changed": null}' ERR_aws_calico='the reason' -- 'show_diff'
expect "it shows the reason" '^the reason$' "$work/out"
run "calico on gluekube" 1 COMPONENT=calico -- 'report 2>/dev/null'
expect "the artifact says why" '::error::calico is only for aws-eks, and this run is gluekube' "$work/out"
refute "and it never connects" 'gluekube-ssh'
run "calico health" 0 CLUSTER_TYPE=aws-eks OUT_get_tigerastatus='NAME  AVAILABLE  PROGRESSING  DEGRADED  SINCE\ncalico  True  True  False  1m\nippools  True  False  False  1m' -- 'show_problems'
expect "a rollout is flagged" '^UNHEALTHY Calico components:$' "$work/out"
expect "with its row" '^calico  True  True' "$work/out"
refute "not the healthy one" '^ippools' "$work/out"
run "upgrade calico" 0 COMPONENT=calico CLUSTER_TYPE=aws-eks -- 'upgrade; echo after-upgrade'
expect "it says yes" '^captain-utils aws calico upgrade --yes \|'
refute "calico is exec'd: no chart upgrade after it" '^captain-utils calico upgrade'
refute "calico is exec'd: nothing runs after it" 'after-upgrade' "$work/out"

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
check "the AWS logins export nothing to other steps" \
  "[$steps | select(.uses // \"\" | test(\"configure-aws-credentials\")) | .with | (.[\"output-env-credentials\"] == false and .[\"output-credentials\"] == true)] | (length == 2 and all)"
check "each step gets only the AWS keys of its own login" \
  "([$steps | select(tostring | test(\"steps\\\\.aws\\\\.outputs\")) | .name] | join(\",\")) == \"Diff\" and ([$steps | select(tostring | test(\"steps\\\\.aws-upgrade\\\\.outputs\")) | .name] | join(\",\")) == \"Upgrade\""
check "both AWS logins use the picked hub role" "[$steps | select(.uses // \"\" | test(\"configure-aws-credentials\")) | .with[\"role-to-assume\"] == \"\${{ env.AWS_HUB_ROLE }}\"] | (length == 2 and all)"
check "only aws-eks logs in to AWS" "$steps | select(.id == \"aws\") | .if == \"inputs.cluster-type == 'aws-eks'\""
check "the second AWS login needs an approval and aws-eks" "$steps | select(.id == \"aws-upgrade\") | .if == \"inputs.mode == 'upgrade' && steps.approve.outputs.approval-status == 'approved' && inputs.cluster-type == 'aws-eks'\""
check "a cancel while connecting stops the upgrade" "$steps | select(.name == \"Upgrade\") | .run | contains(\"trap \\\"exit 130\\\" INT; connect; upgrade'\")"
check "steps run with pipefail (shell: bash)" ".jobs.captain-upgrade.defaults.run.shell == \"bash\" and ([$steps | select(has(\"shell\"))] | length == 0)"
check "a failed or cancelled upgrade says what to do" "$steps | select(.name == \"Say what to do*\") | .if == \"always() && (steps.upgrade.outcome == 'failure' || steps.upgrade.outcome == 'cancelled')\""
check "the Diff step runs the report" "$steps | select(.name == \"Diff\") | .run | contains(\"; report'\")"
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
