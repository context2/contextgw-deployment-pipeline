# Context Gateway SaaS: deployment guide

How to put the SaaS on a K3s cluster, from nothing to signed in. Everything is done by the `deploy` workflow of
`context2/contextgw-deployment-pipeline`; you make the cluster, the DNS names and the secrets, then run it.

## What runs

| Service | Public name | What it is |
|---|---|---|
| `contextgw` | `console.cxt2.xyz` | The gateway and its console (1 to 4 replicas) |
| `contextgw-cp` | `control.cxt2.xyz` | The control plane: tenants, plans, models, plugins, billing, users, mail |
| `thunderid` | `thunderid.cxt2.xyz` | Users and sign-in |
| `openobserve` | `obs.cxt2.xyz` | Logs, traces and metrics |
| `postgres`, `valkey` | none | The database and the shared cache. Only reachable inside the cluster |

Every service is a `ClusterIP`; Traefik routes the four public names and cert-manager issues their certificates. The gateway and
the control plane use one PostgreSQL database and one DSN (`DB_DSN`). ThunderID keeps its own four databases in the same server.

## What you need

**A server.** One machine is enough to start.

| | CPU | RAM | Disk |
|---|---|---|---|
| Minimum | 2 vCPU | 4 GB | 40 GB |
| Recommended | 4 vCPU | 8 GB | 80 GB |

The chart asks for about 0.5 core and 1.6 GB; K3s, Traefik and cert-manager take about another 0.5 core and 1 GB. The recommended size
leaves room for the gateway to scale to 4 replicas.

**On the server:** Linux, K3s installed (`curl -sfL https://get.k3s.io | sh -`). The workflow installs what is missing on top of
it: Traefik (if no ingress class `traefik`), the local-path provisioner, metrics-server, cert-manager and the issuer `letsencrypt`.
Ports 80 and 443 must be open to the internet (Let's Encrypt needs port 80).

**DNS:** four `A` records pointing at the server's public address: `console`, `control`, `thunderid` and `obs` under `cxt2.xyz`. Make
them before the first deploy; certificates cannot be issued until they resolve.

**Cloudflare R2 (optional):** make a bucket (for example `contextgw`) and an API token with Object Read & Write on it. The gateway's
data volume then lives there and is shared by all replicas. PostgreSQL and OpenObserve stay on the node's disk: a database cannot
run on an object store.

**A PostgreSQL** with the `vector` extension, for `DB_DSN`. A managed one is best (the data survives the cluster).

**A Google Chat space** with an incoming webhook, where the logins are sent after a deploy.

**Images and chart.** They are published as `ghcr.io/context2/contextgw`, `ghcr.io/context2/contextgw-cp` and
`oci://ghcr.io/context2/charts/contextgw`. Make the three packages public in GitHub (Packages, the package's settings, Change
visibility), or set the secret `GHCR_PULL_TOKEN` (a token with `read:packages`).

## GitHub setup

In `context2/contextgw-deployment-pipeline`, Settings, Environments, make an environment named `production`. Put these in it (a
repository secret works too).

**Secrets**

| Secret | Needed | What for |
|---|---|---|
| `KUBE_CONFIG` | yes | The cluster's kubeconfig in base64: `base64 -w0 /etc/rancher/k3s/k3s.yaml`, with `server:` changed to the public address |
| `DB_DSN` | yes | `postgresql://user:password@host:5432/contextgw`, for the gateway and the control plane |
| `GOOGLE_WEBHOOK` | yes | The chat space's webhook URL, where the logins go |
| `SENDPULSE_SMTP_USER`, `SENDPULSE_SMTP_PASSWORD` | yes | Mail over SendPulse SMTP (SendPulse, Settings, SMTP) |
| `SENDPULSE_API_ID`, `SENDPULSE_API_SECRET` | no | SendPulse's REST API, for delivery status |
| `CP_SECRET_KEY` | yes | A Fernet key that encrypts the gateways' secrets at rest: `python3 -c "from cryptography.fernet import Fernet;print(Fernet.generate_key().decode())"` |
| `CP_SESSION_SECRET` | yes | Any long random string: `openssl rand -base64 48` |
| `CP_OIDC_CLIENT_SECRET` | after step 2 | The control plane's sign-in client in ThunderID |
| `CP_IDP_CLIENT_SECRET` | after step 2 | The control plane's client for the Users page |
| `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_ACCOUNT_ID` | no | Cloudflare R2 for the gateway volume |
| `STRIPE_SECRET_KEY` | no | Invoices in Stripe |
| `TYPESAFE_API_KEY` | no | The gateway's intelligence provider |
| `THUNDER_ADMIN_PASSWORD` | no | ThunderID's first admin password (otherwise it is generated) |
| `GHCR_PULL_TOKEN` | no | Only if the packages stay private |

**Variables**

| Variable | Needed | What for |
|---|---|---|
| `LETSENCRYPT_EMAIL` | yes | The account for certificates |
| `MAIL_FROM` | yes | The sender, an address SendPulse has verified, for example `Context Gateway <no-reply@cxt2.xyz>` |
| `CP_OIDC_CLIENT_ID` | after step 2 | The control plane's sign-in client in ThunderID |
| `CP_IDP_CLIENT_ID` | after step 2 | The control plane's client for the Users page |
| `R2_BUCKET` | no | The bucket (default `contextgw`) |
| `DOMAIN_CONSOLE`, `DOMAIN_CONTROL`, `DOMAIN_THUNDERID`, `DOMAIN_OBS` | no | Only if the names differ from the ones above |

## Deploy

### 1. The first run

Actions, `deploy`, Run workflow: version `0.1.0` (or `local` for the checkout's chart), namespace `saas`, runner `ubuntu-latest`.

It does, in order:

1. Reads the kubeconfig and checks it reaches the cluster.
2. Makes the cluster ready: Traefik, local-path (and the R2 CSI driver when R2 is set), metrics-server, cert-manager, the issuer.
3. Stops if `DB_DSN` is missing.
4. Makes the Secrets from the environment and a values file that names them.
5. Runs `helm upgrade --install` with `--atomic`: a release that does not come up is rolled back.
6. Checks every pod is ready, every service is a `ClusterIP`, and the three services answer.
7. Sends the logins to the Google Chat space.

On this first run the control plane is **not installed**: it has no sign-in yet, and it is never left open. That is expected. It takes
about 5 to 10 minutes on a fresh server, mostly pulling images.

### 2. Make the control plane's sign-in

The gateway console's sign-in client is **made by the chart**: it generates the secret, ThunderID creates the client the first time it is
set up, and the gateway is given the issuer, client and redirect. You do nothing for it. A person who signs in for the first time waits
for an admin's approval.

The control plane's clients are made by hand. The chat message has ThunderID's admin login. Open `https://thunderid.cxt2.xyz/console`,
sign in, then:

1. Make an **application** for sign-in: type web, grant `authorization_code`, redirect URI `https://control.cxt2.xyz/auth/callback`,
   scopes `openid profile email groups`. Copy its client id and secret.
2. Make a group `cp-admin` (full access) and, if you want, `cp-viewer` (read only). Put your user in `cp-admin`.
3. Make an **m2m** application for the Users page: grant `client_credentials`, scope `system`. Copy its client id and secret.

Put the four values into GitHub: `CP_OIDC_CLIENT_ID` and `CP_IDP_CLIENT_ID` (variables), `CP_OIDC_CLIENT_SECRET` and
`CP_IDP_CLIENT_SECRET` (secrets).

### 3. Run deploy again

The same inputs. Now the control plane is installed, and the chat gets the logins again. Sign in at `https://control.cxt2.xyz` with
your ThunderID user. The first gateway registers itself.

### 4. Check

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
| Control plane | A ThunderID user in the group `cp-admin` or `cp-viewer`. There is no separate password |
| OpenObserve | The email and password in the message |
| Gateway console | Sign in with ThunderID (the client is made by the chart); the first admin is approved with `cx link`. The message has the control secret, which the control plane signs its calls with |
| PostgreSQL | The in-cluster password, for the cluster's own use |

The chat space is where these live, so keep it small and private. To read them again without the chat:

```bash
kubectl -n saas get secret thunderid-admin-credentials -o jsonpath='{.data.admin-password}' | base64 -d
kubectl -n saas get secret contextgw-openobserve -o jsonpath='{.data.ZO_ROOT_USER_PASSWORD}' | base64 -d
```

## Upgrade, roll back

- **Upgrade:** run `deploy` with the new chart version. The Secrets and the volumes are kept.
- **Roll back:** a failed upgrade rolls back by itself (`--atomic`). To go back on purpose: `helm -n saas rollback contextgw`.
- **Settings:** change a variable or secret in GitHub and run `deploy` again.

## Release a new version

Each repository releases on its own tag; the chart's defaults name the image versions.

1. `contextgw`: `make release VERSION=X.Y.Z` (writes the changelog, tags `vX.Y.Z`). The tag publishes `ghcr.io/context2/contextgw:X.Y.Z`.
2. `contextgw-cp`: bump `version` in `pyproject.toml`, merge, tag `vX.Y.Z`. The tag publishes `ghcr.io/context2/contextgw-cp:X.Y.Z`.
3. `contextgw-deployment-pipeline`: set the two image tags in `charts/contextgw/values.yaml`, bump `version` and `appVersion` in
   `Chart.yaml`, merge, tag `vX.Y.Z`. The tag runs the end-to-end test, publishes the chart and installs the published chart on a fresh
   K3s cluster to check it.
4. Run `deploy` with that chart version.

## When something is wrong

| What you see | Look at |
|---|---|
| `deploy` stops at "The database DSN is needed" | Set the secret `DB_DSN` |
| `ImagePullBackOff` | The packages are private: make them public, or set `GHCR_PULL_TOKEN` |
| A certificate stays `False` | `kubectl -n saas describe certificate`; the DNS name must resolve to the server and port 80 must be open |
| The control plane pod is missing | Sign-in is not set (step 2): `CP_OIDC_CLIENT_ID`, `CP_OIDC_CLIENT_SECRET` and `CP_SESSION_SECRET` |
| A PVC stays `Pending` on `r2` | The R2 token or `R2_ACCOUNT_ID` is wrong: `kubectl -n kube-system logs sts/csi-s3-provisioner` |
| No mail | `kubectl -n saas logs deploy/contextgw-cp`, and the Mail page of the control plane; the sender must be verified in SendPulse |
| Everything is down after a restart | `kubectl -n saas get pods`; the database must be reachable at `DB_DSN` |

## Not covered yet

- R2 has only been checked by rendering the chart. Run one deploy with R2 and watch the first volume bind before trusting it.
- The gateway console's client is made from a bootstrap file whose field names I took from ThunderID's schema and one doc example; the end-to-end test checks the client exists and its secret works, but a full browser sign-in has not been run.
- Sending the logins to a chat space puts them where the space's members can read them. Rotate them if the space grows.
- One node means one point of failure. Use a managed PostgreSQL, and keep backups of the bucket and the database.
