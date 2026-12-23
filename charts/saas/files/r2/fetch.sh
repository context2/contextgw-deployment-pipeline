#!/bin/sh
# Downloads the dumps postgres/latest.txt names into $WORK/dump and writes the timestamp to $WORK/ts.
# No latest.txt in the bucket: nothing is downloaded and $WORK/ts is not written.
set -eu
WORK=${WORK:-/work}
B="r2:$BUCKET"
mkdir -p "$WORK/dump"
rc=0
list=$(rclone lsf --files-only --max-depth 1 "$B/postgres/") || rc=$?
case $rc in
  0) ;;
  3) list="" ;;
  *) echo "cannot list postgres/ in the bucket"; exit 1 ;;
esac
if ! printf '%s\n' "$list" | grep -qx 'latest.txt'; then echo "no backup in the bucket: nothing to restore"; exit 0; fi
ts=$(rclone cat "$B/postgres/latest.txt" | tr -d '[:space:]')
[ -n "$ts" ] || { echo "postgres/latest.txt is empty"; exit 1; }
rclone copy "$B/postgres/dumps/$ts" "$WORK/dump"
[ -n "$(find "$WORK/dump" -name '*.dump' | head -n 1)" ] || { echo "postgres/dumps/$ts/ has no dumps"; exit 1; }
echo "$ts" > "$WORK/ts"
echo "downloaded the backup $ts: $(cd "$WORK/dump" && echo *)"
