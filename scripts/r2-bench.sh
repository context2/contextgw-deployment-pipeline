#!/usr/bin/env bash
# Measures PostgreSQL on the bucket against the same image on the node's disk, with pgbench. It reports; it does not pass or fail.
# usage: scripts/r2-bench.sh <namespace>
set -uo pipefail
NS=${1:-saas}
k() { kubectl -n "$NS" "$@"; }
SCALE=${BENCH_SCALE:-5}
SECONDS_RUN=${BENCH_SECONDS:-30}

bench() {
  local pod=$1 user=$2 start
  k exec "$pod" -- sh -c "dropdb -U $user --if-exists bench; createdb -U $user bench" || return 1
  start=$(date +%s)
  k exec "$pod" -- pgbench -U "$user" -i -q -s "$SCALE" bench >/dev/null 2>&1 || { echo "  pgbench -i failed on $pod"; return 1; }
  echo "  load of scale $SCALE: $(( $(date +%s) - start ))s"
  k exec "$pod" -- pgbench -U "$user" -c 4 -j 2 -T "$SECONDS_RUN" bench 2>&1 | grep -E 'tps|latency average|failed'
}

echo "== PostgreSQL on the bucket (postgres-0)"
bench postgres-0 postgres
k exec postgres-0 -- dropdb -U postgres --if-exists bench

echo "== The same image on the node's disk (a throwaway pod)"
k run pg-local-disk --image=pgvector/pgvector:pg17 --restart=Never --env=POSTGRES_HOST_AUTH_METHOD=trust >/dev/null
k wait --for=condition=Ready pod/pg-local-disk --timeout=180s >/dev/null
for _ in $(seq 1 30); do k exec pg-local-disk -- pg_isready -U postgres -h 127.0.0.1 >/dev/null 2>&1 && break; sleep 2; done
sleep 5
bench pg-local-disk postgres
k delete pod pg-local-disk --wait=false >/dev/null
