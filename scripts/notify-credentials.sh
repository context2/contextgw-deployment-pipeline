#!/usr/bin/env bash
# Sends the logins of a deployed SaaS to a Google Chat space through its incoming webhook. The values are read from the cluster's
# Secrets and go only to the webhook: they are masked in the job log and never printed.
# usage: scripts/notify-credentials.sh [namespace]
#   GOOGLE_WEBHOOK   the space's webhook URL; unset, nothing is sent
#   DOMAIN_CONSOLE, DOMAIN_CONTROL, DOMAIN_THUNDERID, DOMAIN_OBS   the public names (defaults: the chart's)
set -euo pipefail
NS=${1:-saas}
if [ -z "${GOOGLE_WEBHOOK:-}" ]; then
  echo "GOOGLE_WEBHOOK is not set: the logins are not sent"
  exit 0
fi

# one value of a Secret, decoded; empty when the Secret or the key is not there
val() { kubectl -n "$NS" get secret "$1" -o "jsonpath={.data.$2}" 2>/dev/null | base64 -d 2>/dev/null || true; }
mask() { [ -z "${GITHUB_ACTIONS:-}" ] || for v in "$@"; do [ -z "$v" ] || echo "::add-mask::$v"; done; }

thunder_user="admin"
thunder_pass=$(val thunderid-admin password)
[ -n "$thunder_pass" ] || thunder_pass=$(val thunderid-admin-credentials admin-password)
oo_user=$(val contextgw-openobserve ZO_ROOT_USER_EMAIL)
oo_pass=$(val contextgw-openobserve ZO_ROOT_USER_PASSWORD)
control=$(val contextgw-control CONTROL_PLANE_SECRET)
pg_pass=$(val contextgw-db postgres-password)
mask "$thunder_pass" "$oo_pass" "$control" "$pg_pass"

export NS thunder_user thunder_pass oo_user oo_pass control pg_pass
export CONSOLE=${DOMAIN_CONSOLE:-console.cxt2.xyz} CONTROL=${DOMAIN_CONTROL:-control.cxt2.xyz}
export THUNDER=${DOMAIN_THUNDERID:-thunderid.cxt2.xyz} OBS=${DOMAIN_OBS:-obs.cxt2.xyz}
export HOST_NOTE="${GITHUB_REPOSITORY:-contextgw-deployment-pipeline}"

body=$(python3 - <<'PY'
import json, os
e = os.environ.get
def line(label, value):
    return f"{label}: {value}" if value else f"{label}: (not set)"
text = "\n".join([
    f"*Context Gateway deployed* (namespace {e('NS')})",
    "",
    "*ThunderID* (users and sign-in)",
    f"https://{e('THUNDER')}/console",
    line("user", e("thunder_user")), line("password", e("thunder_pass")),
    "",
    "*Control plane*",
    f"https://{e('CONTROL')}",
    "Sign in with the ThunderID admin login above. The first person to sign in becomes the admin; add others to the groups cp-admin or cp-viewer in ThunderID.",
    "",
    "*Gateway console*",
    f"https://{e('CONSOLE')}/console",
    line("control secret (the control plane signs with it)", e("control")),
    "",
    "*OpenObserve* (logs, traces, metrics)",
    f"https://{e('OBS')}",
    line("user", e("oo_user")), line("password", e("oo_pass")),
    "",
    "*PostgreSQL*",
    line("postgres password (in the cluster, not public)", e("pg_pass")),
])
print(json.dumps({"text": text}))
PY
)
code=$(printf '%s' "$body" | curl -sS -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json; charset=UTF-8' \
  --data-binary @- "$GOOGLE_WEBHOOK" || true)
if [ "$code" = 200 ]; then
  echo "the logins were sent to the chat space"
else
  echo "the chat space did not accept the logins (HTTP $code)" >&2
  exit 1
fi
