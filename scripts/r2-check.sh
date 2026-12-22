#!/usr/bin/env bash
# Checks an install in R2 mode: every claim on its fixed prefix in the bucket, the files there, and PostgreSQL working on it.
# The first run writes a row; a run with "again" (after a restart or an upgrade) must find that row.
# usage: scripts/r2-check.sh <namespace> first|again   (S3_ENDPOINT, R2_BUCKET and the AWS_* keys reach the bucket)
set -uo pipefail
NS=${1:-saas}
RUN=${2:-first}
BUCKET=${R2_BUCKET:-contextgw}
CLASS=r2-static
pass=0 fail=0
ok()  { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1: $2"; fi; }
section() { printf '\n== %s\n' "$1"; }
k() { kubectl -n "$NS" "$@"; }
s3() { aws --endpoint-url "$S3_ENDPOINT" s3 "$@"; }
# how many keys under a path match a pattern; counted, since grep -q would cut the listing short and fail it under pipefail
keys() { s3 ls "s3://$BUCKET/$1" --recursive | grep -Ec "${2:-.}"; }
psqlc() { k exec postgres-0 -c postgres -- psql -U postgres -d contextgw -v ON_ERROR_STOP=1 -tAc "$1"; }
ok200() { [ "$(curl -ksS -o /dev/null -w '%{http_code}' --resolve "$1:443:127.0.0.1" "https://$1$2" 2>/dev/null)" = 200 ]; }
wait_for() { for _ in $(seq 1 "$(($1 / 3))"); do eval "$2" >/dev/null 2>&1 && return 0; sleep 3; done; return 1; }

section "Every claim is on its own prefix in the bucket"
for row in data-postgres-0:postgres:postgres contextgw-data:gateway:gateway data-openobserve-0:openobserve:openobserve \
  thunderid-certs-pvc:thunderid-certs:thunder/certs thunderid-secrets-pvc:thunderid-secrets:thunder/secrets; do
  IFS=: read -r claim name prefix <<< "$row"
  pv="contextgw-$NS-r2-$name"
  check "$claim is Bound to $pv" "[ \"\$(k get pvc $claim -o jsonpath='{.status.phase}/{.spec.volumeName}')\" = Bound/$pv ]"
  check "$pv is $BUCKET/$prefix through the S3 driver" "[ \"\$(kubectl get pv $pv -o jsonpath='{.spec.csi.driver} {.spec.csi.volumeHandle}')\" = 'ru.yandex.s3.csi $BUCKET/$prefix' ]"
done
check "no claim on any other class" "[ -z \"\$(k get pvc -o json | jq -r '.items[]|select(.spec.storageClassName!=\"$CLASS\")|.metadata.name')\" ]"
check "no local-path volume in the cluster" "[ \"\$(kubectl get pv -o json | jq '[.items[]|select(.spec.storageClassName==\"local-path\" or .spec.local!=null or .spec.hostPath!=null)]|length')\" = 0 ]"
check "PostgreSQL's data directory is a FUSE mount" "k exec postgres-0 -c postgres -- grep -q ' /var/lib/postgresql/data fuse' /proc/mounts"

section "The pods"
check "postgres-0 is ready" "k wait --for=condition=Ready pod/postgres-0 --timeout=300s"
check "the gateway is ready" "k rollout status deploy/contextgw --timeout=300s"
check "ThunderID is ready" "k rollout status deploy/thunderid-deployment --timeout=300s"
check "OpenObserve is ready" "k rollout status sts/openobserve --timeout=300s"
check "the control plane is ready" "k rollout status deploy/contextgw-cp --timeout=300s"
check "console.cxt2.xyz reaches the gateway" "wait_for 120 'ok200 console.cxt2.xyz /cx/v1/health/ready'"
check "thunder.cxt2.xyz reaches ThunderID" "wait_for 120 'ok200 thunder.cxt2.xyz /health/readiness'"
check "control.cxt2.xyz reaches the control plane" "wait_for 120 'ok200 control.cxt2.xyz /healthz'"

section "PostgreSQL on the bucket"
check "the control plane's table CP_STATE answers" "psqlc 'select count(*) from \"CP_STATE\"' | grep -Eq '^[0-9]+$'"
if [ "$RUN" = first ]; then
  check "a row is written" "psqlc \"create table if not exists r2_probe (id int primary key, note text); insert into r2_probe values (1, 'written before the restart') on conflict do nothing\""
  check "a checkpoint flushes it" "psqlc 'checkpoint'"
fi
check "the row is there" "[ \"\$(psqlc 'select note from r2_probe where id = 1')\" = 'written before the restart' ]"
check "no fsync, rename or PANIC error in PostgreSQL's log" "! k logs postgres-0 -c postgres | grep -Ei 'PANIC|could not fsync|could not rename|could not link|Input/output error|Operation not supported'"

section "The files are in the bucket"
for prefix in postgres gateway openobserve thunder/certs thunder/secrets; do
  check "objects under $prefix/" "[ \"\$(keys $prefix/)\" -gt 0 ]"
done
check "PostgreSQL's PG_VERSION is in the bucket" "[ \"\$(keys postgres/pgdata/PG_VERSION)\" = 1 ]"
check "its WAL is in the bucket" "[ \"\$(keys postgres/pgdata/pg_wal/ '[0-9A-F]{24}$')\" -gt 0 ]"
check "ThunderID's keys are in the bucket" "[ \"\$(keys thunder/certs/ '\\.key$')\" -gt 0 ]"
check "ThunderID's direct auth secret is in the bucket" "[ \"\$(keys thunder/secrets/ 'direct_auth_secret$')\" = 1 ]"
for prefix in postgres gateway openobserve thunder/certs thunder/secrets; do
  printf '  %-18s %s\n' "$prefix/" "$(s3 ls "s3://$BUCKET/$prefix/" --recursive --summarize | grep -E 'Total (Objects|Size)' | tr -s ' ' | tr '\n' ' ')"
done

printf '\n%s passed, %s failed\n' "$pass" "$fail"
if [ "$fail" -ne 0 ]; then
  kubectl get pods,pvc,pv -A -o wide 2>&1 | tail -60
  k logs postgres-0 -c postgres --tail=80 2>&1 || true
  exit 1
fi
