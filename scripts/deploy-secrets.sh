#!/usr/bin/env bash
# Makes the Secrets the SaaS needs from environment variables (a GitHub environment's secrets), and writes a values file that
# names the ones that exist. A Secret whose variable is not set is skipped: the chart then runs without that feature.
# usage: scripts/deploy-secrets.sh <namespace> <values file to write>
#
#   RESEND_API_KEY                                    mail over Resend
#   CP_SECRET_KEY                                     a Fernet key that encrypts the gateways' secrets at rest
#   STRIPE_SECRET_KEY                                 invoices in Stripe
#   TYPESAFE_API_KEY                                  the gateway's intelligence provider
#   THUNDER_ADMIN_PASSWORD                            ThunderID's first admin password (otherwise it is generated)
#   R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY, R2_ACCOUNT_ID   Cloudflare R2: the durable copy of the data, in the Secret r2-credentials
#   R2_BUCKET                                         the bucket (default contextgw)
#   R2_MODE                                           sync (default): local disk, copied to R2 on a schedule; mount: live R2 mounts
#   R2_SYNC_SCHEDULE                                  sync mode's cron schedule (default every 15 minutes)
#   R2_ENDPOINT, R2_REGION                            default R2's endpoint for R2_ACCOUNT_ID and region auto; the CI test sets them
#   DB_DSN                                            optional; both the gateway and the control plane use it (otherwise postgres-0, database contextgw)
#   GHCR_USER, GHCR_TOKEN                             to pull private images from ghcr.io
set -euo pipefail

NS=${1:?namespace}
OUT=${2:?values file}
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

# the lines under each top-level key; each key is written once, since a values file keeps only the last of a repeated key
gateway="" controlplane="" thunderid="" thunderdeploy="" storage=""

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
if secret contextgw-cp-encryption CP_SECRET_KEY; then
  controlplane+=$'  encryption: {existingSecret: contextgw-cp-encryption}\n'
fi
if STRIPE_KEY=${STRIPE_SECRET_KEY:-} && CP_STRIPE_KEY=$STRIPE_KEY secret contextgw-cp-stripe CP_STRIPE_KEY; then
  controlplane+=$'  stripe: {existingSecret: contextgw-cp-stripe}\n'
fi
# the gateway's intelligence provider key
if secret contextgw-extra TYPESAFE_API_KEY; then
  gateway+=$'  extraEnvFrom: [contextgw-extra]\n  config:\n    intelligence: {enabled: true, provider: {type: typesafe, api_key: "env:TYPESAFE_API_KEY"}}\n'
fi
if THUNDER_PASSWORD=${THUNDER_ADMIN_PASSWORD:-} && password=$THUNDER_PASSWORD secret thunderid-admin password; then
  thunderid+=$'  setup:\n    admin: {passwordRef: {name: thunderid-admin, key: password}}\n'
fi
if [ -n "${R2_ACCESS_KEY_ID:-}" ] && [ -n "${R2_SECRET_ACCESS_KEY:-}" ] && [ -n "${R2_ACCOUNT_ID:-}" ]; then
  case ${R2_MODE:-sync} in
    mount)
      # every volume is a prefix in the bucket: postgres/, gateway/, openobserve/, thunder/certs/, thunder/secrets/
      storage+="  r2: {enabled: true, mode: mount, bucket: \"${R2_BUCKET:-contextgw}\"}"$'\n'
      gateway+=$'  persistence: {accessMode: ReadWriteMany}\n'
      thunderid+=$'  certs: {persistence: {storageClass: r2-static}}\n  secrets: {persistence: {storageClass: r2-static}}\n'
      thunderdeploy+=$'    securityContext: {enableFsGroup: false}\n'
      ;;
    sync)
      # the data stays on the node's disk; the CronJob r2-sync copies it to the bucket, a fresh install restores from it
      secret r2-credentials R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY
      r2="enabled: true, mode: sync, bucket: \"${R2_BUCKET:-contextgw}\", accountId: \"$R2_ACCOUNT_ID\", credentials: r2-credentials"
      [ -z "${R2_ENDPOINT:-}" ] || r2+=", endpoint: \"$R2_ENDPOINT\""
      [ -z "${R2_REGION:-}" ] || r2+=", region: \"$R2_REGION\""
      [ -z "${R2_SYNC_SCHEDULE:-}" ] || r2+=", sync: {schedule: \"$R2_SYNC_SCHEDULE\"}"
      storage+="  r2: {$r2}"$'\n'
      ;;
    *) echo "R2_MODE is sync or mount, not ${R2_MODE}" >&2; exit 1 ;;
  esac
fi
if gateway_dsn=${DB_DSN:-} && [ -n "$gateway_dsn" ]; then
  kubectl -n "$NS" create secret generic contextgw-external-db --from-literal=gateway-dsn="$gateway_dsn" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "secret contextgw-external-db"
  gateway+=$'  database: {existingSecret: contextgw-external-db}\n'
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
} > "$OUT"
echo "values written to $OUT:"; cat "$OUT"
