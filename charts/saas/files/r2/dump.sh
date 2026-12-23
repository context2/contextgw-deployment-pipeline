#!/bin/sh
# Dumps each database in DATABASES with pg_dump -Fc into $WORK/dump, and names the run with a UTC timestamp in $WORK/ts.
# PGHOST and PGPASSWORD reach PostgreSQL as postgres; CONTROL_PLANE_SECRET, when set, is kept with the dumps.
set -eu
WORK=${WORK:-/work}
ts=$(date -u +%Y%m%dT%H%M%SZ)
rm -rf "$WORK/dump" && mkdir -p "$WORK/dump"
for db in $DATABASES; do
  pg_dump -U postgres -Fc -d "$db" -f "$WORK/dump/$db.dump"
  echo "dumped $db"
done
# the gateways' secret the control plane keeps in its database; it must come back with that database
[ -z "${CONTROL_PLANE_SECRET:-}" ] || printf '%s' "$CONTROL_PLANE_SECRET" > "$WORK/dump/control-plane-secret"
echo "$ts" > "$WORK/ts"
