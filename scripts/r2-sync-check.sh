#!/usr/bin/env bash
# Checks an install in R2 sync mode, in three steps of one test:
#   backup    the data is on local-path; writes a row, a file and notes ThunderID's keys, runs the r2-sync job, checks the bucket
#   restored  after the release, the namespace and the volumes were deleted and the chart installed again: all of it is back
#   kept      after a reinstall onto volumes that still have data: the newer data is not overwritten by the backup
# usage: scripts/r2-sync-check.sh <namespace> backup|restored|kept <state dir>   (S3_ENDPOINT, R2_BUCKET and the AWS_* keys reach the bucket)
set -uo pipefail
NS=${1:-saas}
STEP=${2:-backup}
STATE=${3:-/tmp/r2-sync-state}
BUCKET=${R2_BUCKET:-contextgw}
DBS="contextgw configdb runtime_transient entitydb runtime_persistent"
mkdir -p "$STATE"
pass=0 fail=0
ok()  { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1: $2"; fi; }
section() { printf '\n== %s\n' "$1"; }
k() { kubectl -n "$NS" "$@"; }
s3() { aws --endpoint-url "$S3_ENDPOINT" s3 "$@"; }
keys() { s3 ls "s3://$BUCKET/$1" --recursive | grep -Ec "${2:-.}"; }
psqlc() { k exec postgres-0 -c postgres -- psql -U "${3:-postgres}" -d "${2:-contextgw}" -v ON_ERROR_STOP=1 -tAc "$1"; }
url() { curl -ksS --resolve "$1:443:127.0.0.1" "https://$1$2"; }
ok200() { [ "$(curl -ksS -o /dev/null -w '%{http_code}' --resolve "$1:443:127.0.0.1" "https://$1$2" 2>/dev/null)" = 200 ]; }
wait_for() { for _ in $(seq 1 "$(($1 / 3))"); do eval "$2" >/dev/null 2>&1 && return 0; sleep 3; done; return 1; }
thunder_key() { k exec deploy/thunderid-deployment -- cat /opt/thunderid/config/certs/signing.key | sha256sum | cut -d' ' -f1; }
jwks() { url thunder.cxt2.xyz /oauth2/jwks | jq -cS . | sha256sum | cut -d' ' -f1; }
cp_secret() { k get secret contextgw-control -o jsonpath='{.data.CONTROL_PLANE_SECRET}' | base64 -d | sha256sum | cut -d' ' -f1; }
gw_file() { k exec deploy/contextgw -c contextgw -- cat /data/r2-sync-probe.txt; }
token() {
  local secret
  secret=$(k get secret contextgw-cp-idp -o jsonpath='{.data.CP_IDP_CLIENT_SECRET}' | base64 -d)
  curl -ksS --resolve thunder.cxt2.xyz:443:127.0.0.1 -u "contextgw-control-users:$secret" -d grant_type=client_credentials \
    -d scope=system --data-urlencode resource=https://localhost:8090/mcp https://thunder.cxt2.xyz/oauth2/token > "$STATE/token.json"
  jq -e '.access_token | length > 0' "$STATE/token.json" || { cat "$STATE/token.json" >&2; return 1; }
}

section "The data is on the node's disk"
for claim in data-postgres-0 contextgw-data data-openobserve-0 thunderid-certs-pvc thunderid-secrets-pvc; do
  check "$claim is Bound on local-path" "[ \"\$(k get pvc $claim -o jsonpath='{.status.phase}/{.spec.storageClassName}')\" = Bound/local-path ]"
done
check "no CSI volume in the cluster" "[ \"\$(kubectl get pv -o json | jq '[.items[]|select(.spec.csi!=null)]|length')\" = 0 ]"
check "no static volume made by the chart" "[ -z \"\$(kubectl get pv -o name | grep -E 'contextgw-$NS-')\" ]"
check "no S3 CSI driver" "! kubectl get csidriver ru.yandex.s3.csi"
check "the CronJob r2-sync runs every 15 minutes, one at a time" "[ \"\$(k get cronjob r2-sync -o jsonpath='{.spec.schedule}/{.spec.concurrencyPolicy}')\" = '*/15 * * * */Forbid' ]"

section "The pods"
check "postgres-0 is ready" "k wait --for=condition=Ready pod/postgres-0 --timeout=300s"
check "the gateway is ready" "k rollout status deploy/contextgw --timeout=300s"
check "ThunderID is ready" "k rollout status deploy/thunderid-deployment --timeout=300s"
check "the control plane is ready" "k rollout status deploy/contextgw-cp --timeout=300s"
check "console.cxt2.xyz reaches the gateway" "wait_for 120 'ok200 console.cxt2.xyz /cx/v1/health/ready'"
check "thunder.cxt2.xyz reaches ThunderID" "wait_for 120 'ok200 thunder.cxt2.xyz /health/readiness'"
check "control.cxt2.xyz reaches the control plane" "wait_for 120 'ok200 control.cxt2.xyz /healthz'"
if token >/dev/null; then ok "ThunderID gives the control plane a token with its current client secret"; else bad "ThunderID refused the control plane token: $(head -c 300 "$STATE/token.json")"; fi

case $STEP in
backup)
  section "Known data"
  check "a row is written as contextgw" "psqlc \"create table r2_probe (id int primary key, note text); insert into r2_probe values (1, 'written before the backup')\" contextgw contextgw"
  check "a file is written into the gateway's volume" "k exec deploy/contextgw -c contextgw -- sh -c 'echo written before the backup > /data/r2-sync-probe.txt'"
  thunder_key > "$STATE/thunder-key"; jwks > "$STATE/jwks"; cp_secret > "$STATE/cp-secret"
  check "ThunderID's signing key is noted" "[ -n \"\$(cat $STATE/thunder-key)\" ] && [ \"\$(cat $STATE/thunder-key)\" != \"\$(printf '' | sha256sum | cut -d' ' -f1)\" ]"
  check "ThunderID's JWKS is noted" "url thunder.cxt2.xyz /oauth2/jwks | jq -e '.keys | length > 0'"

  section "The r2-sync job"
  k delete job r2-sync-check --ignore-not-found >/dev/null
  check "a job from the CronJob is made" "k create job --from=cronjob/r2-sync r2-sync-check"
  check "it completes" "k wait --for=condition=complete job/r2-sync-check --timeout=900s"
  k logs job/r2-sync-check --all-containers 2>&1 | sed 's/^/    /'

  section "The bucket"
  ts=$(s3 cp "s3://$BUCKET/postgres/latest.txt" - 2>/dev/null | tr -d '[:space:]')
  check "postgres/latest.txt names a run" "echo '$ts' | grep -Eq '^[0-9]{8}T[0-9]{6}Z$'"
  for db in $DBS; do
    check "postgres/dumps/$ts/$db.dump" "[ \"\$(keys postgres/dumps/$ts/$db.dump)\" = 1 ]"
  done
  check "the control plane secret is kept with the dumps" "[ \"\$(keys postgres/dumps/$ts/control-plane-secret)\" = 1 ]"
  check "gateway/r2-sync-probe.txt" "[ \"\$(keys gateway/r2-sync-probe.txt)\" = 1 ]"
  check "ThunderID's keys under thunder/certs/" "[ \"\$(keys thunder/certs/ '\\.key$')\" -gt 0 ]"
  check "ThunderID's direct auth secret under thunder/secrets/" "[ \"\$(keys thunder/secrets/ 'direct_auth_secret$')\" = 1 ]"
  check "the signing key in the bucket is the one ThunderID uses" "[ \"\$(s3 cp s3://$BUCKET/thunder/certs/signing.key - | sha256sum | cut -d' ' -f1)\" = \"\$(cat $STATE/thunder-key)\" ]"
  check "nothing under openobserve/" "[ \"\$(keys openobserve/)\" = 0 ]"
  check "no live data directory files of PostgreSQL" "[ \"\$(keys postgres/ 'PG_VERSION|pg_wal')\" = 0 ]"
  s3 ls "s3://$BUCKET/" --recursive | sed 's/^/    /' | head -40
  ;;
restored)
  section "Everything is back from the bucket"
  check "the row is back" "[ \"\$(psqlc 'select note from r2_probe where id = 1')\" = 'written before the backup' ]"
  check "it is owned by contextgw" "[ \"\$(psqlc \"select tableowner from pg_tables where tablename = 'r2_probe'\")\" = contextgw ]"
  check "contextgw can write to it" "psqlc \"insert into r2_probe values (2, 'written after the restore')\" contextgw contextgw"
  check "ThunderID's tables are owned by thunder" "[ \"\$(psqlc \"select distinct tableowner from pg_tables where schemaname = 'public'\" configdb)\" = thunder ]"
  check "the control plane's state is back" "[ \"\$(psqlc 'select count(*) from \"CP_STATE\"')\" -gt 0 ]"
  check "the gateway's file is back" "[ \"\$(gw_file)\" = 'written before the backup' ]"
  check "ThunderID's signing key is the same" "[ \"\$(thunder_key)\" = \"\$(cat $STATE/thunder-key)\" ]"
  check "ThunderID serves the same JWKS" "[ \"\$(jwks)\" = \"\$(cat $STATE/jwks)\" ]"
  check "the control plane secret is the one the restored database knows" "[ \"\$(cp_secret)\" = \"\$(cat $STATE/cp-secret)\" ]"
  check "the row is changed, newer than the backup" "psqlc \"update r2_probe set note = 'changed after the backup' where id = 1\""
  check "the file is changed, newer than the backup" "k exec deploy/contextgw -c contextgw -- sh -c 'echo changed after the backup > /data/r2-sync-probe.txt'"
  ;;
kept)
  section "A reinstall onto data leaves it alone"
  check "the row is still the newer one" "[ \"\$(psqlc 'select note from r2_probe where id = 1')\" = 'changed after the backup' ]"
  check "the row written after the restore is there" "[ \"\$(psqlc 'select count(*) from r2_probe')\" = 2 ]"
  check "the file is still the newer one" "[ \"\$(gw_file)\" = 'changed after the backup' ]"
  check "ThunderID's signing key is the same" "[ \"\$(thunder_key)\" = \"\$(cat $STATE/thunder-key)\" ]"
  ;;
esac

printf '\n%s passed, %s failed\n' "$pass" "$fail"
if [ "$fail" -ne 0 ]; then
  kubectl get pods,pvc,pv,jobs -A -o wide 2>&1 | tail -60
  exit 1
fi
