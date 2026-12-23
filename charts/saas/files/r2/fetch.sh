#!/bin/sh
# Downloads the dumps postgres/latest.txt names into $WORK/dump and writes the timestamp to $WORK/ts.
# No latest.txt in the bucket: nothing is downloaded and $WORK/ts is not written.
set -eu
WORK=${WORK:-/work}
B="r2:$BUCKET"
mkdir -p "$WORK/dump"
rc=0
ts=$(rclone cat "$B/postgres/latest.txt" 2>"$WORK/err") || rc=$?
case $rc in
  0) ;;
  3|4) echo "no backup in the bucket: nothing to restore"; exit 0 ;;
  *) cat "$WORK/err"; exit 1 ;;
esac
ts=$(echo "$ts" | tr -d '[:space:]')
[ -n "$ts" ] || { echo "postgres/latest.txt is empty"; exit 1; }
rclone copy "$B/postgres/dumps/$ts" "$WORK/dump"
echo "$ts" > "$WORK/ts"
echo "downloaded the backup $ts: $(ls "$WORK/dump" | tr '\n' ' ')"
