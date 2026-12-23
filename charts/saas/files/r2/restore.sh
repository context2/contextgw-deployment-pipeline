#!/bin/sh
# Restores each database in DATABASES that has no tables from the dumps fetch.sh downloaded; a database with tables is never touched.
# The roles already exist, so pg_restore as postgres gives every object back to the role that owned it.
# When contextgw is restored and its control plane secret came with it, $WORK/control-plane-secret.json is the patch for that Secret.
set -eu
WORK=${WORK:-/work}
[ -s "$WORK/ts" ] || { echo "no backup: nothing to restore"; exit 0; }
ts=$(cat "$WORK/ts")
until pg_isready -U postgres -q; do sleep 2; done
for db in $DATABASES; do
  f="$WORK/dump/$db.dump"
  [ -f "$f" ] || { echo "$db: not in the backup $ts"; continue; }
  n=$(psql -U postgres -d "$db" -v ON_ERROR_STOP=1 -tAc "select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace where c.relkind in ('r', 'p') and n.nspname not in ('pg_catalog', 'information_schema') and n.nspname !~ '^pg_toast'")
  if [ "$n" != 0 ]; then echo "$db: has $n tables, left alone"; continue; fi
  pg_restore -U postgres -d "$db" --single-transaction --exit-on-error "$f"
  echo "$db: restored from $ts"
  if [ "$db" = contextgw ] && [ -s "$WORK/dump/control-plane-secret" ] && [ -n "${CONTROL_SECRET_KEY:-}" ]; then
    printf '{"data":{"%s":"%s"}}' "$CONTROL_SECRET_KEY" "$(base64 < "$WORK/dump/control-plane-secret" | tr -d '\n')" > "$WORK/control-plane-secret.json"
  fi
done
