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

echo "Allowed: the apps that use the data tier reach PostgreSQL and Redis"
for source in nextcloud nextcloud-cron nextcloud-webhooks watchman librarian observer; do
  probe "$source" "$postgres=open" "$redis=open"
done

echo "Denied: everything else"
probe bootstrap "$postgres=closed" "$redis=closed"
probe path-check "$postgres=closed" "$redis=closed"

if ((failures > 0)); then
  echo "$failures unexpected results" >&2
  exit 1
fi
echo "Every path is as expected"
