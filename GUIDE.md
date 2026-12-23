# Context Gateway SaaS: deployment guide

How to put the SaaS on a K3s cluster, from nothing to signed in. The `deploy` workflow of
`context2/contextgw-deployment-pipeline` does the work; you make the cluster, the DNS names and the secrets.

## What runs

| Service | Public name | What it is |
|---|---|---|
| `gateway` | `console.cxt2.xyz` | Gateway and console, 1 to 4 replicas |
| `control` | `control.cxt2.xyz` | Control plane |
| `thunderid` | `thunder.cxt2.xyz` | Users and sign-in |
| `openobserve` | `obs.cxt2.xyz` | Logs, traces, metrics |
| `postgres`, `valkey` | none | Database and cache, cluster only |

Every service is a `ClusterIP`. Traefik routes the four public names and cert-manager issues their certificates. The gateway and
the control plane share one database (`contextgw`, or `DB_DSN` when set); ThunderID keeps its own four databases on the same server.

## What you need

**A server.** One machine is enough to start.

| | CPU | RAM | Disk |
|---|---|---|---|
| Minimum | 2 vCPU | 4 GB | 40 GB |
| Recommended | 4 vCPU | 8 GB | 80 GB |

The recommended size leaves room for the gateway to scale to 4 replicas.

**On the server:** Linux with K3s (`curl -sfL https://get.k3s.io | sh -`). The workflow adds what is missing: Traefik, the
local-path provisioner, metrics-server, cert-manager and the issuer `letsencrypt`. Ports 80 and 443 must be open (Let's Encrypt needs 80).

**DNS:** four `A` records to the server's public address: `console`, `control`, `thunder` and `obs` under `cxt2.xyz`. Make them
before the first deploy; certificates are not issued until they resolve.

**A PostgreSQL (optional)** for `DB_DSN`: leave empty to use the PostgreSQL in the cluster (postgres-0, database contextgw, kept on its volume, on R2 when R2 is set); or a DSN such as `postgresql://user:pass@host:5432/contextgw` (needs pgvector). A managed one keeps the data if the cluster is lost.

**A Google Chat space** with an incoming webhook, for the logins.

**Cloudflare R2 (optional):** a bucket (for example `contextgw`) and an API token with Object Read & Write on it. With the R2 secrets
set, the gateway, OpenObserve and ThunderID keep their data in the bucket: `gateway/`, `openobserve/`, `thunder/certs/` and
`thunder/secrets/`. PostgreSQL stays on the node's local disk: on a bucket its first start takes over an hour. Turning R2 on for a
release that already has data needs a fresh install; the data is not copied. There is no backup of PostgreSQL: if the server's disk is lost, so is the database (use `DB_DSN` for a managed database).

**Images and chart:** `ghcr.io/context2/cxt2/gateway`, `ghcr.io/context2/cxt2/control` and `oci://ghcr.io/context2/cxt2/charts/saas`.
Make the three packages public, or set `GHCR_PULL_TOKEN` (a token with `read:packages`).

## GitHub setup

In Settings, Environments, make an environment named `production` and add these.

**Secrets**

| Secret | Needed | What |
|---|---|---|
| `KUBE_CONFIG` | yes | Kubeconfig in base64 (see below) |
| `GOOGLE_WEBHOOK` | yes | Chat space webhook URL |
| `RESEND_API_KEY` | yes | Resend API key (Resend, API Keys) |
| `CP_SECRET_KEY` | yes | Fernet key (see below) |
| `DB_DSN` | no | Empty: postgres-0 in the cluster (see above) |
| `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_ACCOUNT_ID` | no | All data in the R2 bucket |
| `STRIPE_SECRET_KEY` | no | Stripe subscriptions, the billing portal and invoices; a test key (`sk_test_...`) until you go live |
| `STRIPE_WEBHOOK_SECRET` | no | Only if you made the Stripe webhook endpoint by hand; otherwise the control plane makes its own |
| `TYPESAFE_API_KEY` | no | The gateway's AI provider key |
| `THUNDER_ADMIN_PASSWORD` | no | Else generated |
| `GHCR_PULL_TOKEN` | no | Private packages only |

```bash
# KUBE_CONFIG: first change server: in the file to the public address
base64 -w0 /etc/rancher/k3s/k3s.yaml
# CP_SECRET_KEY
python3 -c "from cryptography.fernet import Fernet;print(Fernet.generate_key().decode())"
```

**Variables**

| Variable | Needed | What |
|---|---|---|
| `LETSENCRYPT_EMAIL` | yes | Certificate account |
| `MAIL_FROM` | yes | Verified sender, e.g. `Context Gateway <no-reply@cxt2.xyz>` |
| `R2_BUCKET` | no | Default `contextgw` |
| `DOMAIN_CONSOLE`, `DOMAIN_CONTROL`, `DOMAIN_THUNDERID`, `DOMAIN_OBS` | no | Other public names |

## Deploy

### 1. Run

Actions, `deploy`, Run workflow: version `0.1.0` (or `local` for the checkout's chart), namespace `saas`, runner `ubuntu-latest`.

It does, in order:

1. Reads the kubeconfig and checks it reaches the cluster.
2. Makes the cluster ready: Traefik, local-path (and the R2 CSI driver when R2 is set), metrics-server, cert-manager, the issuer.
3. Makes the Secrets and a values file that names them.
4. Runs `helm upgrade --install --atomic`: a release that does not come up is rolled back.
5. Checks every pod is ready, every service is a `ClusterIP`, and the services answer.
6. Sends the logins to the chat space.

It takes about 5 to 10 minutes on a fresh server.

### 2. Sign in

Nothing to make by hand: the chart makes the three ThunderID clients (gateway console, control plane sign-in, control plane Users
page) with generated secrets on the first install, and keeps them on upgrade.

Open `https://control.cxt2.xyz` and sign in with ThunderID's admin login from the chat message. **The first person to sign in becomes
the control plane's admin.** For others, make the groups `cp-admin` (full access) and `cp-viewer` (read only) in ThunderID's console.

Everyone else who signs in to the control plane is a **customer**. They are not refused: they get the customer portal at
`https://control.cxt2.xyz/account`, which shows only the organizations they own or belong to, the plans, their bills and their
invoices. Operators never see the portal, and customers never see an operator page. Set `controlPlane.portal: false` to refuse
customers as before.

Once the groups exist, set `controlPlane.auth.firstAdmin: false` so that a fresh install never makes a stranger its admin. An install
that already has an admin is not affected either way.

### Tenants

| What | How |
|---|---|
| A tenant | A person who signs in to the gateway console; no approval |
| Their main organization | An organization of their own, on the Free plan; the person is its **owner** |
| More organizations | Each one has its own plan and its own limits, and starts on Free. Nothing is inherited from the parent |
| The org limit | 3 per tenant, the main one included (the main organization's plan limit `orgs`) |
| Members | People invited to an organization. They accept the invitation, keep their own tenant, and never pay |
| Who pays | The owner, for every paid organization of the tenant: one Stripe customer per tenant, one subscription per organization |
| The control plane | Adopts the tenant on its next poll (60 s) |
| `cx link` | Not needed by tenants; it still signs the operator in |
| Plugin installs | Run in the background; the console shows progress until done |
| Turn it off | `gateway.tenants.enabled: false` |

### Billing with Stripe

With `STRIPE_SECRET_KEY` set, the control plane puts each paid plan in Stripe as a product and a monthly price, sets up the Stripe
billing portal, and registers its webhook at `https://control.cxt2.xyz/api/public/stripe/webhook`. It keeps the webhook's signing
secret sealed in its own state, so there is no secret to copy. It does this at start and from the Plans page ("Sync with Stripe").

- A customer subscribes from the portal (Stripe Checkout). Stripe's webhook sets the organization's plan.
- Upgrades are charged at once and prorated. Downgrades and cancellations take effect at the end of the period.
- A cancelled or unpaid subscription puts the organization back on Free. Its data is kept; limits above Free stop new writes.
- `GET https://control.cxt2.xyz/api/billing/stripe` (an operator session) shows the mode (`test` or `live`), the webhook and the synced
  plans, never a secret.

Three settings live in the Stripe Dashboard, not here: Billing, Revenue recovery, Retries ("cancel the subscription" after the last
retry); whether Stripe also mails failed payments; and the business name and branding of Checkout and the portal.

Going live is a key change only: put the live key in `STRIPE_SECRET_KEY` and deploy. The next sync makes the live products, prices,
portal and webhook. Test and live never mix: each keeps its own ids, and an event from the other mode is refused.

### Sign-in pages

ThunderID keeps every account and password. What people see when they sign in is set by two values:

| `identity.customGate` | Sign-in, sign-up and recovery pages |
|---|---|
| `false` (default) | ThunderID's own pages at `thunder.cxt2.xyz/gate`, with our theme, logo and texts |
| `true` | Our own pages at `console.cxt2.xyz/gate`. The browser talks to ThunderID directly, so a password never passes through the gateway |

With `thunderid.branding.enabled: true`, a short job after each install and upgrade puts the theme, the layout, our sign-in, sign-up and recovery flows,
the console's origin (CORS) and the mail connection into ThunderID, and points the two console apps at them. It changes no account.

To switch to our pages, set both of these and deploy. ThunderID restarts once; nothing else changes.

```yaml
identity: {customGate: true}
thunderid:
  configuration:
    gateClient: {scheme: https, hostname: console.cxt2.xyz, port: 443, path: /gate}
```

The chart refuses one without the other. The setting is global in ThunderID: its own admin console signs in through our pages too,
and hands over to ThunderID's pages for anything ours do not show. To go back, set `customGate: false` and remove `gateClient.hostname`.

If a browser refuses the calls to ThunderID (CORS), set `identity.sameOriginFlow: true`: the console host then forwards ThunderID's
sign-in calls itself. The sign-up page links to `identity.termsUrl` and `identity.privacyUrl` (`https://cxt2.xyz/terms` and
`/privacy` by default; both pages must exist). `identity.verifyEmail: true` asks new accounts for a mailed code, once mail from
ThunderID is tested.

### 3. Check

```bash
kubectl -n saas get pods
kubectl -n saas get ingress,certificate
curl -I https://console.cxt2.xyz/cx/v1/health/ready
curl -I https://control.cxt2.xyz/healthz
```

All pods `Running`, four certificates `READY True`, both answers `200`.

## The logins in the chat space

| Where | Login |
|---|---|
| ThunderID `/console` | `admin` and the password in the message |
| Control plane | ThunderID admin login; no separate password |
| OpenObserve | Email and password in the message |
| Gateway console | Sign in with ThunderID; the message has the control secret |
| PostgreSQL | In-cluster password |

Keep the chat space small and private. To read the logins again:

```bash
kubectl -n saas get secret thunderid-admin-credentials -o jsonpath='{.data.admin-password}' | base64 -d
kubectl -n saas get secret openobserve-auth -o jsonpath='{.data.ZO_ROOT_USER_PASSWORD}' | base64 -d
```

## Upgrade, roll back

- **Upgrade:** run `deploy` with the new chart version. Secrets and volumes are kept.
- **Roll back:** a failed upgrade rolls back by itself. To go back on purpose: `helm -n saas rollback contextgw`.
- **Settings:** change a variable or secret in GitHub and run `deploy` again.

## Release a new version

1. `contextgw`: `make release VERSION=X.Y.Z`. The tag publishes `ghcr.io/context2/cxt2/gateway:X.Y.Z`.
2. `contextgw-cp`: bump `version` in `pyproject.toml`, merge, tag `vX.Y.Z`. The tag publishes `ghcr.io/context2/cxt2/control:X.Y.Z`.
3. This repository: set the two image tags in `charts/saas/values.yaml`, bump `version` and `appVersion` in `Chart.yaml`,
   merge, tag `vX.Y.Z`. The tag runs the end-to-end test and publishes the chart.
4. Run `deploy` with that chart version.

## When something is wrong

| What you see | Look at |
|---|---|
| `ImagePullBackOff` | Make the packages public, or set `GHCR_PULL_TOKEN` |
| A certificate stays `False` | `kubectl -n saas describe certificate`; DNS and port 80 |
| Control plane sign-in refused | `kubectl -n saas logs job/thunderid-setup` |
| A pod stays `ContainerCreating` on R2 | R2 token or `R2_ACCOUNT_ID`: `kubectl -n kube-system logs ds/csi-s3` |
| No mail | `kubectl -n saas logs deploy/control`; the sender's domain must be verified in Resend |
| A plan does not change after a payment | `GET /api/billing/stripe`: `webhook.ok`, and the last event time; then the control plane's log |
| Sign-in pages look like ThunderID's | `identity.customGate` is off, or the branding job failed: `kubectl -n saas get jobs` and its log |
| The chart refuses `customGate` | Set `thunderid.configuration.gateClient.hostname` to the console host as shown above |
| Down after a restart | `kubectl -n saas get pods`; `postgres-0`, or `DB_DSN` when set, must be reachable |

## Not covered yet

- R2 has only been checked by rendering the chart. Watch the first volume bind on a real deploy.
- A full browser sign-in through the ThunderID clients has not been run. The clients are made on the first install only; the branding job updates them on every upgrade.
- Our own sign-in pages (`identity.customGate: true`) have been checked against ThunderID's API in the test cluster, not in a real browser. Try sign-in, sign-up, password recovery, the control plane and ThunderID's admin console right after switching.
- Stripe has only run against test fakes. Run a test-mode Checkout, a downgrade and a cancellation (with a Stripe test clock) before the live key.
- The control plane is one replica with one state document. Webhooks rely on that; two replicas would need a database lock first.
- One node is one point of failure. Use a managed PostgreSQL and back up the bucket and the database.
