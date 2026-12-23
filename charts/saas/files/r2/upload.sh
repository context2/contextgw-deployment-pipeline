#!/bin/sh
# Copies the volumes in VOLUMES ("dir=prefix" pairs) to their prefixes, then the dumps of $WORK/dump to postgres/dumps/<ts>/,
# then writes postgres/latest.txt, and last deletes dumps older than KEEP_DAYS. latest.txt only names a complete run.
set -eu
WORK=${WORK:-/work}
B="r2:$BUCKET"
status=0
ts=$(cat "$WORK/ts")
for pair in ${VOLUMES:-}; do
  dir=${pair%%=*} prefix=${pair#*=}
  if [ -z "$(find "$dir" -mindepth 1 -maxdepth 1 ! -name lost+found | head -n 1)" ]; then
    # an empty volume never wipes a prefix that has objects
    if [ -n "$(rclone lsf --max-depth 1 "$B/$prefix/" 2>/dev/null || true)" ]; then echo "$dir is empty and $prefix/ is not: skipped"; status=1; fi
    continue
  fi
  # the gateway's cache/ holds downloaded models, fetched again on a new server
  rclone sync "$dir" "$B/$prefix" --exclude '/cache/**' --exclude '/lost+found/**'
  echo "synced $dir to $prefix/"
done
rclone copy "$WORK/dump" "$B/postgres/dumps/$ts"
echo "$ts" | rclone rcat "$B/postgres/latest.txt"
echo "dumps uploaded to postgres/dumps/$ts/, postgres/latest.txt is $ts"
rclone delete --min-age "${KEEP_DAYS:-7}d" "$B/postgres/dumps"
exit "$status"
