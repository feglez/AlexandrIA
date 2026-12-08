#!/usr/bin/env bash
# The drift experiment of README section 11, on the lab environment: Terraform
# finds the changes made by hand with kubectl and undoes them, and then the
# lab is destroyed.
#
#   terraform/drift-experiment.sh <log-folder>
#
# 1. Desired state: "terraform apply" creates the lab, and "terraform plan"
#    finds nothing to change.
# 2. Drift: kubectl opens observer's internal port 8001 to every pod, by
#    removing the sources of the policy rule that lets only watchman in, and
#    scales watchman down to 0 replicas.
# 3. Observation: "terraform plan" reports both changes.
# 4. Reconciliation: "terraform apply" undoes them, and "terraform plan"
#    finds nothing to change again.
# 5. Teardown: "terraform destroy" removes the lab, and a destroy of prod is
#    refused by its guard (README 10.6).
#
# In phases 1, 2 and 4, a busybox pod in the default namespace, where no
# policy applies, tries observer's port 8001: closed, open, closed.
#
# Each phase is printed and saved to <log-folder>/<n>-<phase>.txt, without
# colours and with the tailnet's name replaced by <tailnet>, and the script
# waits for Enter after each one, so that a screenshot can be taken.
# "terraform apply" and "terraform destroy" ask for confirmation as usual. The
# lab must not exist when the script starts. Exits 1 if any result differs
# from what is expected.
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <log-folder>" >&2
  exit 2
fi
mkdir -p -- "$1"
logs=$(cd -- "$1" && pwd)
cd -- "$(dirname -- "$0")"

context=alexandria
apps=alexandria-lab
image=busybox:1.38.0
observer_host=observer.$apps.svc.cluster.local
observer_port=8001

log=/dev/null    # the current phase's log
raw=$(mktemp)    # the last command's output, as printed
status=0         # the last command's exit code
unexpected=0     # results that differ from what is expected
finished=false

on_exit() {
  rm -f -- "$raw"
  if [[ $finished != true ]]; then
    echo "Stopped before the end. If the lab exists, remove it from the lab workspace with" >&2
    echo "terraform -chdir=terraform destroy" >&2
  fi
}
trap on_exit EXIT

# Appends its input to the log without colours and without the tailnet's
# name, which "terraform destroy" prints with the Ingress's status.
save() {
  sed -E 's/\x1b\[[0-9;]*m//g; s/[a-z0-9-]+\.ts\.net/<tailnet>.ts.net/g' >>"$log"
}

# say TEXT: prints a line and saves it.
say() {
  printf '%s\n' "$*"
  printf '%s\n' "$*" | save
}

# The command as it would be typed: arguments with characters that the shell
# treats specially are put in single quotes.
quote() {
  local arg words=()
  for arg in "$@"; do
    if [[ $arg =~ ^[A-Za-z0-9_./:=,@+-]+$ ]]; then
      words+=("$arg")
    else
      words+=("'$arg'")
    fi
  done
  printf '%s' "${words[*]}"
}

# capture COMMAND...: runs the command and sets status to its exit code. The
# output goes to the terminal as it comes, since terraform's confirmation
# prompt ends without a newline and nothing may hold it back, and into the
# log once the command has finished.
capture() {
  status=0
  "$@" 2>&1 | tee -- "$raw" || status=${PIPESTATUS[0]}
  save <"$raw"
}

# run COMMAND...: shows the command after a "$" and runs it with capture.
run() {
  say "\$ $(quote "$@")"
  capture "$@"
}

# expect WHAT GOT WANTED: says whether a result is the expected one, and
# counts it if not.
expect() {
  if [[ $2 == "$3" ]]; then
    say "-> $1: $2, as expected"
  else
    say "-> $1: $2, but $3 was expected"
    unexpected=$((unexpected + 1))
  fi
}

# Stops the script if the last command failed.
require() {
  if ((status != 0)); then
    say "-> exit code $status: the experiment stops here"
    exit 1
  fi
}

# phase N NAME TITLE: starts a phase and its log, <n>-<name>.txt.
phase() {
  log=$logs/$1-$2.txt
  : >"$log"
  echo
  say "=== Phase $1 of 5: $3 ==="
}

pause() {
  read -r -p "Take the screenshot, then press Enter "
}

# The reach check's pod script: tries the port until the result is the
# expected one, at most 10 times (a changed policy takes a moment to apply),
# and prints the last result and the number of tries. It starts by reading a
# line from stdin, which kubectl only delivers once it is attached: anything
# printed before that would be lost.
# shellcheck disable=SC2016 # expanded by the pod's shell, not here
in_pod='
read -r ready
want=$1 host=$2 port=$3 tries=0
while :; do
  tries=$((tries + 1))
  if nc -z -w 3 "$host" "$port" 2>/dev/null; then got=open; else got=closed; fi
  if [ "$got" = "$want" ] || [ "$tries" -ge 10 ]; then break; fi
  sleep 2
done
echo "$got $tries"'

# Small requests and limits, as every container on the cluster has (the
# default namespace has no LimitRange to give them), and no service account
# token. A strategic merge keeps the container that kubectl run generates.
overrides='{"apiVersion":"v1","spec":{"automountServiceAccountToken":false,"containers":[{"name":"reach-check","resources":{"requests":{"cpu":"10m","memory":"16Mi"},"limits":{"cpu":"100m","memory":"64Mi"}}}]}}'

# reach_check EXPECTED: a short-lived pod in the default namespace tries
# observer's internal port. EXPECTED is "open" or "closed".
reach_check() {
  local want=$1 pod=reach-check output result got tries
  say "Reach check: a pod in the default namespace runs nc -z -w 3 $observer_host $observer_port"

  # A pod left behind by an interrupted run would block the name.
  kubectl --context "$context" -n default delete pod "$pod" --ignore-not-found --wait >/dev/null

  output=$(kubectl --context "$context" -n default run "$pod" \
    --image="$image" --restart=Never --rm -i --quiet --pod-running-timeout=2m \
    --override-type=strategic --overrides="$overrides" \
    --command -- sh -c "$in_pod" sh "$want" "$observer_host" "$observer_port" \
    <<<attached 2>&1) || true
  result=$(grep -E '^(open|closed) [0-9]+$' <<<"$output" || true)
  if [[ -z $result ]]; then
    say "kubectl said: ${output:-nothing}"
    result="no-answer 0"
  fi
  read -r got tries <<<"$result"
  if ((tries > 1)); then
    say "(after $tries tries)"
  fi
  expect "observer's port $observer_port from the default namespace" "$got" "$want"
}

# Shows the rule of observer's policy for port 8001: its first ingress rule,
# since the network module writes the rules between workloads before the one
# for the ingress proxies.
show_observer_rule() {
  run kubectl --context "$context" -n "$apps" get networkpolicy observer \
    -o 'jsonpath={.spec.ingress[0]}{"\n"}'
}

# The plan of a destroy of prod lists every object of prod: only its summary
# and the guard's error are shown.
plan_destroy_prod() {
  terraform plan -destroy -input=false 2>&1 | sed -n '/Plan:/p; /╷/,$p'
  return "${PIPESTATUS[0]}"
}

# --- 1. Desired state ------------------------------------------------------

phase 1 desired-state "desired state"
say "Started $(date -u '+%Y-%m-%d %H:%M UTC')"
run terraform workspace select lab
require
if [[ -n $(terraform state list) ]]; then
  say "The lab already exists: destroy it first with terraform -chdir=terraform destroy"
  exit 1
fi

run terraform apply
require
run terraform plan -detailed-exitcode -input=false
expect "exit code" "$status" 0
run kubectl --context "$context" -n "$apps" get deployments,networkpolicies
show_observer_rule
reach_check closed
pause

# --- 2. Drift --------------------------------------------------------------

phase 2 drift "drift, changes made by hand with kubectl"
# The "test" makes the patch fail, changing nothing, unless the first ingress
# rule is the one for port 8001.
run kubectl --context "$context" -n "$apps" patch networkpolicy observer --type=json \
  -p '[{"op":"test","path":"/spec/ingress/0/ports/0/port","value":8001},{"op":"remove","path":"/spec/ingress/0/from"}]'
require
run kubectl --context "$context" -n "$apps" scale deployment watchman --replicas=0
require
show_observer_rule
reach_check open
run kubectl --context "$context" -n "$apps" get deployments
pause

# --- 3. Observation --------------------------------------------------------

phase 3 observation "observation, terraform plan finds the drift"
run terraform plan -detailed-exitcode -input=false
expect "exit code" "$status" 2
pause

# --- 4. Reconciliation -----------------------------------------------------

phase 4 reconciliation "reconciliation, terraform apply undoes the drift"
run terraform apply
require
run terraform plan -detailed-exitcode -input=false
expect "exit code" "$status" 0
run kubectl --context "$context" -n "$apps" get deployments
show_observer_rule
reach_check closed
pause

# --- 5. Teardown -----------------------------------------------------------

phase 5 teardown "teardown, terraform destroy removes the lab"
run terraform destroy
require
run kubectl --context "$context" get namespaces
run terraform state list
expect "objects in the lab's state" "$(grep -c . "$raw" || true)" 0
run kubectl --context "$context" -n tailscale get statefulsets -L tailscale.com/parent-resource-ns
expect "ingress proxies of the lab" \
  "$(kubectl --context "$context" -n tailscale get statefulsets \
    -l tailscale.com/parent-resource-ns="$apps" -o name | grep -c . || true)" 0

say "A destroy of prod is refused by its guard, before anything is deleted:"
run terraform workspace select prod
require
say "\$ terraform plan -destroy -input=false 2>&1 | sed -n '/Plan:/p; /╷/,\$p'"
capture plan_destroy_prod
expect "exit code" "$status" 1
refused=no
if grep -q 'Instance cannot be destroyed' "$raw"; then
  refused=yes
fi
expect "refused by the guard" "$refused" yes
run kubectl --context "$context" -n alexandria get deployments
pause

finished=true
echo
if ((unexpected > 0)); then
  echo "$unexpected results were not as expected: see the logs in $logs" >&2
  exit 1
fi
echo "Every result was as expected. The logs are in $logs"
