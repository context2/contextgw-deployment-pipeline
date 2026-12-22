#!/usr/bin/env bash
# Makes the Secrets the SaaS needs from environment variables (a GitHub environment's secrets), and writes a values file that
# names the ones that exist. A Secret whose variable is not set is skipped: the chart then runs without that feature.
# usage: scripts/deploy-secrets.sh <namespace> <values file to write>
#
#   SENDPULSE_SMTP_USER, SENDPULSE_SMTP_PASSWORD      mail over SendPulse SMTP
#   SENDPULSE_API_ID, SENDPULSE_API_SECRET            optional: the REST API, for the api transport and delivery status
#   CP_OIDC_CLIENT_SECRET, CP_SESSION_SECRET          the control plane's sign-in (ThunderID)
#   CP_IDP_CLIENT_SECRET                              the control plane's ThunderID client for the Users page (client credentials)
#   CP_SECRET_KEY                                     a Fernet key that encrypts the gateways' secrets at rest
#   STRIPE_SECRET_KEY                                 invoices in Stripe
#   TYPESAFE_API_KEY                                  the gateway's intelligence provider
#   THUNDER_ADMIN_PASSWORD                            ThunderID's first admin password (otherwise it is generated)
#   R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY, R2_ACCOUNT_ID   Cloudflare R2: the gateway's data volume lives there (storage class r2)
#   DB_DSN                                      the PostgreSQL (with pgvector) both the gateway and the control plane use: one DSN for both
#   GHCR_USER, GHCR_TOKEN                             to pull private images from ghcr.io
set -euo pipefail

NS=${1:?namespace}
OUT=${2:?values file}
: > "$OUT"
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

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

if SENDPULSE_SMTP_USER_set=${SENDPULSE_SMTP_USER:-} && [ -n "$SENDPULSE_SMTP_USER_set" ] && [ -n "${SENDPULSE_SMTP_PASSWORD:-}" ]; then
  CP_SMTP_USER=$SENDPULSE_SMTP_USER CP_SMTP_PASSWORD=$SENDPULSE_SMTP_PASSWORD CP_SENDPULSE_ID=${SENDPULSE_API_ID:-} CP_SENDPULSE_SECRET=${SENDPULSE_API_SECRET:-} \
    secret sendpulse CP_SMTP_USER CP_SMTP_PASSWORD CP_SENDPULSE_ID CP_SENDPULSE_SECRET
  printf 'controlPlane:\n  mail: {existingSecret: sendpulse}\n' >> "$OUT"
fi
if secret contextgw-cp-auth CP_OIDC_CLIENT_SECRET CP_SESSION_SECRET; then
  printf 'controlPlane:\n  auth: {disabled: false, existingSecret: contextgw-cp-auth}\n' >> "$OUT"
fi
if secret contextgw-cp-idp CP_IDP_CLIENT_SECRET; then
  printf 'controlPlane:\n  idp: {existingSecret: contextgw-cp-idp}\n' >> "$OUT"
fi
if secret contextgw-cp-encryption CP_SECRET_KEY; then
  printf 'controlPlane:\n  encryption: {existingSecret: contextgw-cp-encryption}\n' >> "$OUT"
fi
if STRIPE_KEY=${STRIPE_SECRET_KEY:-} && CP_STRIPE_KEY=$STRIPE_KEY secret contextgw-cp-stripe CP_STRIPE_KEY; then
  printf 'controlPlane:\n  stripe: {existingSecret: contextgw-cp-stripe}\n' >> "$OUT"
fi
if secret contextgw-extra TYPESAFE_API_KEY; then
  # the intelligence provider, which reads its key from this variable
  printf 'gateway:\n  extraEnvFrom: [contextgw-extra]\n  config:\n    intelligence: {enabled: true, provider: {type: typesafe, api_key: "env:TYPESAFE_API_KEY"}}\n' >> "$OUT"
fi
if THUNDER_PASSWORD=${THUNDER_ADMIN_PASSWORD:-} && password=$THUNDER_PASSWORD secret thunderid-admin password; then
  printf 'thunderid:\n  setup:\n    admin: {passwordRef: {name: thunderid-admin, key: password}}\n' >> "$OUT"
fi
if [ -n "${R2_ACCESS_KEY_ID:-}" ] && [ -n "${R2_SECRET_ACCESS_KEY:-}" ] && [ -n "${R2_ACCOUNT_ID:-}" ]; then
  # the gateway's files go to R2, shared by every replica; PostgreSQL and OpenObserve need a real file system and stay on local-path
  printf 'gateway:\n  persistence: {storageClass: r2, accessMode: ReadWriteMany}\n' >> "$OUT"
fi
if gateway_dsn=${DB_DSN:-} && [ -n "$gateway_dsn" ]; then
  kubectl -n "$NS" create secret generic contextgw-external-db --from-literal=gateway-dsn="$gateway_dsn" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "secret contextgw-external-db"
  printf 'gateway:\n  database: {existingSecret: contextgw-external-db}\n' >> "$OUT"
fi
if [ -n "${GHCR_TOKEN:-}" ]; then
  kubectl -n "$NS" create secret docker-registry ghcr-pull --docker-server=ghcr.io --docker-username="${GHCR_USER:-token}" --docker-password="$GHCR_TOKEN" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "secret ghcr-pull"
  printf 'gateway:\n  imagePullSecrets: [{name: ghcr-pull}]\ncontrolPlane:\n  imagePullSecrets: [{name: ghcr-pull}]\nthunderid:\n  deployment:\n    image: {imagePullSecret: ghcr-pull}\n' >> "$OUT"
fi
echo "values written to $OUT:"; cat "$OUT"
