#!/bin/sh
# Puts the control plane secret that came back with the contextgw database into the Secret SECRET_NAME, so the gateway and the
# restored control plane agree on it. Nothing to do when restore.sh made no patch.
set -eu
WORK=${WORK:-/work}
f="$WORK/control-plane-secret.json"
if [ ! -s "$f" ]; then echo "the control plane secret is unchanged"; exit 0; fi
sa=/var/run/secrets/kubernetes.io/serviceaccount
curl -fsS -o /dev/null --cacert "$sa/ca.crt" -H "Authorization: Bearer $(cat "$sa/token")" \
  -H 'Content-Type: application/merge-patch+json' -X PATCH --data-binary "@$f" \
  "https://kubernetes.default.svc/api/v1/namespaces/$NAMESPACE/secrets/$SECRET_NAME"
echo "the control plane secret is back from the backup"
