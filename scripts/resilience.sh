#!/usr/bin/env bash
# Deletes the gateway pod and checks that the gateway Service answers again within a budget. CI only: it refuses to run
# unless on a GitHub-hosted runner whose cluster's API server is on the runner itself (the K3s job), so never on production.
# usage: scripts/resilience.sh [namespace] [budget seconds, default 300]
set -uo pipefail
NS=${1:-saas}
BUDGET=${2:-300}
PORT=18480

# shellcheck source=scripts/lib/checks.sh
. "$(dirname "$0")/lib/checks.sh"
k() { kubectl -n "$NS" "$@"; }

server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
if [ "${CI:-}" != true ] || [ "${RUNNER_ENVIRONMENT:-}" != github-hosted ] || ! [[ "$server" =~ ^https://(127\.0\.0\.1|localhost)(:[0-9]+)?$ ]]; then
  echo "refusing: this check deletes the gateway pod, and runs only in CI against a local cluster (server: $server)" >&2
  exit 2
fi

ready_pods() { k get pods -l app.kubernetes.io/name=contextgw -o json | jq -r '.items[]|select(.metadata.deletionTimestamp==null)|select(any(.status.conditions[]?; .type=="Ready" and .status=="True"))|.metadata.name'; }
answers() {
  kubectl -n "$NS" port-forward svc/gateway "$PORT:8080" >/dev/null 2>&1 &
  local pf=$! code=000
  for _ in 1 2 3 4 5; do
    code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "http://127.0.0.1:$PORT/cx/v1/health/ready" 2>/dev/null) && [ "$code" = 200 ] && break
    sleep 1
  done
  kill "$pf" 2>/dev/null
  [ "$code" = 200 ]
}

section "The gateway comes back after its pod is deleted"
check "the gateway is ready before" "k rollout status deploy/gateway --timeout=300s"
old=$(ready_pods | head -1)
if [ -z "$old" ]; then bad "a ready gateway pod to delete"; exit 1; fi
start=$(date +%s)
k delete pod "$old" --wait=false >/dev/null
back=""
while [ $(( $(date +%s) - start )) -lt "$BUDGET" ]; do
  if [ -n "$(ready_pods | grep -vx "$old")" ] && answers; then
    back=$(( $(date +%s) - start ))
    break
  fi
  sleep 2
done
if [ -n "$back" ]; then
  ok "the gateway Service answers again ${back}s after the pod was deleted (budget ${BUDGET}s)"
  [ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "gateway pod deleted and serving again in ${back}s" >> "$GITHUB_STEP_SUMMARY"
else
  bad "the gateway Service answers again within ${BUDGET}s after the pod was deleted"
  k get pods -l app.kubernetes.io/name=contextgw -o wide
  k logs deploy/gateway --tail=40 2>&1 | tail -40
fi

printf '\n%s passed, %s failed, %s skipped\n' "$pass" "$fail" "$skipped"
[ "$fail" -eq 0 ]
