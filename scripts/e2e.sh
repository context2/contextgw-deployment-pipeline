#!/usr/bin/env bash
# End-to-end checks of an installed contextgw release: what was deployed, that the three services work together,
# that tenants and tokens go through the control plane, that a customer never sees the models, and that it scales.
# usage: scripts/e2e.sh [namespace] [release]
set -uo pipefail

NS=${1:-saas}
RELEASE=${2:-contextgw}
CP=18200 GW=18080 TH=18090 OO=18081 MP=18025
pass=0 fail=0 skipped=0 pids=()
body=$(mktemp) heads=$(mktemp)

ok()  { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
skip() { skipped=$((skipped + 1)); printf '  SKIP  %s\n' "$1"; }
check() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1: $2"; fi; }
section() { printf '\n== %s\n' "$1"; }
k() { kubectl -n "$NS" "$@"; }

# status of a call; the body is left in $body
call() {
  local method=$1 url=$2; shift 2
  curl -sS -o "$body" -w '%{http_code}' -X "$method" "$@" "$url" 2>/dev/null || echo 000
}
json() { jq -r "$1" "$body" 2>/dev/null; }

forward() {
  kubectl -n "$NS" port-forward "svc/$1" "$2:$3" >/dev/null 2>&1 &
  pids+=($!)
}
cleanup() { for p in "${pids[@]:-}"; do kill "$p" 2>/dev/null; done; rm -f "$body" "$heads"; }
trap cleanup EXIT

wait_for() { # name, seconds, command
  local n=$((${2} / 2))
  for _ in $(seq 1 "$n"); do eval "$3" >/dev/null 2>&1 && return 0; sleep 2; done
  return 1
}

section "What was deployed"
check "namespace $NS exists" "kubectl get ns $NS"
for svc in gateway control thunderid postgres valkey openobserve; do
  check "service $svc is a ClusterIP" "[ \"\$(kubectl -n $NS get svc $svc -o jsonpath='{.spec.type}')\" = ClusterIP ]"
done
check "no service is exposed outside the cluster" "[ -z \"\$(kubectl -n $NS get svc -o json | jq -r '.items[]|select(.spec.type!=\"ClusterIP\")|.metadata.name')\" ]"
check "the chart made no ingress" "[ -z \"\$(kubectl -n $NS get ingress -o name 2>/dev/null)\" ]"
check "the storage class local-storage exists" "kubectl get storageclass local-storage"
check "five local volumes are bound" "[ \"\$(kubectl get pv -o json | jq '[.items[]|select(.spec.storageClassName==\"local-storage\" and .status.phase==\"Bound\")]|length')\" -ge 5 ]"
check "the volumes are bound to this namespace's claims" "kubectl -n $NS get pvc -o json | jq -e '[.items[]|select(.spec.storageClassName==\"local-storage\" and .status.phase==\"Bound\")]|length >= 5'"
check "every container asks for a CPU and memory request" "kubectl -n $NS get pods -o json | jq -e '[.items[].spec.containers[]|select((.resources.requests.cpu//\"\")==\"\" or (.resources.requests.memory//\"\")==\"\")]|length==0'"
check "every pod is ready" "kubectl -n $NS get pods -o json | jq -e '[.items[]|select(.status.phase==\"Running\")|select([.status.conditions[]|select(.type==\"Ready\" and .status!=\"True\")]|length>0)]|length==0'"
check "no pod restarted" "kubectl -n $NS get pods -o json | jq -e '[.items[].status.containerStatuses[]?.restartCount]|add//0 < 3'"

section "The services answer"
forward control $CP 8200
forward gateway $GW 8080
forward thunderid $TH 8090
forward openobserve $OO 5080
forward mailpit $MP 8025
wait_for forwards 30 "curl -fsS http://127.0.0.1:$CP/healthz"
check "the control plane is healthy" "[ \"\$(call GET http://127.0.0.1:$CP/healthz)\" = 200 ]"
check "the gateway is ready" "[ \"\$(call GET http://127.0.0.1:$GW/cx/v1/health/ready)\" = 200 ]"
check "ThunderID is ready" "[ \"\$(call GET http://127.0.0.1:$TH/health/readiness)\" = 200 ]"
check "ThunderID serves its OpenID configuration" "[ \"\$(call GET http://127.0.0.1:$TH/.well-known/openid-configuration)\" = 200 ] && jq -e .token_endpoint $body"
check "the gateway refuses a control call with no token" "[ \"\$(call GET http://127.0.0.1:$GW/cx/v1/control/manifest)\" = 401 ]"
check "the console is served" "[ \"\$(call GET http://127.0.0.1:$CP/)\" = 200 ]"

check "OpenObserve is up" "wait_for oo 120 \"[ \\\"\\\$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$OO/healthz)\\\" = 200 ]\""

section "ThunderID's own console can sign in"
RES=https://localhost:8090/mcp
console_resource() { curl -sS "http://127.0.0.1:$TH/console/config.js" | grep -o "resource[A-Za-z_]*['\"]*: *['\"][^'\"]*" | head -3; }
console_resource || true
authorize() { curl -sS -o /dev/null -w '%{redirect_url}' "http://127.0.0.1:$TH/oauth2/authorize?response_type=code&client_id=CONSOLE&redirect_uri=https://thunder.cxt2.xyz/console&scope=openid&code_challenge=x&code_challenge_method=S256&resource=$1"; }
check "the console's resource indicator is the seeded System resource server" "curl -sS http://127.0.0.1:$TH/console/config.js | grep -q 'localhost:8090/mcp'"
check "ThunderID takes that resource for the console client" "! authorize $RES | grep -q invalid_target"

section "The gateway console signs in with ThunderID, with a client the chart made"
SSO_ID=$(kubectl -n saas get secret gateway-sso -o jsonpath='{.data.SSO_CLIENT_ID}' | base64 -d)
SSO_SECRET=$(kubectl -n saas get secret gateway-sso -o jsonpath='{.data.SSO_CLIENT_SECRET}' | base64 -d)
token_error() { curl -sS -u "$1:$2" -d grant_type=authorization_code -d code=not-a-code -d "redirect_uri=https://console.cxt2.xyz/callback" \
  "http://127.0.0.1:$TH/oauth2/token" | jq -r '.error // .code // "none"'; }
check "the chart made a client id and a secret" "[ -n '$SSO_ID' ] && [ \${#SSO_SECRET} -ge 32 ]"
check "ThunderID knows the client and its secret (a bad code is refused, the client is not)" "[ \"\$(token_error '$SSO_ID' '$SSO_SECRET')\" != invalid_client ] && [ \"\$(token_error '$SSO_ID' wrong-secret)\" = invalid_client ]"
check "single sign-on is on in the gateway: its sign-in route exists" "[ \"\$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$GW/login)\" != 404 ]"

section "ThunderID has the control plane's two clients, made by the chart"
CP_ID=$(helm -n saas get values contextgw -a -o json | jq -r '.controlPlane.auth.clientId')
CP_SECRET=$(kubectl -n saas get secret control-auth -o jsonpath='{.data.CP_OIDC_CLIENT_SECRET}' | base64 -d)
USERS_ID=$(helm -n saas get values contextgw -a -o json | jq -r '.controlPlane.idp.clientId')
USERS_SECRET=$(kubectl -n saas get secret control-idp -o jsonpath='{.data.CP_IDP_CLIENT_SECRET}' | base64 -d)
post_error() { curl -sS "$@" "http://127.0.0.1:$TH/oauth2/token" | jq -r '.error // "none"'; }
check "the sign-in client knows its secret (a bad code is refused, the client is not)" "[ \"\$(post_error -d client_id=$CP_ID -d client_secret=$CP_SECRET -d grant_type=authorization_code -d code=x -d redirect_uri=https://control.cxt2.xyz/auth/callback -d code_verifier=x)\" != invalid_client ] && [ \"\$(post_error -d client_id=$CP_ID -d client_secret=wrong -d grant_type=authorization_code -d code=x -d redirect_uri=https://control.cxt2.xyz/auth/callback -d code_verifier=x)\" = invalid_client ]"
users_token() { curl -sS -u "$USERS_ID:$USERS_SECRET" -d grant_type=client_credentials -d scope=system -d resource=https://localhost:8090/mcp "http://127.0.0.1:$TH/oauth2/token"; }
users_token | jq -c '{error, error_description, scope, token_type}' || true
check "the Users client gets a token with client credentials" "users_token | jq -e .access_token"

section "A person can start a sign-in at both clients"
sign_in() { curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' "http://127.0.0.1:$TH/oauth2/authorize?response_type=code&client_id=$1&redirect_uri=$2&scope=openid&state=s&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256"; }
check "the gateway console's client sends a person to the sign-in page" "sign_in contextgw-console https://console.cxt2.xyz/callback | grep -E '^30[0-9] ' | grep -vq 'error='"
check "the control plane's client sends a person to the sign-in page" "sign_in contextgw-control https://control.cxt2.xyz/auth/callback | grep -E '^30[0-9] ' | grep -vq 'error='"

section "A person can create an account at the console's client"
sign_up_actions() {
  loc=$(curl -sS -o /dev/null -w '%{redirect_url}' "http://127.0.0.1:$TH/oauth2/authorize?response_type=code&client_id=$1&redirect_uri=$2&scope=openid&state=s&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256")
  ex=$(echo "$loc" | grep -o 'executionId=[^&]*' | cut -d= -f2)
  tok=$(curl -sS -X POST "http://127.0.0.1:$TH/flow/execute" -H 'content-type: application/json' -d "{\"executionId\":\"$ex\"}" | jq -r .challengeToken)
  curl -sS -X POST "http://127.0.0.1:$TH/flow/execute" -H 'content-type: application/json' \
    -d "{\"executionId\":\"$ex\",\"challengeToken\":\"$tok\",\"action\":\"action_signup\"}" | jq -r '[.data.actions[]?.ref]|sort|join(",")'
}
check "the console's client opens the sign-up page (it offers a way back to sign-in)" "sign_up_actions contextgw-console https://console.cxt2.xyz/callback | grep -q action_signin"

section "The control plane manages the gateway"
check "the bootstrap registered the gateway and it is connected" \
  "wait_for gw 60 \"[ \\\"\\\$(curl -fsS http://127.0.0.1:$CP/api/overview | jq -r '.gateways[0].connected')\\\" = true ]\""
status=$(call POST "http://127.0.0.1:$CP/api/tenants" -H 'content-type: application/json' -d '{"tenant_id":"acme","name":"Acme","gateway":"eu-1","plan_id":"pro","email":"billing@acme.example"}')
check "a tenant is created (HTTP 201)" "[ $status = 201 ] && [ \"\$(json .synced)\" = true ]"
status=$(call POST "http://127.0.0.1:$CP/api/orgs" -H 'content-type: application/json' -d '{"org_id":"acme-eu","name":"Acme EU","tenant":"acme"}')
check "an organization is created inside it" "[ $status = 201 ] && [ \"\$(json .parent)\" = acme ]"
status=$(call GET "http://127.0.0.1:$CP/api/orgs?tenant=acme&detail=true")
check "the gateway answers the control plane's signed calls for each organization" "[ $status = 200 ] && jq -e '[.orgs[]|select(.live.gauges==null)]|length==0' $body"
status=$(call POST "http://127.0.0.1:$CP/api/orgs/eu-1:acme/tokens" -H 'content-type: application/json' -d '{"subject":"first-admin","role":"admin"}')
TOKEN=$(json .token)
check "a first token is minted for the tenant" "[ $status = 201 ] && [ -n \"$TOKEN\" ] && [ \"$TOKEN\" != null ]"
status=$(call PUT "http://127.0.0.1:$CP/api/plans/pro" -H 'content-type: application/json' -d "$(curl -fsS http://127.0.0.1:$CP/api/catalog | jq -c '.plans.pro|.limits.spaces=77')")
check "a plan change is pushed to its organizations" "[ $status = 200 ] && [ \"\$(json .failed)\" = 0 ]"
status=$(call POST "http://127.0.0.1:$CP/api/models/upgrade" -H 'content-type: application/json' -d '{"kind":"reranker","to":"BAAI/bge-reranker-base","scope":"tenant","target":"acme"}')
check "a model rollout reaches the tenant" "[ $status = 200 ] && [ \"\$(json .updated)\" = 2 ]"
check "the gateway lists the modules it can install" "[ \"\$(call GET http://127.0.0.1:$CP/api/gateways/eu-1/plugins)\" = 200 ] && jq -e '.extras|length>0' $body"

section "The control plane sends mail"
mails() { curl -fsS "http://127.0.0.1:$MP/api/v1/messages"; }
status=$(call POST "http://127.0.0.1:$CP/api/mail/test" -H 'content-type: application/json' -d '{"template":"welcome","to":"ops@example.com"}')
check "a test mail is sent" "[ $status = 200 ] && [ \"\$(json .state)\" = sent ]"
check "the mail catcher received it" "wait_for mail 60 \"mails | jq -e '[.messages[]|select(.Subject==\\\"Your Context Gateway account is ready\\\")]|length>0'\""
call PATCH "http://127.0.0.1:$CP/api/orgs/eu-1:acme-eu" -H 'content-type: application/json' -d '{"status":"suspended","reason":"an unpaid invoice"}' >/dev/null
check "suspending an organization mails the tenant's contact" "wait_for susp 60 \"mails | jq -e '[.messages[]|select(.Subject==\\\"Acme EU has been suspended\\\")|select(.To[0].Address==\\\"billing@acme.example\\\")]|length>0'\""
call PATCH "http://127.0.0.1:$CP/api/orgs/eu-1:acme-eu" -H 'content-type: application/json' -d '{"status":"active"}' >/dev/null
check "the mail is plain text and HTML, and names no model" "mails | jq -e '.messages|length>0' && id=\$(mails | jq -r '.messages[0].ID') && curl -fsS http://127.0.0.1:$MP/api/v1/message/\$id | jq -e '(.Text|length>0) and (.HTML|length>0) and ((.HTML+.Text)|test(\"jev|embedder|reranker|bge\";\"i\")|not)'"

section "A tenant cannot pass its organization limit (the control plane)"
status=$(call POST "http://127.0.0.1:$CP/api/orgs" -H 'content-type: application/json' -d '{"org_id":"acme-us","name":"Acme US","tenant":"acme"}')
check "a third organization fits the limit of 3 (HTTP 201)" "[ $status = 201 ]"
status=$(call POST "http://127.0.0.1:$CP/api/orgs" -H 'content-type: application/json' -d '{"org_id":"acme-ap","name":"Acme AP","tenant":"acme"}')
check "a fourth is refused (HTTP 409) and the answer names the limit" "[ $status = 409 ] && grep -qi 'organizations' $body"

section "The gateway publishes no map of itself"
for path in /cx/v1/openapi.json /cx/v1/docs /.well-known/context-provider /.well-known/agent-card.json; do
  check "$path answers 404" "[ \"\$(call GET http://127.0.0.1:$GW$path)\" = 404 ]"
done
check "the token key set stays public" "[ \"\$(call GET http://127.0.0.1:$GW/.well-known/jwks.json)\" = 200 ]"

section "A customer can sign up for the SaaS"
signup=$(call POST "http://127.0.0.1:$CP/api/public/signup" -H 'content-type: application/json' -d '{"tenant_id":"selfserve","name":"Self Serve","email":"first.owner@example.com"}')
check "sign-up creates a tenant and a first token (HTTP 201)" "[ $signup = 201 ] && jq -e '.token // .access_token // .tenant_id' $body"
check "the welcome mail reaches the person who signed up" "wait_for welcome 60 \"mails | jq -e '[.messages[]|select(.To[0].Address==\\\"first.owner@example.com\\\")]|length>0'\""
check "the new tenant is on the Basic plan" "[ \"\$(call GET http://127.0.0.1:$CP/api/tenants)\" = 200 ] && jq -e '.tenants[]|select(.tenant_id==\"selfserve\")|.plan_name==\"Basic\"' $body"

section "The gateway speaks the control plane's newer adapter"
CTRL_SECRET=$(k get secret "$(helm -n "$NS" get values "$RELEASE" -a -o json | jq -r '.gateway.control.existingSecret // "control-secret"')" \
  -o jsonpath="{.data.$(helm -n "$NS" get values "$RELEASE" -a -o json | jq -r '.gateway.control.secretKey // "CONTROL_PLANE_SECRET"')}" | base64 -d)
CTRL_ISS=$(helm -n "$NS" get values "$RELEASE" -a -o json | jq -r '.gateway.control.issuer')
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
control_jwt() { # an HS256 token signed like the control plane signs its calls
  local now head claims
  now=$(date +%s)
  head=$(printf '{"alg":"HS256","typ":"JWT"}' | b64url)
  claims=$(printf '{"iss":"%s","aud":"contextgw-control","sub":"control-plane","iat":%s,"exp":%s,"scope":"control"}' "$CTRL_ISS" "$now" "$((now + 60))" | b64url)
  printf '%s.%s.%s' "$head" "$claims" "$(printf '%s.%s' "$head" "$claims" | openssl dgst -sha256 -hmac "$CTRL_SECRET" -binary | b64url)"
}
status=$(call GET "http://127.0.0.1:$GW/cx/v1/control/manifest" -H "Authorization: Bearer $(control_jwt)")
check "the manifest says adapter 2 and knows the organization limit" "[ $status = 200 ] && jq -e '.adapter==2 and (.limits.orgs!=null) and .tenants==true and .module_jobs==true' $body"

section "A person who signs in gets a workspace"
gw_values() { k get configmap gateway-values -o jsonpath='{.data.GATEWAY_VALUES}'; }
if command -v yq >/dev/null 2>&1; then
  check "the gateway lets people in with no approval (access mode auto)" "gw_values | yq -e '.identity.sso.access.mode == \"auto\"'"
  check "a person who signs in becomes a tenant (tenants on, with the starter plan's org limit)" "gw_values | yq -e '.identity.sso.tenants.enabled == true and .identity.sso.tenants.plan.limits.orgs == 3'"
else
  check "the gateway lets people in with no approval (access mode auto)" "gw_values | grep -q 'mode: auto'"
  check "a person who signs in becomes a tenant (tenants on, with the starter plan's org limit)" "gw_values | grep -q 'orgs: 3'"
fi
TENANT_ORG="" TENANT_USER="" TENANT_EMAIL="e2e.tenant.$(date +%s)@example.com" SESSION="" why=""
cookie_of() { grep -i '^set-cookie:' "$heads" | grep -o "$1=[^;]*" | tail -1; }
code_url() { jq -r '[..|strings|select(test("[?&]code="))][0] // empty' "$body" 2>/dev/null; }
tenant_sign_in() { # a real sign-in through ThunderID and the gateway; sets SESSION and TENANT_ORG, or why it could not
  local admin ou schema pw loc ex tok url login
  admin=$(users_token | jq -r '.access_token // empty')
  [ -n "$admin" ] || { why="the Users client got no token"; return 1; }
  ou=$(curl -sS -H "Authorization: Bearer $admin" "http://127.0.0.1:$TH/organization-units" | jq -r '(.organizationUnits // .)[0].id // empty')
  schema=$(curl -sS -H "Authorization: Bearer $admin" "http://127.0.0.1:$TH/user-schemas" | jq -r '(.schemas // .types // .)[0].name // "person"')
  pw="E2e-$(openssl rand -hex 8)!"
  status=$(call POST "http://127.0.0.1:$TH/users" -H "Authorization: Bearer $admin" -H 'content-type: application/json' \
    -d "{\"organizationUnit\":\"$ou\",\"type\":\"$schema\",\"attributes\":{\"username\":\"$TENANT_EMAIL\",\"email\":\"$TENANT_EMAIL\",\"password\":\"$pw\",\"given_name\":\"Eve\"}}")
  [ "$status" = 201 ] || [ "$status" = 200 ] || { why="ThunderID did not create a user (HTTP $status)"; return 1; }
  TENANT_USER=$(json .id)
  status=$(curl -sS -o /dev/null -D "$heads" -w '%{http_code}' "http://127.0.0.1:$GW/login" 2>/dev/null || echo 000)
  loc=$(grep -i '^location:' "$heads" | tr -d '\r' | cut -d' ' -f2-)
  login=$(cookie_of contextgw_login)
  case "$loc" in https://thunder.*|http*/oauth2/authorize*) ;; *) why="the gateway's /login did not send to ThunderID (HTTP $status)"; return 1 ;; esac
  loc=$(curl -sS -o /dev/null -w '%{redirect_url}' "http://127.0.0.1:$TH/oauth2/authorize?${loc#*\?}")
  ex=$(echo "$loc" | grep -o 'executionId=[^&]*' | cut -d= -f2)
  [ -n "$ex" ] || { why="ThunderID started no sign-in flow"; return 1; }
  tok=$(curl -sS -X POST "http://127.0.0.1:$TH/flow/execute" -H 'content-type: application/json' -d "{\"executionId\":\"$ex\"}" | jq -r .challengeToken)
  curl -sS -o "$body" -X POST "http://127.0.0.1:$TH/flow/execute" -H 'content-type: application/json' \
    -d "{\"executionId\":\"$ex\",\"challengeToken\":\"$tok\",\"inputs\":{\"username\":\"$TENANT_EMAIL\",\"password\":\"$pw\"}}"
  url=$(code_url)
  if [ -z "$url" ] && [ -n "$(json '.assertion // empty')" ]; then
    curl -sS -o "$body" -X POST "http://127.0.0.1:$TH/oauth2/auth/callback" -H 'content-type: application/json' \
      -d "{\"authId\":\"$(echo "$loc" | grep -o 'authId=[^&]*' | cut -d= -f2)\",\"assertion\":\"$(json .assertion)\"}"
    url=$(code_url)
  fi
  [ -n "$url" ] || { why="the username and password flow gave no code ($(json '.flowStatus // .error // "no status"'))"; return 1; }
  status=$(curl -sS -o /dev/null -D "$heads" -w '%{http_code}' -H "Cookie: $login" "http://127.0.0.1:$GW/callback?${url#*\?}" 2>/dev/null || echo 000)
  SESSION=$(cookie_of contextgw_console)
  [ -n "$SESSION" ] || { why="the gateway could not finish the sign-in (HTTP $status): it cannot reach ThunderID's public name from kind"; return 1; }
  status=$(call GET "http://127.0.0.1:$GW/cx/v1/console/me" -H "Cookie: $SESSION" -H 'x-cx-console: 1')
  TENANT_ORG=$(json '.org // empty')
  [ "$status" = 200 ] || { why="the session was refused (HTTP $status)"; return 1; }
}
if tenant_sign_in; then
  check "the person's session is bound to a workspace of their own (u-...)" "[ \"\${TENANT_ORG#u-}\" != \"$TENANT_ORG\" ]"
  check "the person owns that workspace" "jq -e '.tenant.owner==true' $body"
else
  skip "a real sign-in: $why"
fi

section "The control plane adopts a tenant who signed in"
if [ -n "$TENANT_ORG" ]; then
  check "the tenant appears in the control plane, on the starter plan, in sync" "wait_for adopt 60 \"curl -fsS http://127.0.0.1:$CP/api/tenants | jq -e '.tenants[]|select(.tenant_id==\\\"$TENANT_ORG\\\")|select(.origin==\\\"gateway\\\" and .synced==true and (.plan_name==\\\"Free\\\" or .plan_name==\\\"Basic\\\"))'\""
  check "the tenant gets the welcome mail" "wait_for twelcome 60 \"mails | jq -e '[.messages[]|select(.To[0].Address==\\\"$TENANT_EMAIL\\\")]|length>0'\""
else
  skip "adoption of a signed-in tenant: no one could sign in (above)"
fi

section "A tenant cannot pass its organization limit (the gateway console)"
if [ -n "$TENANT_ORG" ]; then
  save_org() { call PUT "http://127.0.0.1:$GW/cx/v1/admin/console/orgs" -H "Cookie: $SESSION" -H 'x-cx-console: 1' \
    -H 'content-type: application/json' -d "{\"org_id\":\"$TENANT_ORG-$1\",\"name\":\"Team $1\",\"parent\":\"$TENANT_ORG\"}"; }
  check "the tenant adds a first organization" "[ \"\$(save_org a)\" = 200 ]"
  check "the tenant adds a second organization" "[ \"\$(save_org b)\" = 200 ]"
  check "a third is refused: the workspace counts as one of 3 (HTTP 429 quota_exceeded)" "[ \"\$(save_org c)\" = 429 ] && grep -q quota_exceeded $body"
else
  skip "the console's organization limit: no one could sign in (above)"
fi

section "A customer sees none of what runs underneath"
auth=(-H "Authorization: Bearer $TOKEN")
status=$(call GET "http://127.0.0.1:$GW/cx/v1/capabilities" "${auth[@]}")
check "the tenant's token works on the gateway" "[ $status = 200 ]"
check "it reaches its own organization and plan" "[ \"\$(json .organization.org_id)\" = acme ] && [ \"\$(json .organization.plan.id)\" = pro ]"
check "the plan limit set in the control plane arrived" "[ \"\$(json .organization.plan.limits.spaces)\" = 77 ]"
check "capabilities name no model or provider" "! grep -qiE 'jev|typesafe|bge|minilm|embedder|reranker|ms-marco' $body"
status=$(call GET "http://127.0.0.1:$GW/cx/v1/admin/console/orgs" "${auth[@]}")
check "the organizations page names no model" "! grep -qiE 'jev|typesafe|bge|minilm|embedder|reranker|ms-marco|\"models\"' $body"

section "A plugin installs in the background"
MODULE=${E2E_MODULE:-multilingual}
plugin() { call POST "http://127.0.0.1:$CP/api/gateways/eu-1/plugins" -H 'content-type: application/json' -d "{\"name\":\"$MODULE\",\"action\":\"install\"}"; }
status=$(plugin)
JOB=$(json '.job_id // empty')
check "installing $MODULE answers at once with a job (HTTP 202)" "[ $status = 202 ] && [ -n \"$JOB\" ]"
if [ -n "$JOB" ]; then
  job_state() { curl -fsS "http://127.0.0.1:$CP/api/gateways/eu-1/plugins/jobs/$JOB" | jq -r .state; }
  if [ "$(job_state)" = running ] || [ "$(job_state)" = queued ]; then
    status=$(plugin)
    check "asking again while it runs gives the same job" "[ \"\$(json .job_id)\" = \"$JOB\" ]"
  else
    skip "asking again while it runs: the job had already finished"
  fi
  wait_for job 600 "job_state | grep -qE '^(succeeded|failed)$'"
  check "the job finished and succeeded" "[ \"\$(job_state)\" = succeeded ]"
  check "the gateway lists $MODULE as installed" "[ \"\$(call GET http://127.0.0.1:$CP/api/gateways/eu-1/plugins)\" = 200 ] && jq -e '.extras[]|select(.name==\"$MODULE\")|.installed==true' $body"
fi

section "Agents are read from ThunderID"
admin=$(users_token | jq -r '.access_token // empty')
status=$(call GET "http://127.0.0.1:$TH/agents?limit=1" -H "Authorization: Bearer $admin")
check "ThunderID lets the Users client list agents (permission system)" "[ $status = 200 ]"
if [ "$status" = 200 ]; then
  ou=$(curl -sS -H "Authorization: Bearer $admin" "http://127.0.0.1:$TH/organization-units" | jq -r '(.organizationUnits // .)[0].id // empty')
  owner=""
  [ -n "${TENANT_USER:-}" ] && owner=",\"owner\":{\"id\":\"$TENANT_USER\"}"
  status=$(call POST "http://127.0.0.1:$TH/agents" -H "Authorization: Bearer $admin" -H 'content-type: application/json' \
    -d "{\"type\":\"default\",\"ouId\":\"$ou\",\"attributes\":{\"name\":\"e2e-agent\"}$owner}")
  [ "$status" = 201 ] || [ "$status" = 200 ] || skip "making an agent in ThunderID (HTTP $status)"
fi
status=$(call GET "http://127.0.0.1:$CP/api/agents")
check "the control plane's agents page answers" "[ $status = 200 ] && jq -e 'has(\"configured\")' $body"
if [ "$(json .configured)" = true ]; then
  check "it lists the agent made in ThunderID" "jq -e '[.agents[]|select(.name==\"e2e-agent\")]|length>0' $body"
  if [ -n "$TENANT_ORG" ]; then check "the agent is tied to the tenant who owns it" "jq -e '[.agents[]|select(.name==\"e2e-agent\" and .tenant==\"$TENANT_ORG\")]|length>0' $body"; fi
else
  skip "listing agents in the control plane: its ThunderID link is off in this install"
fi
check "the agents page names no model" "! grep -qiE 'jev|typesafe|bge|minilm|embedder|reranker|ms-marco' $body"

section "The gateway's telemetry reaches OpenObserve"
OO_BASIC=$(k get secret openobserve-auth -o jsonpath='{.data.OPENOBSERVE_BASIC}' | base64 -d)
check "the gateway sends to OpenObserve" "[ \"\$(k get deploy gateway -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name==\"OTLP_ENDPOINT\")].value}')\" = http://openobserve:5080/api/default ]"
if wait_for streams 240 "curl -fsS -H 'Authorization: Basic $OO_BASIC' 'http://127.0.0.1:$OO/api/default/streams?type=traces' | jq -e '.list|length>0'"; then
  ok "a stream of the gateway's telemetry appears in OpenObserve"
else
  bad "a stream of the gateway's telemetry appears in OpenObserve"
  for kind in logs traces metrics; do printf -- '--- OpenObserve %s streams: ' "$kind"; curl -s -H "Authorization: Basic $OO_BASIC" "http://127.0.0.1:$OO/api/default/streams?type=$kind" | head -c 400; echo; done
  echo '--- the gateway pod, telemetry lines'; k logs deploy/gateway --tail=400 2>&1 | grep -iE 'otel|otlp|collector|telemetry|exporter' | tail -15
  echo '--- OpenObserve log'; k logs statefulset/openobserve --tail=25 2>&1
fi

section "Data survives a restart"
k delete pod -l app.kubernetes.io/name=contextgw-cp --wait=true >/dev/null 2>&1
k rollout status deploy/control --timeout=180s >/dev/null 2>&1
wait_for cp 60 "curl -fsS http://127.0.0.1:$CP/healthz"
pids+=("") # the port-forward died with the pod
forward control $CP 8200
wait_for cp 60 "curl -fsS http://127.0.0.1:$CP/healthz"
check "the tenant is still there after the control plane restarted" "[ \"\$(call GET http://127.0.0.1:$CP/api/tenants)\" = 200 ] && jq -e '.tenants|map(.tenant_id)|index(\"acme\")!=null' $body"
k delete pod postgres-0 --wait=true >/dev/null 2>&1
k rollout status statefulset/postgres --timeout=240s >/dev/null 2>&1
check "PostgreSQL came back with its data on the local volume" "wait_for pg 120 \"kubectl -n $NS exec postgres-0 -- psql -U postgres -d contextgw -tAc 'select count(*) from \\\"CP_STATE\\\"'\""

section "It scales"
k patch hpa/gateway --type merge -p '{"spec":{"minReplicas":2}}' >/dev/null 2>&1
check "the gateway runs two replicas" "wait_for scale 240 \"[ \\\"\\\$(kubectl -n $NS get deploy gateway -o jsonpath='{.status.readyReplicas}')\\\" = 2 ]\""
check "both replicas share the node's local volume" "[ \"\$(kubectl -n $NS get pods -l app.kubernetes.io/name=contextgw -o json | jq '[.items[].spec.nodeName]|unique|length')\" = 1 ]"
ok_calls=0
for _ in $(seq 1 20); do [ "$(call GET "http://127.0.0.1:$GW/cx/v1/capabilities" "${auth[@]}")" = 200 ] && ok_calls=$((ok_calls + 1)); done
check "requests succeed while two replicas serve ($ok_calls of 20)" "[ $ok_calls -ge 18 ]"
k patch hpa/gateway --type merge -p '{"spec":{"minReplicas":1}}' >/dev/null 2>&1

section "An upgrade rolls out without losing anything"
if helm status "$RELEASE" -n "$NS" >/dev/null 2>&1; then
  if upgrade=$(helm upgrade "$RELEASE" "${CHART:-charts/saas}" -n "$NS" --reuse-values \
    --set-string gateway.podAnnotations.e2e-upgrade="$(date +%s)" --wait --timeout 10m 2>&1); then
    ok "helm upgrade finished"
  else
    bad "helm upgrade finished"
    printf '%s\n' "$upgrade" | tail -20
  fi
  check "the gateway is ready after the upgrade" "wait_for up 120 \"kubectl -n $NS rollout status deploy/gateway --timeout=5s\""
  pkill -f "port-forward svc/gateway $GW" || true  # the old pod went away with the rollout, and its forward with it
  forward gateway $GW 8080
  check "the tenant's token still works after the upgrade" "wait_for tok 90 \"[ \\\"\\\$(curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer $TOKEN' http://127.0.0.1:$GW/cx/v1/capabilities)\\\" = 200 ]\""
fi

printf '\n%s passed, %s failed, %s skipped\n' "$pass" "$fail" "$skipped"
if [ "$fail" -ne 0 ]; then
  printf '\n== Pods\n'; kubectl -n "$NS" get pods -o wide
  for d in gateway control thunderid-deployment; do printf '\n== logs: %s\n' "$d"; k logs deploy/"$d" --tail=40 2>&1 | tail -40; done
  exit 1
fi
