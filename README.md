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
- `DB_DSN` (optional): leave empty to use the PostgreSQL in the cluster (postgres-0, database contextgw, kept on the node's disk); or a DSN such as `postgresql://user:pass@host:5432/contextgw` (needs pgvector).

**2. Secrets and variables**

In Settings, Environments, make an environment named `production`. Required secrets: `KUBE_CONFIG` (kubeconfig, base64), `GOOGLE_WEBHOOK`, `RESEND_API_KEY`, `CP_SECRET_KEY` (a Fernet key). Required variables: `LETSENCRYPT_EMAIL`, `MAIL_FROM`. Optional ones such as `DB_DSN`, `STRIPE_SECRET_KEY` and `THUNDER_ADMIN_PASSWORD` are listed in `scripts/deploy-secrets.sh`.

**3. Run the deploy workflow**

Actions, `deploy`, Run workflow: a chart version such as `0.1.0` (or `local` for this checkout), namespace `saas`.

The logins arrive in the chat space. Open `https://control.cxt2.xyz` and sign in with the ThunderID admin login: the first person to sign in becomes the admin.


## Release

1. Bump `version` in `charts/saas/Chart.yaml` and merge.
2. Tag it: `git tag vX.Y.Z && git push origin vX.Y.Z`.
3. The tag publishes the chart to `oci://ghcr.io/context2/cxt2/charts/saas`.

## License

Proprietary: all rights reserved by CXT2.

The ThunderID schema scripts in `charts/saas/files/thunder` are from [thunder-id/thunderid](https://github.com/thunder-id/thunderid) (Apache 2.0).
