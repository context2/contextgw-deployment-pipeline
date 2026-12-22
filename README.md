# contextgw-deployment-pipeline

One Helm chart and the pipeline that tests, releases and deploys the Context Gateway SaaS. Everything runs in the `saas` namespace.

## What the chart installs

| Service | What it is | Address in the cluster | Public name (your ingress) |
|---|---|---|---|
| `contextgw` | The gateway, with the customers' console | `contextgw:8080` | `console.cxt2.xyz` |
| `contextgw-cp` | The control plane: tenants, plans, models, plugins, billing | `contextgw-cp:8200` | `control.cxt2.xyz` |
| `thunderid-service` | ThunderID, from its own published chart | `thunderid-service:8090` | `thunder.cxt2.xyz` |

They need two small things underneath, installed by the same chart: `postgres` (pgvector, one database per service) and `valkey`
(one shared cache, so every gateway replica counts rate limits together).

Every service is a **ClusterIP**. The chart makes no Ingress, Gateway or HTTPRoute: you manage those and point them at the
services above. ThunderID speaks plain HTTP inside the cluster, so end TLS at your ingress.

### Local storage

The chart makes the `local-storage` StorageClass and four PersistentVolumes on one node (`storage.node`, under `storage.basePath`):
PostgreSQL, the gateway's data, and the two small volumes ThunderID keeps its keys and secrets on. A hook Job makes the directories
with the owners each service runs as.

A local volume belongs to one node, so everything that keeps data runs there, and gateway replicas that share the gateway's volume run
on that node too. For more nodes, give the data services a replicated store (a managed PostgreSQL, or CloudNativePG) and drop the
gateway's volume.

### Scaling and what it costs

- The gateway keeps no state in the pod, so its replicas are interchangeable: a HorizontalPodAutoscaler runs 1 to 4 (`gateway.autoscaling`).
- Requests are small (gateway 200m CPU and 768Mi, control plane 25m and 96Mi, Valkey 10m and 32Mi, PostgreSQL 100m and 256Mi) and
  limits cap the memory.
- The control plane keeps its state as one document in PostgreSQL, so it runs as one replica.
- PostgreSQL is the part that does not scale out by itself: see above.

## Install

```bash
helm install contextgw oci://ghcr.io/context2/charts/contextgw --version 0.1.0 -n saas --create-namespace \
  --set storage.node=<the node name> -f my-values.yaml
```

`my-values.yaml` needs the control plane's sign-in (`controlPlane.auth.*`), or `controlPlane.auth.disabled: true` for a test.
Every setting is in [charts/contextgw/values.yaml](charts/contextgw/values.yaml).

The secrets are made on the first install and kept: `contextgw-db` (the database passwords and addresses) and `contextgw-control`
(what signs the control plane's calls to the gateway). Read them with the commands the install prints.

PostgreSQL, the volumes and the secrets are installed by `pre-install` hooks, because ThunderID's own setup Job needs the database
before anything else exists. They are made once and **an upgrade leaves them alone**; `helm uninstall` leaves them too, so the data
stays. To remove them for good: `kubectl -n saas delete statefulset/postgres svc/postgres cm/postgres-init secret/contextgw-db secret/contextgw-control`
and then the `contextgw-saas-*` PersistentVolumes and the `local-storage` class.

## The pipeline

| Workflow | When | What it does |
|---|---|---|
| `ci` | every push and pull request | `helm lint`, the rendered manifests against the Kubernetes schemas, no Ingress or non-ClusterIP service, `shellcheck` |
| `e2e` | every pull request, `main`, nightly, by hand | builds the gateway and the control plane from source (`versions.env`), installs the chart on a kind cluster, and runs `scripts/e2e.sh` |
| `release` | a tag `vX.Y.Z` | runs `e2e`, publishes the two images to `ghcr.io/context2/saas/*`, publishes the chart to `oci://ghcr.io/context2/charts`, and makes the GitHub release |
| `deploy` | by hand | installs or upgrades a released chart on your cluster with `--atomic` (it rolls back on failure), then runs `scripts/smoke.sh` |

`deploy` needs the secret `KUBE_CONFIG` (a base64 kubeconfig), the variable `SAAS_VALUES` (your values file) and an environment named
`production`. A cluster that is not reachable from GitHub needs a self-hosted runner: give its label as `runner`.

### What `e2e` checks

- what was deployed: ClusterIP services only, no ingress, the storage class and four bound volumes, a CPU and memory request on every
  container, every pod ready;
- the three services answer, and ThunderID serves its OpenID configuration;
- the control plane registers and connects the gateway, creates a tenant and an organization, pushes a plan change and a model
  rollout, and mints a token;
- that token works on the gateway, reaches only its own organization, and nothing a customer can read names a model or a provider;
- the control plane and PostgreSQL restart without losing the tenant;
- the gateway scales to two replicas that share the node's volume, and a `helm upgrade` rolls out cleanly.

### A release

1. Set `GATEWAY_REF` and `CP_REF` in `versions.env` to the tags or commits to ship, and merge.
2. Tag: `git tag v0.2.0 && git push origin v0.2.0`.
3. Run `deploy` with that version.

## Develop

```bash
helm dependency build charts/contextgw
helm lint charts/contextgw -f ci/values-e2e.yaml
helm template contextgw charts/contextgw -n saas -f ci/values-e2e.yaml | less
```
