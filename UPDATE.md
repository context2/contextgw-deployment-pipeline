# Update: before and now

This update turns the deployment into a self-service SaaS. Everyone who registers is a tenant, with no approval, and the control plane sees them, bills them and lists their agents.

| | Live today | This update |
|---|---|---|
| Chart | `0.2.11` | `0.3.1` |
| Gateway image | `ghcr.io/context2/cxt2/gateway:0.11.1` | `:0.12.0` |
| Control plane image | `ghcr.io/context2/cxt2/control:0.3.1` | `:0.4.0` |

## Tenants and sign-up

| Before | Now |
|---|---|
| A person who signed in landed in "waiting for approval" and an admin had to approve them (`cx link`, Users page). | No approval. The first sign-in creates the person's own workspace: a top-level organization, with the person as its admin. |
| Everyone who signed in shared one organization (`root`). | Each tenant has its own organization (`u-` and 12 characters), and the same one on every sign-in. A tenant cannot see another tenant's organizations. |
| No limit on organizations. | A plan limit `orgs`: 3 per tenant, its own included. The fourth is refused (429 on the gateway, 409 in the control plane). |
| No first-run guidance. | A three-step onboarding (name the workspace, add organizations "1 of 3", next steps) and a "Getting started" checklist on Overview. |
| The Organizations page showed the marketplace picture when empty. | A tree of organizations, an "n of 3" meter, an empty state with a "Create organization" action, invites and an organization switcher. |
| Every new account would have been on Basic at $49. | A **Free** plan is the default for sign-ups and adopted tenants (3 organizations, 1 space, 3 tokens, 200 documents, 30 requests a minute, 200 searches a day, no intelligence). Nothing is charged automatically. |

Turn it off with `gateway.tenants.enabled: false` in the chart. A plain gateway install, with the setting off, behaves as before.

## Control plane

| Before | Now |
|---|---|
| Tenants existed only when an operator created them or someone used the sign-up form. | The control plane adopts every tenant and its organizations from the gateway on its poll (every 60 seconds), keyed by gateway and organization. Adopted tenants appear in Tenants, Billing and Usage. |
| No agents view. | An **Agents** page in the Fleet menu, reading ThunderID's agents, with search and tenant and status filters, an empty state, and a clear message if ThunderID denies the call. Agent counts show on Overview and Tenant. |
| The Models page showed the rollout only. | Two tabs: **Rollout** and **Organizations** (tenant, gateway, plan, models), each with an on-brand empty state. |
| Plugin installs failed with `502 Bad Gateway`: the control plane waited 15 seconds for a `pip install` that takes minutes. | Installs run as background jobs. The row shows "Installing" with a spinner, the result appears when it ends, and it resumes after a page reload. A slow gateway gives a clear 504, never a bare 502. |
| Billing covered tenants created by hand. | Adopted tenants and their organizations are billed too. Free tenants show $0. There is still no "Create invoice" button, and nothing is invoiced automatically. |
| Page descriptions were long and wrapped. | Every page and section description is six or seven words. |

## Names and addresses

| Before | Now |
|---|---|
| Console at `https://console.cxt2.xyz/console/` | `https://console.cxt2.xyz/` (old `/console/...` links redirect). |
| Images `ghcr.io/context2/contextgw` and `contextgw-cp` | `ghcr.io/context2/cxt2/gateway` and `ghcr.io/context2/cxt2/control` (the old names keep their tags and get no new ones). |
| Chart `oci://ghcr.io/context2/charts/...` | `oci://ghcr.io/context2/cxt2/charts/saas`. |
| Kubernetes objects named `contextgw-...` | `gateway`, `control`, `database`, `console-tls` and so on; volumes `saas-r2-...`. |
| ThunderID at `thunderid.cxt2.xyz`; OpenObserve login `root@contextgw.local` | `thunder.cxt2.xyz`; `admin@cxt2.xyz`. |
| API document and discovery document public | Hidden (404). The token key set stays public. |

## Platform

| Before | Now |
|---|---|
| PostgreSQL on the bucket: first start took over an hour and the install kept failing. | PostgreSQL on the server's local disk. The gateway, OpenObserve and ThunderID keys stay on R2 (3 GB, 5 GB, 16 MB). |
| The gateway was registered in the control plane by hand. | The control plane registers it from the chart and connects it by itself. |
| Sign-in to both apps failed (`Authentication flow is not configured`, then `invalid_grant` on a short PKCE value). | Both sign in end to end. The console's ThunderID app takes sign-ups. |
| Actions on old Node 20 versions. | Latest majors (Node 24). |

## What happens next

1. The releases finish: gateway `v0.12.0`, control plane `v0.4.0` and chart `v0.3.1`. The chart's test builds both from source and runs the new checks.
2. The chart is deployed to your cluster as an **upgrade** of the live install. No volume or object name changes, so it doesn't repeat the StatefulSet failure from `0.2.9`.
3. Everything is then tested against your live server: a new sign-in becomes a tenant without approval, the control plane adopts it, a plugin installs in the background, the Agents page lists ThunderID's agents.

## To know

- **Existing signed-in people.** Someone already "pending" before the upgrade becomes a tenant on their next sign-in. Operators (people with a platform role) get no tenant.
- **Replicas.** A new organization reaches other gateway pods within 30 seconds.
- **Plugin jobs** use a lock on one node's shared volume, so they assume a single node.
- **Not covered yet:** a scheduled monthly invoice, Stripe webhooks, proration on plan changes, pricing for anything but searches. A tenant with 3 organizations gets 3 times the per-organization limits.
- **Untested against the real services:** mail through Resend, a browser sign-in by you, whether ThunderID's `sub` equals the agent's owner id, and ThunderID's `/agent-types` response.
