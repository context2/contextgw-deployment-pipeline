#!/usr/bin/env bash
# Makes the Secrets the SaaS needs from environment variables (a GitHub environment's secrets), and writes a values file that
# names the ones that exist. A Secret whose variable is not set is skipped: the chart then runs without that feature.
# usage: scripts/deploy-secrets.sh <namespace> <values file to write>
#
#   RESEND_API_KEY                                    mail over Resend
#   CP_SECRET_KEY                                     a Fernet key that encrypts the gateways' secrets at rest
#   STRIPE_SECRET_KEY                                 Stripe: subscriptions, the billing portal and invoices (a test or live key)
#   STRIPE_WEBHOOK_SECRET                             optional; only for a webhook endpoint made by hand in Stripe, otherwise the
#                                                     control plane registers its own at https://<control>/api/public/stripe/webhook
#   TYPESAFE_API_KEY                                  the gateway's intelligence provider
#   THUNDER_ADMIN_PASSWORD                            ThunderID's first admin password (otherwise it is generated)
#   R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY, R2_ACCOUNT_ID   Cloudflare R2: every volume lives in the bucket, one prefix each
#   R2_BUCKET                                         the bucket (default contextgw)
#   DB_DSN                                            optional; both the gateway and the control plane use it (otherwise postgres-0, database contextgw)
#   GHCR_USER, GHCR_TOKEN                             to pull private images from ghcr.io
set -euo pipefail

NS=${1:?namespace}
OUT=${2:?values file}
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

# the lines under each top-level key; each key is written once, since a values file keeps only the last of a repeated key
gateway="" controlplane="" thunderid="" thunderdeploy="" storage="" postgres="" openobserve=""

# a Secret from the variables that are set; the names of the keys are the variables'
secret() {
  local name=$1; shift
  local args=() have=0 var
  for var in "$@"; do
    if [ -n "${!var:-}" ]; then args+=(--from-literal="$var=${!var}"); have=1; fi
  done
  [ "$have" = 1 ] || return 1
  kubectl -n "$NS" create secret generic "$name" "${args[@]}" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "secret $name"
}

if RESEND_API_KEY=${RESEND_API_KEY:-} && secret resend RESEND_API_KEY; then
  controlplane+=$'  mail: {existingSecret: resend}\n'
fi
if secret control-encryption CP_SECRET_KEY; then
  controlplane+=$'  encryption: {existingSecret: control-encryption}\n'
fi
# the webhook secret goes in the same Secret, and only with a key: without one there is no billing to sign for
if [ -n "${STRIPE_SECRET_KEY:-}" ] && CP_STRIPE_KEY=$STRIPE_SECRET_KEY CP_STRIPE_WEBHOOK_SECRET=${STRIPE_WEBHOOK_SECRET:-} \
    secret control-stripe CP_STRIPE_KEY CP_STRIPE_WEBHOOK_SECRET; then
  controlplane+=$'  stripe: {existingSecret: control-stripe}\n'
fi
# the gateway's intelligence provider key
if secret gateway-extra TYPESAFE_API_KEY; then
  gateway+=$'  extraEnvFrom: [gateway-extra]\n  config:\n    intelligence: {enabled: true, provider: {type: typesafe, api_key: "env:TYPESAFE_API_KEY"}}\n'
fi
if THUNDER_PASSWORD=${THUNDER_ADMIN_PASSWORD:-} && password=$THUNDER_PASSWORD secret thunderid-admin password; then
  thunderid+=$'  setup:\n    admin: {passwordRef: {name: thunderid-admin, key: password}}\n'
fi
if [ -n "${R2_ACCESS_KEY_ID:-}" ] && [ -n "${R2_SECRET_ACCESS_KEY:-}" ] && [ -n "${R2_ACCOUNT_ID:-}" ]; then
  # these volumes are prefixes in the bucket: gateway/, openobserve/, thunder/certs/, thunder/secrets/; PostgreSQL stays on the local disk
  storage+="  r2: {enabled: true, bucket: \"${R2_BUCKET:-contextgw}\"}"$'\n'
  # a bucket needs no big volumes: 3Gi for the gateway, 5Gi for OpenObserve
  storage+=$'  gateway: {size: 3Gi}\n  openobserve: {size: 5Gi}\n'
  gateway+=$'  persistence: {accessMode: ReadWriteMany, size: 3Gi}\n'
  openobserve+=$'  persistence: {size: 5Gi}\n'
  thunderid+=$'  certs: {persistence: {storageClass: r2-static}}\n  secrets: {persistence: {storageClass: r2-static}}\n'
  thunderdeploy+=$'    securityContext: {enableFsGroup: false}\n'
fi
if gateway_dsn=${DB_DSN:-} && [ -n "$gateway_dsn" ]; then
  kubectl -n "$NS" create secret generic external-database --from-literal=gateway-dsn="$gateway_dsn" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "secret external-database"
  gateway+=$'  database: {existingSecret: external-database}\n'
fi
if [ -n "${GHCR_TOKEN:-}" ]; then
  kubectl -n "$NS" create secret docker-registry ghcr-pull --docker-server=ghcr.io --docker-username="${GHCR_USER:-token}" --docker-password="$GHCR_TOKEN" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "secret ghcr-pull"
  gateway+=$'  imagePullSecrets: [{name: ghcr-pull}]\n'
  controlplane+=$'  imagePullSecrets: [{name: ghcr-pull}]\n'
  thunderdeploy+=$'    image: {imagePullSecret: ghcr-pull}\n'
fi

[ -z "$thunderdeploy" ] || thunderid+="  deployment:"$'\n'"$thunderdeploy"
{
  [ -z "$storage" ] || printf 'storage:\n%s' "$storage"
  [ -z "$gateway" ] || printf 'gateway:\n%s' "$gateway"
  [ -z "$controlplane" ] || printf 'controlPlane:\n%s' "$controlplane"
  [ -z "$thunderid" ] || printf 'thunderid:\n%s' "$thunderid"
  [ -z "$postgres" ] || printf 'postgres:\n%s' "$postgres"
  [ -z "$openobserve" ] || printf 'openobserve:\n%s' "$openobserve"
} > "$OUT"
echo "values written to $OUT:"; cat "$OUT"
