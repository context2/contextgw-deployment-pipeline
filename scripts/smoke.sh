#!/usr/bin/env bash
# A quick check of a live install: every pod is ready, every service is a ClusterIP, and the three services are healthy.
# usage: scripts/smoke.sh [namespace]
set -euo pipefail
NS=${1:-saas}
kubectl -n "$NS" wait --for=condition=Ready pod --all --timeout=300s
bad=$(kubectl -n "$NS" get svc -o json | jq -r '.items[]|select(.spec.type!="ClusterIP")|.metadata.name')
[ -z "$bad" ] || { echo "not ClusterIP: $bad"; exit 1; }
probe() { # service port path
  kubectl -n "$NS" run "smoke-$1" --rm -i --restart=Never --image=curlimages/curl:8.11.1 --quiet -- \
    curl -fsS -o /dev/null -w "$1 %{http_code}\n" "http://$1:$2$3"
}
probe contextgw 8080 /cx/v1/health/ready
if kubectl -n "$NS" get svc contextgw-cp >/dev/null 2>&1; then probe contextgw-cp 8200 /healthz; else echo 'the control plane is not installed: no sign-in is set yet'; fi
probe thunderid 8090 /health/readiness
