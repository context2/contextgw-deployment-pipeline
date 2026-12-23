#!/bin/sh
# usage: restore-files.sh <dir> <prefix> [<dir> <prefix> ...]
# Copies each prefix in the bucket into its directory when the directory is empty; a directory with files is never touched.
set -eu
B="r2:$BUCKET"
while [ $# -ge 2 ]; do
  dir=$1 prefix=$2
  shift 2
  if [ -n "$(find "$dir" -mindepth 1 -maxdepth 1 ! -name lost+found | head -n 1)" ]; then echo "$dir has files: left alone"; continue; fi
  rc=0
  list=$(rclone lsf --max-depth 1 "$B/$prefix/") || rc=$?
  case $rc in
    0) ;;
    3) list="" ;;
    *) echo "cannot list $prefix/ in the bucket"; exit 1 ;;
  esac
  if [ -z "$list" ]; then echo "$prefix/ is empty in the bucket: nothing to restore into $dir"; continue; fi
  rclone copy "$B/$prefix" "$dir"
  find "$dir" -mindepth 1 -exec chmod go-rwx {} +
  echo "$dir restored from $prefix/"
done
