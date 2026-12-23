# Copyright 2026 CXT2. SPDX-License-Identifier: LicenseRef-CXT2-Proprietary
# The branding job against an in-memory ThunderID: what it writes, that a rerun changes nothing, and what it skips.
import copy
import importlib.util
import json
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "charts/saas/files/thunder/branding.py"
spec = importlib.util.spec_from_file_location("branding", SCRIPT)
branding = importlib.util.module_from_spec(spec)
spec.loader.exec_module(branding)

CONSOLE_APP = {
    "id": "app-console", "name": "Context Gateway Console", "clientId": "contextgw-console", "type": "fullstack",
    "ouId": "01900000-0000-7000-8000-000000000001", "authFlowId": "01900000-0000-7000-8000-000000000061",
    "allowedUserTypes": ["person"], "createdAt": "2026-01-01T00:00:00Z",
    "inboundAuthConfig": [{"type": "oauth2", "config": {
        "clientId": "contextgw-console", "redirectUris": ["https://console.cxt2.xyz/callback"],
        "token": {"idToken": {"userAttributes": ["email", "name", "groups"]}}}}],
}


class FakeThunder:
    # just enough of ThunderID's management API to drive the job
    def __init__(self, ready_after=0):
        self.apps = {CONSOLE_APP["id"]: copy.deepcopy(CONSOLE_APP)}
        self.cors = {"allowedOrigins": ["https://other.example"]}
        self.smtp: dict[str, dict] = {}
        self.imported: dict[str, dict] = {}
        self.calls: list[tuple[str, str]] = []
        self.bodies: list[tuple[str, str, object]] = []
        self.ready_after = ready_after
        self.fail_first_import = False

    def __call__(self, method, url, data, headers):
        path = url.split("8090", 1)[1].split("?")[0]
        self.calls.append((method, path))
        body = json.loads(data) if data and headers.get("Content-Type") == "application/json" else data
        self.bodies.append((method, path, body))
        if path == "/health/readiness":
            self.ready_after -= 1
            return (200, {}) if self.ready_after < 0 else (503, {})
        if path == "/oauth2/token":
            form = data.decode()
            assert "grant_type=client_credentials" in form and "scope=system" in form
            return 200, {"access_token": "tok", "expires_in": 3600}
        assert headers.get("Authorization") == "Bearer tok"
        if path == "/import":
            docs = [json.loads(d) for d in body["content"].split("\n---\n")]
            if self.fail_first_import:
                self.fail_first_import = False
                failed = {"resourceType": "Flow", "resourceName": "x", "status": "failed", "code": "FLW"}
                return 200, {"results": [failed]}
            results = []
            for d in docs:
                op = "update" if d["id"] in self.imported else "create"
                self.imported[d["id"]] = d
                results.append({"resourceType": d["resource_type"], "resourceName": d["handle"], "operation": op,
                                "status": "success"})
            return 200, {"results": results}
        if path == "/server-config/cors":
            if method == "PUT":
                self.cors = body
            return 200, {"writable": self.cors, "readOnly": None, "default": None, "merged": self.cors}
        if path == "/connections/email-smtp":
            if method == "POST":
                self.smtp["smtp-1"] = {**body, "id": "smtp-1"}
                return 201, self.smtp["smtp-1"]
            return 200, {"connections": list(self.smtp.values())}
        if path.startswith("/connections/email-smtp/"):
            self.smtp[path.rsplit("/", 1)[1]].update(body)
            return 200, {}
        if path == "/applications":
            return 200, {"applications": [{k: a[k] for k in ("id", "name", "clientId")} for a in self.apps.values()]}
        if path.startswith("/applications/"):
            app_id = path.rsplit("/", 1)[1]
            if method == "PUT":
                assert "createdAt" not in body and "id" not in body
                self.apps[app_id] = {**copy.deepcopy(body), "id": app_id, "createdAt": "2026-01-01T00:00:00Z",
                                     "clientId": body["inboundAuthConfig"][0]["config"]["clientId"]}
                for auth in self.apps[app_id]["inboundAuthConfig"]:
                    auth["config"].pop("clientSecret", None)  # a read never shows the secret
            return 200, copy.deepcopy(self.apps[app_id])
        return 404, {"code": "NOT-FOUND"}


ENV = {
    "THUNDER_URL": "http://thunderid:8090", "IDP_CLIENT_ID": "contextgw-control-users", "IDP_CLIENT_SECRET": "s",
    "IDP_RESOURCE": "https://localhost:8090/mcp", "CONSOLE_HOST": "console.cxt2.xyz",
    "CONTROL_HOST": "control.cxt2.xyz",
    "CONSOLE_CLIENT_ID": "contextgw-console", "CONSOLE_CLIENT_SECRET": "console-secret",
    "CONTROL_CLIENT_ID": "contextgw-control", "TERMS_URL": "https://cxt2.xyz/terms",
    "PRIVACY_URL": "https://cxt2.xyz/privacy", "MAIL_FROM": "Context Gateway <no-reply@cxt2.xyz>",
    "SMTP_HOST": "smtp.resend.com", "SMTP_PORT": "587", "SMTP_SECURITY": "starttls", "WAIT_SECONDS": "5",
}


def run(fake, **extra):
    env = {**ENV, **extra}
    thunder = branding.Thunder(env["THUNDER_URL"], env["IDP_CLIENT_ID"], env["IDP_CLIENT_SECRET"],
                               env["IDP_RESOURCE"], send=fake)
    branding.run(thunder, env)


class Branding(unittest.TestCase):
    def test_writes_theme_layout_flows_cors_and_app(self):
        fake = FakeThunder()
        run(fake)
        handles = {d["handle"] for d in fake.imported.values()}
        self.assertEqual(handles, {"cxt2", "cxt2-signin", "cxt2-signup", "cxt2-recovery"})
        self.assertIn("https://console.cxt2.xyz", fake.cors["allowedOrigins"])
        self.assertIn("https://other.example", fake.cors["allowedOrigins"])
        app = fake.apps["app-console"]
        self.assertEqual(app["authFlowId"], "0193c7a0-c200-7000-8000-000000000011")
        self.assertEqual(app["themeId"], "0193c7a0-c200-7000-8000-000000000001")
        self.assertTrue(app["isRecoveryFlowEnabled"])
        self.assertEqual(app["tosUri"], "https://cxt2.xyz/terms")
        attrs = app["inboundAuthConfig"][0]["config"]["token"]["idToken"]["userAttributes"]
        self.assertEqual(attrs, ["email", "name", "groups", "given_name", "family_name"])
        self.assertEqual(app["inboundAuthConfig"][0]["config"]["redirectUris"], ["https://console.cxt2.xyz/callback"])

    def test_update_carries_the_client_secret(self):
        fake = FakeThunder()
        run(fake)
        put = next(b for m, p, b in fake.bodies if m == "PUT" and p == "/applications/app-console")
        self.assertEqual(put["inboundAuthConfig"][0]["config"]["clientSecret"], "console-secret")

    def test_rerun_changes_nothing(self):
        fake = FakeThunder()
        run(fake)
        fake.calls.clear()
        run(fake)
        writes = [(m, p) for m, p in fake.calls if m in ("PUT", "POST") and p not in ("/oauth2/token", "/import")]
        self.assertEqual(writes, [])
        self.assertEqual(len(fake.imported), 5)

    def test_flows_carry_plain_labels_and_fixed_action_ids(self):
        fake = FakeThunder()
        run(fake)
        signin = fake.imported["0193c7a0-c200-7000-8000-000000000011"]
        text = json.dumps(signin)
        for action in ("action_001", "action_forgot_password", "action_signup"):
            self.assertIn(action, text)
        self.assertNotIn("{{ t(", text)
        self.assertNotIn("_join", text)
        self.assertNotIn("_license", text)
        signup = json.dumps(fake.imported["0193c7a0-c200-7000-8000-000000000012"])
        for field in ("given_name", "family_name", "email", "password", "username"):
            self.assertIn(f'"identifier": "{field}"', signup)
        self.assertIn("https://cxt2.xyz/privacy", signup)

    def test_no_mail_key_skips_the_sender(self):
        fake = FakeThunder()
        run(fake)
        self.assertEqual(fake.smtp, {})
        recovery = fake.imported["0193c7a0-c200-7000-8000-000000000013"]
        node = next(n for n in recovery["nodes"] if n["id"] == "send_recovery_email")
        self.assertEqual(node["properties"]["senderId"], "")

    def test_mail_key_makes_one_sender_and_flows_name_it(self):
        fake = FakeThunder()
        run(fake, RESEND_API_KEY="re_123")
        run(fake, RESEND_API_KEY="re_123")
        self.assertEqual(list(fake.smtp), ["smtp-1"])
        smtp = fake.smtp["smtp-1"]
        self.assertEqual((smtp["host"], smtp["port"], smtp["tls"]), ("smtp.resend.com", 587, "starttls"))
        self.assertEqual((smtp["fromAddress"], smtp["fromName"]), ("no-reply@cxt2.xyz", "Context Gateway"))
        self.assertEqual(smtp["authentication"]["properties"], {"username": "resend", "password": "re_123"})
        recovery = fake.imported["0193c7a0-c200-7000-8000-000000000013"]
        node = next(n for n in recovery["nodes"] if n["id"] == "send_recovery_email")
        self.assertEqual(node["properties"]["senderId"], "smtp-1")

    def test_recovery_link_goes_to_the_console_only_with_the_custom_gate(self):
        for gate, want in (("false", ""), ("true", "https://console.cxt2.xyz/gate/recovery")):
            fake = FakeThunder()
            env = branding.prepare({**ENV, "CUSTOM_GATE": gate})
            branding.run(branding.Thunder(env["THUNDER_URL"], "c", "s", send=fake), env)
            recovery = fake.imported["0193c7a0-c200-7000-8000-000000000013"]
            node = next(n for n in recovery["nodes"] if n["id"] == "generate_recovery_token")
            self.assertEqual(node["properties"]["inviteBaseURL"], want)

    def test_waits_for_thunder_then_gives_up(self):
        now = [0.0]
        clock, sleep = (lambda: now[0]), (lambda s: now.__setitem__(0, now[0] + s))
        slow = FakeThunder(ready_after=2)
        branding.wait_ready(branding.Thunder("http://thunderid:8090", "c", "s", send=slow), 60, 5, clock, sleep)
        self.assertEqual(slow.calls.count(("GET", "/health/readiness")), 3)
        never = FakeThunder(ready_after=10**6)
        with self.assertRaises(branding.Failed):
            branding.wait_ready(branding.Thunder("http://thunderid:8090", "c", "s", send=never), 10, 5, clock, sleep)

    def test_import_failure_is_retried_once_then_fails(self):
        fake = FakeThunder()
        fake.fail_first_import = True
        run(fake)
        self.assertEqual(fake.calls.count(("POST", "/import")), 2)

        class Broken(FakeThunder):
            def __call__(self, method, url, data, headers):
                self.fail_first_import = True
                return super().__call__(method, url, data, headers)

        with self.assertRaises(branding.Failed):
            run(Broken())

    def test_missing_app_is_skipped_not_created(self):
        fake = FakeThunder()
        run(fake)
        self.assertEqual(list(fake.apps), ["app-console"])
        self.assertNotIn(("POST", "/applications"), fake.calls)

    def test_secrets_never_logged(self):
        import contextlib
        import io
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            run(FakeThunder(), RESEND_API_KEY="re_secret_value")
        self.assertNotIn("re_secret_value", out.getvalue())
        self.assertNotIn("console-secret", out.getvalue())

    def test_main_reports_failure_with_exit_code(self):
        env = {**ENV, "THUNDER_URL": "http://127.0.0.1:9", "WAIT_SECONDS": "0"}
        self.assertEqual(branding.main(env), 1)


if __name__ == "__main__":
    unittest.main()
