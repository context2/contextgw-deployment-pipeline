# Copyright 2026 CXT2. SPDX-License-Identifier: LicenseRef-CXT2-Proprietary
# Brands ThunderID through its management API: theme, layout, flows, CORS, mail sender and the two apps. Rerunnable.
import base64
import copy
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
VAR = re.compile(r"\$\{([A-Z0-9_]+)\}")
# the fields an application update takes; everything else in a read is the server's own
APP_FIELDS = (
    "ouId", "projectId", "name", "description", "authFlowId", "deviceGrantFlowId", "cibaFlowId", "registrationFlowId",
    "isRegistrationFlowEnabled", "recoveryFlowId", "isRecoveryFlowEnabled", "signOutFlowId", "themeId", "layoutId",
    "type", "template", "url", "logoUrl", "assertion", "attestation", "inboundAuthConfig", "tosUri", "policyUri",
    "contacts", "allowedUserTypes", "allowedAgentTypes", "passkeyAllowedOrigins", "loginConsent", "metadata",
)
TLS = {"starttls": "starttls", "ssl": "implicit", "tls": "implicit", "implicit": "implicit", "none": "none"}


class Failed(Exception):
    pass


def log(message: str) -> None:
    print(f"branding: {message}", flush=True)


def fill(value, env: dict):
    # ${NAME} takes the variable's value, {"_join": [...]} is one long string, other keys starting with _ are notes
    if isinstance(value, dict) and set(value) == {"_join"}:
        return fill("".join(value["_join"]), env)
    if isinstance(value, dict):
        return {k: fill(v, env) for k, v in value.items() if not k.startswith("_")}
    if isinstance(value, list):
        return [fill(v, env) for v in value]
    if isinstance(value, str):
        return VAR.sub(lambda m: str(env.get(m.group(1), "")), value)
    return value


def load(name: str, env: dict):
    folder = Path(env.get("BRANDING_DIR") or HERE / "branding")
    return fill(json.loads((folder / name).read_text()), env)


def sender_parts(sender: str) -> tuple[str, str]:
    # "Context Gateway <no-reply@cxt2.xyz>" gives the name and the address
    found = re.match(r"^\s*(.*?)\s*<([^>]+)>\s*$", sender or "")
    return (found.group(1).strip('"'), found.group(2)) if found else ("", (sender or "").strip())


class Thunder:
    # ThunderID's management API with a client-credentials token, kept until shortly before it expires
    def __init__(self, url: str, client_id: str, secret: str, resource: str = "", send=None):
        self.url, self.client_id, self.secret, self.resource = url.rstrip("/"), client_id, secret, resource
        self.send = send or _urlopen
        self.cached: tuple[str, float] = ("", 0.0)

    def token(self) -> str:
        token, until = self.cached
        if token and time.monotonic() < until:
            return token
        form = {"grant_type": "client_credentials", "scope": "system"}
        if self.resource:
            form["resource"] = self.resource
        basic = base64.b64encode(f"{self.client_id}:{self.secret}".encode()).decode()
        headers = {"Authorization": f"Basic {basic}", "Content-Type": "application/x-www-form-urlencoded"}
        status, body = self.send("POST", f"{self.url}/oauth2/token", urllib.parse.urlencode(form).encode(), headers)
        if status != 200 or not isinstance(body, dict) or not body.get("access_token"):
            raise Failed(f"no management token ({status})")
        self.cached = (body["access_token"], time.monotonic() + max(30, int(body.get("expires_in", 300)) - 30))
        return self.cached[0]

    def call(self, method: str, path: str, body=None, ok=(200, 201, 204)):
        headers = {"Authorization": f"Bearer {self.token()}", "Accept": "application/json"}
        data = None
        if body is not None:
            data, headers["Content-Type"] = json.dumps(body).encode(), "application/json"
        status, reply = self.send(method, f"{self.url}{path}", data, headers)
        if status not in ok:
            code = reply.get("code") if isinstance(reply, dict) else None
            raise Failed(f"{method} {path.split('?')[0]} answered {status}{f' {code}' if code else ''}")
        return status, reply


def _urlopen(method: str, url: str, data: bytes | None, headers: dict):
    request = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=30) as reply:
            raw, status = reply.read(), reply.status
    except urllib.error.HTTPError as e:
        raw, status = e.read(), e.code
    try:
        return status, json.loads(raw) if raw else {}
    except ValueError:
        return status, {}


def wait_ready(thunder: Thunder, seconds: int = 600, pause: float = 5.0, clock=time.monotonic, sleep=time.sleep):
    end = clock() + seconds
    while True:
        try:
            status, _ = thunder.send("GET", f"{thunder.url}/health/readiness", None, {})
            if status == 200:
                return
        except OSError:
            pass
        if clock() >= end:
            raise Failed("ThunderID did not become ready")
        sleep(pause)


def import_docs(thunder: Thunder, docs: list[dict], tries: int = 2) -> None:
    # one import, retried once: flows that call each other may need the other one to exist first
    content = "\n---\n".join(json.dumps(d) for d in docs)
    failed: list[str] = []
    for _ in range(tries):
        options = {"upsert": True, "continueOnError": True}
        _, reply = thunder.call("POST", "/import", {"content": content, "options": options})
        results = reply.get("results", []) if isinstance(reply, dict) else []
        failed = [f"{r.get('resourceType')} {r.get('resourceName')}: {r.get('code') or r.get('message')}"
                  for r in results if r.get("status") != "success"]
        if not failed:
            for r in results:
                log(f"{r.get('operation', 'kept')} {r.get('resourceType', '').lower()} {r.get('resourceName')}")
            return
    raise Failed("import failed: " + "; ".join(failed))


def listed(reply, key: str) -> list[dict]:
    if isinstance(reply, list):
        return reply
    if isinstance(reply, dict):
        for k in (key, "connections", "items", "instances"):
            if isinstance(reply.get(k), list):
                return reply[k]
    return []


def ensure_smtp(thunder: Thunder, env: dict) -> str:
    # the Resend sender; no key means no sender, and recovery mail is then not sent
    if not env.get("RESEND_API_KEY"):
        log("no mail key: the sender is skipped")
        return ""
    name, address = sender_parts(env.get("MAIL_FROM", ""))
    body = load("email-smtp.json", {**env, "MAIL_FROM_NAME": name, "MAIL_FROM_ADDRESS": address,
                                    "SMTP_TLS": TLS.get(env.get("SMTP_SECURITY", "starttls"), "starttls")})
    body["port"] = int(body.get("port") or 587)
    if not body.get("fromName"):
        body.pop("fromName", None)
    _, reply = thunder.call("GET", "/connections/email-smtp")
    found = next((c for c in listed(reply, "connections") if c.get("name") == body["name"]), None)
    if found:
        thunder.call("PUT", f"/connections/email-smtp/{found['id']}", {k: v for k, v in body.items() if k != "ouId"})
        log(f"updated mail sender {body['name']}")
        return found["id"]
    _, made = thunder.call("POST", "/connections/email-smtp", body)
    log(f"created mail sender {body['name']}")
    return made.get("id", "")


def ensure_cors(thunder: Thunder, env: dict) -> None:
    wanted = load("cors.json", env)["allowedOrigins"]
    _, reply = thunder.call("GET", "/server-config/cors")
    writable = (reply or {}).get("writable") or {}
    have = list(writable.get("allowedOrigins") or [])
    missing = [o for o in wanted if o not in have]
    if not missing:
        log("cors already allows the console")
        return
    thunder.call("PUT", "/server-config/cors", {**writable, "allowedOrigins": have + missing})
    log("cors allows the console")


def writable(app: dict) -> dict:
    return copy.deepcopy({k: app[k] for k in APP_FIELDS if k in app})


def merged_app(current: dict, spec: dict, secret: str = "") -> dict:
    out = writable(current)
    out.update({k: v for k, v in spec["set"].items() if v not in ("", None)})
    for auth in out.get("inboundAuthConfig") or []:
        config = auth.get("config") or {}
        if secret and not config.get("clientSecret") and not config.get("publicClient"):
            config["clientSecret"] = secret  # an update without the secret must not clear it
        token = config.setdefault("token", {})
        id_token = token.setdefault("idToken", {})
        attrs = list(id_token.get("userAttributes") or [])
        id_token["userAttributes"] = attrs + [a for a in spec.get("idTokenAttributes", []) if a not in attrs]
    return out


def ensure_apps(thunder: Thunder, env: dict) -> None:
    specs = load("apps.json", env)["apps"]
    _, reply = thunder.call("GET", "/applications")
    apps = listed(reply, "applications")
    for spec in specs:
        found = next((a for a in apps if spec["clientId"] and a.get("clientId") == spec["clientId"]), None)
        found = found or next((a for a in apps if a.get("name") == spec["name"]), None)
        if not found:
            log(f"no application {spec['name']}: skipped")
            continue
        _, current = thunder.call("GET", f"/applications/{found['id']}")
        if merged_app(current, spec) == writable(current):
            log(f"application {spec['name']} already branded")
            continue
        secret = env.get(spec.get("secretEnv", ""), "")
        thunder.call("PUT", f"/applications/{found['id']}", merged_app(current, spec, secret))
        log(f"branded application {spec['name']}")


def run(thunder: Thunder, env: dict) -> None:
    wait_ready(thunder, int(env.get("WAIT_SECONDS", "600")))
    sender = ensure_smtp(thunder, env)
    flows = {**env, "SENDER_ID": sender}
    names = ("theme.json", "layout.json", "flow-signup.json", "flow-recovery.json", "flow-signin.json")
    docs = [load(n, flows) for n in names]
    import_docs(thunder, docs)
    ensure_cors(thunder, env)
    ensure_apps(thunder, env)
    log("done")


def prepare(env: dict) -> dict:
    # with our own sign-in pages, recovery links land on the console's; otherwise on ThunderID's
    env = dict(env)
    if env.get("CUSTOM_GATE", "false").lower() == "true":
        env.setdefault("RECOVERY_URL", f"https://{env.get('CONSOLE_HOST', '')}/gate/recovery")
    return env


def main(env=None) -> int:
    env = prepare(os.environ if env is None else env)
    thunder = Thunder(env.get("THUNDER_URL") or "http://thunderid:8090", env.get("IDP_CLIENT_ID", ""),
                      env.get("IDP_CLIENT_SECRET", ""), env.get("IDP_RESOURCE", ""))
    try:
        run(thunder, env)
    except Failed as e:
        log(f"failed: {e}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
