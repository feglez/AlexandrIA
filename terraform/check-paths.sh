#!/usr/bin/env bash
# Checks the NetworkPolicies of an environment from inside the cluster: the
# paths they allow must work and a few others must be refused. Run it after
# every fresh "terraform apply": on K3s, policies can leave new pods without
# their rules (K3s issue 15039), and then an allowed path is refused.
#
#   terraform/check-paths.sh <apps-namespace> <data-namespace>
#   terraform/check-paths.sh alexandria-lab alexandria-lab-data
#
# For each source, a short-lived busybox pod in the apps namespace carries the
# workload's name label, so the policies treat it as that workload, and
# part-of=path-check, so it never becomes an endpoint of the workload's
# Service. It tries every destination with "nc -z", and the script compares
# what happened with what was expected. Exits 1 if anything differs.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 <apps-namespace> <data-namespace>" >&2
  exit 2
fi
apps=$1
data=$2

context=alexandria
image=busybox:1.38.0
failures=0

# Runs in the probe pod and prints one line per destination given as an
# argument: "<host>:<port> open" or "<host>:<port> closed". It starts with a
# line from stdin, which kubectl only delivers once it is attached: anything
# printed before that would be lost.
# shellcheck disable=SC2016 # expanded by the pod's shell, not here
in_pod='
read -r ready
for target in "$@"; do
  if nc -z -w 3 "${target%:*}" "${target##*:}" 2>/dev/null; then
    echo "$target open"
  else
    echo "$target closed"
  fi
done'

# probe SOURCE HOST:PORT=EXPECTED...
# EXPECTED is "open" (the connection must work) or "closed" (it must fail).
probe() {
  local source=$1
  shift
  local pod="path-check-$source"
  local targets=() check target expected got output

  for check in "$@"; do
    targets+=("${check%=*}")
  done

  # A pod left behind by an interrupted run would block the name.
  kubectl --context "$context" -n "$apps" delete pod "$pod" \
    --ignore-not-found --wait >/dev/null

  # Any error of kubectl shows up as missing lines below.
  output=$(kubectl --context "$context" -n "$apps" run "$pod" \
    --image="$image" --restart=Never --rm -i --quiet \
    --pod-running-timeout=2m \
    --labels="app.kubernetes.io/name=$source,app.kubernetes.io/part-of=path-check" \
    --command -- sh -c "$in_pod" sh "${targets[@]}" <<<attached 2>&1) || true

  for check in "$@"; do
    target=${check%=*}
    expected=${check##*=}
    got=$(awk -v target="$target" '$1 == target { print $2 }' <<<"$output")
    if [[ $got == "$expected" ]]; then
      printf 'ok    %-19s -> %-36s %s\n' "$source" "${target/.svc.cluster.local/}" "$expected"
    else
      printf 'FAIL  %-19s -> %-36s expected %s, got %s\n' \
        "$source" "${target/.svc.cluster.local/}" "$expected" "${got:-no answer}"
      failures=$((failures + 1))
    fi
  done
  if [[ -z $output ]] || ! grep -qE ' (open|closed)$' <<<"$output"; then
    echo "      kubectl said: ${output:-nothing}"
  fi
}

postgres="postgres.$data.svc.cluster.local:5432"
redis="redis.$data.svc.cluster.local:6379"
nextcloud="nextcloud.$apps.svc.cluster.local:80"
watchman_internal="watchman.$apps.svc.cluster.local:8001"
observer_internal="observer.$apps.svc.cluster.local:8001"
ollama="ollama.$apps.svc.cluster.local:11434"
# Only Ollama may reach the Internet, to download its model.
internet="registry.ollama.ai:443"

# Ollama runs only in the environments that have the language model.
llm=false
if kubectl --context "$context" -n "$apps" get service ollama >/dev/null 2>&1; then
  llm=true
  echo "Ollama runs in $apps: its paths are checked too"
else
  echo "No Ollama in $apps: its paths are not checked"
fi

echo "Each workload reaches what it uses (open) and is refused a few other paths (closed)"
probe nextcloud "$postgres=open" "$redis=open" "$internet=closed"
probe nextcloud-cron "$postgres=open" "$redis=open" "$watchman_internal=open"
probe nextcloud-webhooks "$postgres=open" "$redis=open" "$watchman_internal=open"
probe bootstrap "$nextcloud=open" "$postgres=closed" "$redis=closed"
probe watchman "$nextcloud=open" "$observer_internal=open" "$postgres=open" "$redis=open" \
  "$internet=closed"
librarian=("$nextcloud=open" "$postgres=open" "$redis=open" "$observer_internal=closed")
if [[ $llm == true ]]; then
  librarian+=("$ollama=open")
fi
probe librarian "${librarian[@]}"
probe observer "$nextcloud=open" "$postgres=open" "$redis=open" "$watchman_internal=closed"
if [[ $llm == true ]]; then
  probe ollama "$internet=open"
  probe ollama-pull "$ollama=open"
fi

echo "A pod that is none of the workloads reaches nothing"
probe path-check "$nextcloud=closed" "$postgres=closed" "$redis=closed"

if ((failures > 0)); then
  echo "$failures unexpected results" >&2
  exit 1
fi
echo "Every path is as expected"
