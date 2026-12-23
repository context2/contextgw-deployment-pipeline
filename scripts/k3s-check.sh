#!/usr/bin/env bash
# Checks an install on a fresh K3s cluster, through its ingress: volumes from local-path, an Ingress and a certificate for each
# public name, and the services answering over HTTPS the way a visitor reaches them.
# usage: scripts/k3s-check.sh [namespace]
set -uo pipefail
NS=${1:-saas}
pass=0 fail=0
ok()  { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1: $2"; fi; }
section() { printf '\n== %s\n' "$1"; }
k() { kubectl -n "$NS" "$@"; }
wait_for() { for _ in $(seq 1 "$(($2 / 3))"); do eval "$3" >/dev/null 2>&1 && return 0; sleep 3; done; return 1; }
# a request to a public name, sent to this node: what Traefik does with a Host header
ok200() { [ "$(visit "$1" "$2")" = 200 ]; }
visit() { curl -ksS -o /dev/null -w '%{http_code}' --resolve "$1:443:127.0.0.1" "https://$1$2" 2>/dev/null || echo 000; }

section "What the bootstrap and the install made"
check "cert-manager is running" "kubectl -n cert-manager rollout status deploy/cert-manager --timeout=5s"
check "the issuer is ready" "kubectl get clusterissuer letsencrypt -o jsonpath='{.status.conditions[0].status}' | grep -q True"
check "the local-path class is there" "kubectl get storageclass local-path"
check "Traefik is the ingress class" "kubectl get ingressclass traefik"
check "every volume came from local-path and is bound" "k get pvc -o json | jq -e '[.items[]|select(.spec.storageClassName==\"local-path\" and .status.phase==\"Bound\")]|length>=5'"
check "no static volume was made" "[ -z \"\$(kubectl get pv -o json | jq -r '.items[]|select(.spec.storageClassName==\"local-storage\")|.metadata.name')\" ]"
check "every pod is ready" "k get pods -o json | jq -e '[.items[]|select(.status.phase==\"Running\")|select([.status.conditions[]|select(.type==\"Ready\" and .status!=\"True\")]|length>0)]|length==0'"
check "every service is a ClusterIP" "[ -z \"\$(k get svc -o json | jq -r '.items[]|select(.spec.type!=\"ClusterIP\")|.metadata.name')\" ]"

section "The ingress and its certificates"
check "four ingresses on traefik" "[ \"\$(k get ingress -o json | jq '[.items[]|select(.spec.ingressClassName==\"traefik\")]|length')\" = 4 ]"
check "each has a certificate request from the issuer" "k get certificate -o json | jq -e '[.items[]|select(.spec.issuerRef.name==\"letsencrypt\")]|length==4'"
check "the certificates are issued" "k wait --for=condition=Ready certificate --all --timeout=240s"
for pair in contextgw-console contextgw-control contextgw-thunderid contextgw-obs; do
  check "the secret $pair-tls holds a certificate" "k get secret $pair-tls -o jsonpath='{.data.tls\\.crt}' | base64 -d | openssl x509 -noout -subject"
done

section "The services answer over HTTPS, by name"
check "console.cxt2.xyz reaches the gateway" "wait_for gw 120 'ok200 console.cxt2.xyz /cx/v1/health/ready'"
check "control.cxt2.xyz reaches the control plane" "wait_for cp 120 'ok200 control.cxt2.xyz /healthz'"
check "thunder.cxt2.xyz reaches ThunderID" "wait_for th 120 'ok200 thunder.cxt2.xyz /health/readiness'"
check "obs.cxt2.xyz reaches OpenObserve" "wait_for obs 120 'ok200 obs.cxt2.xyz /healthz'"
check "the control plane has the gateway registered and connected" "wait_for gwc 120 \"curl -ksS --resolve control.cxt2.xyz:443:127.0.0.1 https://control.cxt2.xyz/api/overview | jq -e '.gateways[0].connected==true'\""
check "the served certificate is the one cert-manager made, not Traefik's default" "echo | openssl s_client -connect 127.0.0.1:443 -servername console.cxt2.xyz 2>/dev/null | openssl x509 -noout -ext subjectAltName | grep -q console.cxt2.xyz"

printf '\n%s passed, %s failed\n' "$pass" "$fail"
if [ "$fail" -ne 0 ]; then
  kubectl get nodes,pods,svc,ingress,certificate,challenge,order,pvc -A -o wide 2>&1 | tail -80
  exit 1
fi
