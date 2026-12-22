<h1 align="center">
  <img src="https://raw.githubusercontent.com/context2/contextgw/main/docs/img/logo-light.svg?v=3#gh-light-mode-only" width="40" height="40" align="absmiddle" alt="">
  <img src="https://raw.githubusercontent.com/context2/contextgw/main/docs/img/logo-dark.svg?v=3#gh-dark-mode-only" width="40" height="40" align="absmiddle" alt="">
  Context Gateway SaaS
</h1>

<p align="center">One Helm chart for the gateway, the control plane and ThunderID, and the pipeline that tests, releases and deploys it.</p>

## Run

```bash
helm install contextgw oci://ghcr.io/context2/charts/contextgw --version 0.1.0 -n saas --create-namespace
```

That is the whole install. The chart's own defaults are the SaaS ones: K3s storage (`local-path`), an Ingress on Traefik for every public
name, and certificates from cert-manager. It expects a cluster that has Traefik, a `local-path` storage class, cert-manager and an issuer
named `letsencrypt`; on a fresh K3s cluster one script makes all of it:

```bash
LETSENCRYPT_EMAIL=you@example.com scripts/bootstrap-cluster.sh
```

It installs only what is missing, so it is safe to run again.

| Service | What it is | In the cluster | Public name |
|---|---|---|---|
| `contextgw` | The gateway, with the customers' console | `contextgw:8080` | `console.cxt2.xyz` |
| `contextgw-cp` | The control plane | `contextgw-cp:8200` | `control.cxt2.xyz` |
| `thunderid` | ThunderID, from its own published chart | `thunderid:8090` | `thunderid.cxt2.xyz` |
| `openobserve` | Where the gateway's traces, audit events and metrics go | `openobserve:5080` | `obs.cxt2.xyz` |

Everything runs in the `saas` namespace as **ClusterIP** services, with `postgres` (pgvector) and `valkey` underneath. The gateway and the
control plane share one database, `contextgw`: the SaaS adds the control plane's tables to the gateway's. ThunderID has its own four.
ThunderID speaks plain HTTP inside the cluster; the ingress ends TLS. Set `ingress.enabled: false` on a cluster that manages its own
ingresses, and `storage.mode: static` (with `storage.node`) on a cluster with no volume provisioner.

The gateway's own settings for the SaaS are in [charts/contextgw/values.yaml](charts/contextgw/values.yaml) under `gateway.config`, in this
repository. The release builds the gateway image with every marketplace module installed, so all the plugins are there.

The secrets are made on the first install and kept: `contextgw-db` and `contextgw-control`. The install prints how to read them, and
ThunderID's first admin password.

The full walkthrough, from an empty server to signed in, is in [GUIDE.md](GUIDE.md).

## Storage

The gateway's data volume goes to R2 when the R2 secrets are set: it is shared by every replica (`ReadWriteMany`). PostgreSQL, OpenObserve
and ThunderID's keys stay on `local-path`: they need a real file system (locks, `fsync`), which an object store mounted through FUSE does not
give, and putting a database there loses data. For a database off the node, use `DB_DSN`. The R2 token needs Object Read & Write on the bucket.

## Deploy

The `deploy` workflow does the rest on a K3s cluster you reach with a kubeconfig. Make an environment named `production` and put in it:

| Secret | What for |
|---|---|
| `KUBE_CONFIG` | The cluster's kubeconfig, in base64 |
| `SENDPULSE_SMTP_USER`, `SENDPULSE_SMTP_PASSWORD` | Mail over SendPulse SMTP |
| `SENDPULSE_API_ID`, `SENDPULSE_API_SECRET` | Optional: SendPulse's REST API, for delivery status |
| `CP_OIDC_CLIENT_SECRET`, `CP_SESSION_SECRET` | The control plane's sign-in with ThunderID |
| `CP_SECRET_KEY` | A Fernet key that encrypts the gateways' secrets at rest |
| `STRIPE_SECRET_KEY` | Optional: invoices in Stripe |
| `TYPESAFE_API_KEY` | Optional: the gateway's intelligence provider |
| `THUNDER_ADMIN_PASSWORD` | Optional: ThunderID's first admin password (else it is generated) |
| `GOOGLE_WEBHOOK` | A Google Chat space's webhook: deploy sends the logins (ThunderID, OpenObserve, the control secret) there |
| `CP_IDP_CLIENT_SECRET` | The control plane's ThunderID client for the Users page; its id is the variable `CP_IDP_CLIENT_ID` |
| `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_ACCOUNT_ID` | Optional: Cloudflare R2 for the gateway's data volume. Deploy installs the S3 CSI driver and the storage class `r2` |
| `DB_DSN` | The PostgreSQL (with pgvector) the gateway and the control plane share, e.g. `postgresql://user:pass@host:5432/contextgw`. The control plane has no DSN of its own: it always uses the gateway's. A plain `helm install` without it runs PostgreSQL in the cluster and makes the DSN itself |
| `GHCR_PULL_TOKEN` | Optional: to pull private images |

| Variable | What for |
|---|---|
| `R2_BUCKET` | The R2 bucket for the volumes (default `contextgw`); make it first. Every volume gets its own prefix in it |
| `LETSENCRYPT_EMAIL` | The account email for certificates |
| `CP_OIDC_CLIENT_ID` | The control plane's ThunderID client |
| `MAIL_FROM` | The sender, an address SendPulse has verified |
| `DOMAIN_CONSOLE`, `DOMAIN_CONTROL`, `DOMAIN_THUNDERID`, `DOMAIN_OBS` | Optional: the public names, if not the defaults above |

Run it with a chart version, or `local` for this checkout's chart. It makes the cluster ready, makes the Secrets, installs with `--atomic`
(it rolls back on failure) and checks the result. The control plane is not installed until its sign-in is set, so it is never open: the first
deploy brings up ThunderID, then you make its client there (redirect URI `https://control.cxt2.xyz/auth/callback`), put it in the environment
and deploy again.

## Pipeline

| Workflow | When | What it does |
|---|---|---|
| `ci` | every push and pull request | `helm lint`, the rendered manifests against the Kubernetes schemas, an Ingress for each name and no non-ClusterIP service, `shellcheck` |
| `e2e` | every pull request, `main`, nightly | builds the gateway and the control plane from source (`versions.env`), installs on kind with static volumes, and runs `scripts/e2e.sh` |
| `k3s` | pull requests that touch the deployment, nightly | installs K3s with Traefik, local-path and metrics turned off, runs the bootstrap (twice), installs the chart with its defaults, and checks it over HTTPS through the ingress |
| `release` | a tag `vX.Y.Z` | runs `e2e`, publishes the images to `ghcr.io/context2/saas/*` and the chart to `oci://ghcr.io/context2/charts`, and makes the GitHub release |
| `deploy` | by hand | the deploy above |

`e2e` checks that every service is a ClusterIP, that the volumes are bound, that every container has a CPU and memory request, that the services
answer, that the control plane registers the gateway, makes a tenant, pushes a plan and a model rollout, mints a token and sends mail, that the
token reaches only its own organization and nothing a customer can read names a model or a provider, that OpenObserve receives the gateway's
telemetry, that the control plane and PostgreSQL restart without losing the tenant, and that the gateway scales to two replicas and upgrades cleanly.

To release: set `GATEWAY_REF` and `CP_REF` in `versions.env` to the tags or commits to ship, merge, then `git tag v0.2.0 && git push origin v0.2.0`.

## Storage and scale

On K3s the `local-path` provisioner makes the volumes on the node that runs each pod. The gateway keeps no state in the pod, so a
HorizontalPodAutoscaler runs 1 to 4 replicas; they share the gateway's volume, which needs them on one node. Requests are small (gateway 200m
and 768Mi, control plane 25m and 96Mi, Valkey 10m and 32Mi, PostgreSQL 100m and 256Mi) and limits cap the memory. The control plane keeps its
state as one document in PostgreSQL, so it runs as one replica, and PostgreSQL does not scale out by itself: for more nodes, give the data
services a replicated store.

PostgreSQL, the volumes (in `static` mode), the secrets and ThunderID's tables are made by `pre-install` hooks, because ThunderID's own setup
Job needs the database before anything else exists. They are made once: **an upgrade leaves them alone**, and `helm uninstall` leaves them
too, so the data stays.

## Mail

The control plane sends invoices, invitations and notices over SendPulse. The deploy makes the Secret from `SENDPULSE_SMTP_USER` and
`SENDPULSE_SMTP_PASSWORD`; by hand:

```bash
kubectl -n saas create secret generic sendpulse --from-literal=CP_SMTP_USER=<login> --from-literal=CP_SMTP_PASSWORD=<smtp password>
helm upgrade contextgw ... --set controlPlane.mail.existingSecret=sendpulse --set-string controlPlane.mail.from="Context Gateway <no-reply@cxt2.xyz>"
```

Add `CP_SENDPULSE_ID` and `CP_SENDPULSE_SECRET` to the Secret to send through SendPulse's REST API (`controlPlane.mail.transport: api`) and to
read delivery status.

## Develop

```bash
helm dependency build charts/contextgw
helm lint charts/contextgw -f ci/values-e2e.yaml
helm template contextgw charts/contextgw -n saas --set controlPlane.auth.disabled=true | less
```

## Documentation

[contextgw.cxt2.xyz/docs](https://contextgw.cxt2.xyz/docs)

## License

Proprietary: all rights reserved by CXT2.

The ThunderID schema scripts in `charts/contextgw/files/thunderid` are from [thunder-id/thunderid](https://github.com/thunder-id/thunderid) (Apache 2.0).
