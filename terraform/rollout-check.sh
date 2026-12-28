#!/usr/bin/env bash
# Counts the requests that fail while a new image rolls out (README section
# 10.8). It asks watchman, librarian and observer for something through the
# environment's address, about five times a second each, as the members do.
# Start it before "terraform apply" and stop it afterwards.
#
#   terraform/rollout-check.sh <apps-namespace> [seconds]
#   terraform/rollout-check.sh alexandria-lab
#
# It runs for the given seconds, or until Ctrl-C (or a SIGTERM). The address
# comes from the selected Terraform workspace, which must be the one of the
# namespace, and is never printed. The requests only read, so they leave no
# event, submission or usage behind. alice's and carol's passwords are read
# from the namespace's Secret.
#
# Prints a line for each answer that is not a 200, with the time, the service
# and the status (000 when there was no answer within 10 seconds), and at the
# end the requests and failures of each service. Exits 1 if any failed.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 || ! ${2:-1} =~ ^[1-9][0-9]*$ ]]; then
  echo "Usage: $0 <apps-namespace> [seconds]" >&2
  exit 2
fi
apps=$1
seconds=${2:-}
cd -- "$(dirname -- "$0")"

context=alexandria
pause=0.05     # between two requests to the same service
timeout=10     # seconds for a request to be answered

if [[ $(terraform output -raw apps_namespace) != "$apps" ]]; then
  echo "The selected Terraform workspace is not the one of $apps" >&2
  exit 2
fi
url=$(terraform output -raw url)

# password KEY: a demo account's password, from the namespace's Secret.
password() {
  kubectl --context "$context" -n "$apps" get secret nextcloud -o "jsonpath={.data.$1}" | base64 -d
}
alice=$(password DEMO_ALICE_PASSWORD)
carol=$(password DEMO_CAROL_PASSWORD)

# The lab's certificate comes from Let's Encrypt's staging environment.
insecure=()
if [[ $apps == *-lab ]]; then
  insecure=(--insecure)
fi

# Each service's request: the account, its password and the path.
services=(watchman librarian observer)
declare -A user=([watchman]=alice [librarian]=carol [observer]=alice)
declare -A secret=([watchman]=$alice [librarian]=$carol [observer]=$alice)
declare -A path=(
  [watchman]="/api/v1/submissions?limit=1"
  [librarian]="/api/v1/documents?limit=1"
  [observer]="/api/v1/quotas/alice"
)

# request SERVICE TIMEOUT: prints the status of one request, over a new
# connection. The address and the password go through stdin, so they are never
# on a command line, and curl's messages, which quote the address, are
# dropped.
request() {
  curl --silent --output /dev/null --write-out '%{http_code}' --max-time "$2" \
    "${insecure[@]}" --config - 2>/dev/null <<CONFIG || true
url = "$url${path[$1]}"
user = "${user[$1]}:${secret[$1]}"
CONFIG
}

# One request to each service first. A wrong password repeated five times a
# second would make Nextcloud slow down every login, and the first request to
# a new address waits for its certificate.
for service in "${services[@]}"; do
  status=$(request "$service" 60)
  if [[ $status != 200 ]]; then
    echo "$service answered $status before the check started: nothing was measured" >&2
    exit 1
  fi
done

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# watch SERVICE: asks the service until the file "stop" appears, and leaves
# its number of requests and failures in a file. Ctrl-C reaches every process
# of the script, so the loop ignores the signals, and curl with it: it
# finishes the request in hand and stops when the file is there.
watch() {
  trap '' INT TERM
  local service=$1 requests=0 failures=0 status
  while [[ ! -e $work/stop ]]; do
    status=$(request "$service" "$timeout")
    requests=$((requests + 1))
    if [[ $status != 200 ]]; then
      failures=$((failures + 1))
      printf '%s  %-9s  %s\n' "$(date +%T)" "$service" "$status"
    fi
    sleep "$pause"
  done
  echo "$requests $failures" >"$work/$service"
}

# Ctrl-C and SIGTERM stop the loops through the file.
trap 'touch "$work/stop"' INT TERM
echo "$(date +%T)  started${seconds:+, for $seconds seconds}"
pids=()
for service in "${services[@]}"; do
  watch "$service" &
  pids+=("$!")
done
if [[ -n $seconds ]]; then
  # A signal ends the wait, and the time that is left does not matter then.
  sleep "$seconds" &
  timer=$!
  wait "$timer" || true
  kill "$timer" 2>/dev/null || true
  touch "$work/stop"
fi
# A signal also interrupts this wait, so it is repeated until the loops end.
for pid in "${pids[@]}"; do
  while kill -0 "$pid" 2>/dev/null; do
    wait "$pid" || true
  done
done
echo "$(date +%T)  stopped"

failed=0
for service in "${services[@]}"; do
  read -r requests failures <"$work/$service"
  printf '%-9s  %6d requests  %4d failed\n' "$service" "$requests" "$failures"
  failed=$((failed + failures))
done
if ((failed > 0)); then
  exit 1
fi
