<h1 align="center">
  <img src="https://raw.githubusercontent.com/context2/contextgw/main/docs/img/logo-light.svg?v=3#gh-light-mode-only" width="40" height="40" align="absmiddle" alt="">
  <img src="https://raw.githubusercontent.com/context2/contextgw/main/docs/img/logo-dark.svg?v=3#gh-dark-mode-only" width="40" height="40" align="absmiddle" alt="">
  Context Gateway SaaS
</h1>

<p align="center">One Helm chart for the gateway, the control plane and ThunderID, and the pipeline that tests, releases and deploys it.</p>

## Run

```bash
helm install contextgw oci://ghcr.io/context2/charts/contextgw --version 0.1.0 -n saas --create-namespace \
  --set storage.node=<the node that holds the data> -f my-values.yaml
```

`my-values.yaml` needs the control plane's sign-in (`controlPlane.auth.*`), or `controlPlane.auth.disabled: true` for a test. Every
setting is in [charts/contextgw/values.yaml](charts/contextgw/values.yaml).

Everything runs in the `saas` namespace as **ClusterIP** services. The chart makes no Ingress: you manage those and point them at:

| Service | What it is | In the cluster | Public name |
|---|---|---|---|
| `contextgw` | The gateway, with the customers' console | `contextgw:8080` | `console.cxt2.xyz` |
| `contextgw-cp` | The control plane | `contextgw-cp:8200` | `control.cxt2.xyz` |
| `thunderid` | ThunderID, from its own published chart | `thunderid:8090` | `thunderid.cxt2.xyz` |
| `openobserve` | Where the gateway's traces, audit events and metrics go | `openobserve:5080` | `obs.cxt2.xyz` |

OpenObserve is optional (`openobserve.enabled`). Its root sign-in is made on the first install and kept in `contextgw-openobserve`, and the gateway's
collector sends to it. `postgres` (pgvector, one database per service) and `valkey` (one shared cache for the gateway's replicas) sit underneath. ThunderID
speaks plain HTTP inside the cluster, so end TLS at your ingress.

The secrets are made on the first install and kept: `contextgw-db` and `contextgw-control`. The install prints how to read them, and
ThunderID's first admin password.

## Storage

The chart makes the `local-storage` StorageClass and five PersistentVolumes on one node (`storage.node`, under `storage.basePath`):
PostgreSQL, the gateway's data, OpenObserve's data, and the two small volumes ThunderID keeps its keys and secrets on. A hook Job makes the directories
with the owners each service runs as. A local volume belongs to one node, so what keeps data runs there; for more nodes, give the data
services a replicated store.

PostgreSQL, the volumes, the secrets and ThunderID's database tables are made by `pre-install` hooks, because ThunderID's own setup
Job needs the database before anything else exists. They are made once: **an upgrade leaves them alone**, and `helm uninstall` leaves
them too, so the data stays.

## Scaling

The gateway keeps no state in the pod, so a HorizontalPodAutoscaler runs 1 to 4 replicas. Requests are small (gateway 200m and 768Mi,
control plane 25m and 96Mi, Valkey 10m and 32Mi, PostgreSQL 100m and 256Mi) and limits cap the memory. The control plane keeps its state
as one document in PostgreSQL, so it runs as one replica, and PostgreSQL is the part that does not scale out by itself.

## Pipeline

| Workflow | When | What it does |
|---|---|---|
| `ci` | every push and pull request | `helm lint`, the rendered manifests against the Kubernetes schemas, no Ingress or non-ClusterIP service, `shellcheck` |
| `e2e` | every pull request, `main`, nightly, by hand | builds the gateway and the control plane from source (`versions.env`), installs the chart on kind, and runs `scripts/e2e.sh` |
| `release` | a tag `vX.Y.Z` | runs `e2e`, publishes the images to `ghcr.io/context2/saas/*` and the chart to `oci://ghcr.io/context2/charts`, and makes the GitHub release |
| `deploy` | by hand | installs or upgrades a released chart with `--atomic`, then runs `scripts/smoke.sh` |

`e2e` checks that every service is a ClusterIP with no ingress, that the five local volumes are bound, that every container has a CPU and
memory request, that the services answer, OpenObserve receives the gateway's telemetry, that the control plane registers the gateway, makes a tenant, pushes a plan and a model
rollout and mints a token, that the token reaches only its own organization and nothing a customer can read names a model or a provider,
that the control plane and PostgreSQL restart without losing the tenant, and that the gateway scales to two replicas and upgrades cleanly.

`deploy` needs the secret `KUBE_CONFIG` (a base64 kubeconfig), the variable `SAAS_VALUES` (your values file) and an environment named
`production`; a cluster GitHub cannot reach needs a self-hosted runner, given as `runner`.

To release: set `GATEWAY_REF` and `CP_REF` in `versions.env` to the tags or commits to ship, merge, then `git tag v0.2.0 && git push origin v0.2.0`.

## Develop

```bash
helm dependency build charts/contextgw
helm lint charts/contextgw -f ci/values-e2e.yaml
helm template contextgw charts/contextgw -n saas -f ci/values-e2e.yaml | less
```

## Docs

[contextgw.cxt2.xyz/docs](https://contextgw.cxt2.xyz/docs)

## License

Proprietary: all rights reserved by CXT2.

The ThunderID schema scripts in `charts/contextgw/files/thunderid` are from [thunder-id/thunderid](https://github.com/thunder-id/thunderid) (Apache 2.0).
