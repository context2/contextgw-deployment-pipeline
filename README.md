<h1 align="center">
  <img src="docs/img/logo-light.svg?v=3#gh-light-mode-only" width="40" height="40" align="absmiddle" alt="">
  <img src="docs/img/logo-dark.svg?v=3#gh-dark-mode-only" width="40" height="40" align="absmiddle" alt="">
  Context Gateway SaaS
</h1>

<p align="center">The Helm chart and the pipeline that deploy the Context Gateway SaaS on K3s.</p>

## What it deploys

- `console.cxt2.xyz`: the gateway and its console
- `control.cxt2.xyz`: the control plane
- `thunder.cxt2.xyz`: users and sign-in
- `obs.cxt2.xyz`: logs, traces and metrics
- `postgres` and `valkey`, inside the cluster only

## Deploy

**1. Requirements**

- A K3s server: 2 vCPU and 4 GB minimum, 4 vCPU and 8 GB recommended.
- Four DNS `A` records to the server: `console`, `control`, `thunder`, `obs` under `cxt2.xyz`.
- Ports 80 and 443 open.
- `DB_DSN` (optional): leave empty to use the PostgreSQL in the cluster (postgres-0, database contextgw, kept on its volume, on R2 when R2 is set); or a DSN such as `postgresql://user:pass@host:5432/contextgw` (needs pgvector).
- R2 (optional): with the R2 secrets set, the gateway, OpenObserve and ThunderID keep their data in the bucket, under `gateway/`, `openobserve/`, `thunder/certs/` and `thunder/secrets/`. PostgreSQL stays on the node's disk, because a database on a bucket is very slow. The R2 token needs Object Read & Write on the bucket.

**2. Secrets and variables**

In Settings, Environments, make an environment named `production` and add these.

| Secret | What |
|---|---|
| `KUBE_CONFIG` | Required. Kubeconfig, base64 |
| `GOOGLE_WEBHOOK` | Required. Chat space for the logins |
| `RESEND_API_KEY` | Required. Resend API key |
| `CP_SECRET_KEY` | Required. Fernet key |
| `DB_DSN` | PostgreSQL DSN, see above |
| `R2_ACCESS_KEY_ID` | R2 access key |
| `R2_SECRET_ACCESS_KEY` | R2 secret key |
| `R2_ACCOUNT_ID` | R2 account |
| `STRIPE_SECRET_KEY` | Stripe subscriptions and invoices (test key first) |
| `STRIPE_WEBHOOK_SECRET` | Optional: only for a webhook made by hand |
| `TYPESAFE_API_KEY` | The gateway's AI provider key |
| `THUNDER_ADMIN_PASSWORD` | ThunderID admin password |
| `GHCR_PULL_TOKEN` | Private image pulls |

| Variable | What |
|---|---|
| `LETSENCRYPT_EMAIL` | Required. Certificate account |
| `MAIL_FROM` | Required. Verified sender |
| `R2_BUCKET` | R2 bucket, default `contextgw` |
| `DOMAIN_CONSOLE`, `DOMAIN_CONTROL`, `DOMAIN_THUNDERID`, `DOMAIN_OBS` | Other public names |

Make the Fernet key with:

```bash
python3 -c "from cryptography.fernet import Fernet;print(Fernet.generate_key().decode())"
```

**3. Run the deploy workflow**

Actions, `deploy`, Run workflow: a chart version such as `0.1.0` (or `local` for this checkout), namespace `saas`.

The logins arrive in the chat space. Open `https://control.cxt2.xyz` and sign in with the ThunderID admin login: the first person to sign in becomes the admin.

A person who signs in to the gateway console becomes a tenant with a main organization of their own (up to 3 organizations, each on its own plan); see [Tenants](GUIDE.md#tenants). Customers manage plans and billing at `https://control.cxt2.xyz/account`; see [Billing with Stripe](GUIDE.md#billing-with-stripe) and [Sign-in pages](GUIDE.md#sign-in-pages).

The full walkthrough is in [GUIDE.md](GUIDE.md).

## Release

1. Bump `version` in `charts/saas/Chart.yaml` and merge.
2. Tag it: `git tag vX.Y.Z && git push origin vX.Y.Z`.
3. The tag publishes the chart to `oci://ghcr.io/context2/cxt2/charts/saas`.

## License

Proprietary: all rights reserved by CXT2.

The ThunderID schema scripts in `charts/saas/files/thunder` are from [thunder-id/thunderid](https://github.com/thunder-id/thunderid) (Apache 2.0).
