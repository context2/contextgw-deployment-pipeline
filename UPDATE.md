# Update: before and now

## Round 2: plans per organization, subscriptions, a customer portal, our own sign-in pages

This update makes every organization a thing of its own: its own plan, its own limits, its own subscription. Customers pay with
Stripe from a portal in the control plane, invite people into their organizations, and sign in on pages that look like the product.

| | Live today | This update |
|---|---|---|
| Chart | `0.3.1` | `0.4.0` (both images and the sign-in branding), then `0.4.1` (our sign-in pages) |
| Gateway image | `ghcr.io/context2/cxt2/gateway:0.12.0` | `:0.13.0` (control adapter 3) |
| Control plane image | `ghcr.io/context2/cxt2/control:0.4.0` | `:0.5.0` |

### Organizations and plans

| Before | Now |
|---|---|
| A new organization took its parent's plan. Three organizations under Pro meant three times Pro's limits. | Every new organization, main or not, starts on **Free**. It changes plan only when its owner subscribes or an operator sets it. |
| Limits were the parent's. | Each organization's limits come from its own plan. Only the number of organizations is counted for the whole tenant, from the main organization's plan. |
| Billing had one row per tenant and one manual invoice a month. | Billing has one row per organization: plan, subscription status and renewal date. Manual invoices stay for custom deals. |
| Plans were three fixed ids. | Operators add plans, and switch each one on or off and public or hidden. A plan that is switched off keeps its current subscribers. |
| Intelligence was on or off per plan. | Each intelligence feature can be switched per plan, and per organization by an operator. Provider tokens are counted per organization per day. |

### Subscriptions and the customer portal

| Before | Now |
|---|---|
| Anyone who was not an operator was refused by the control plane (403). | They get the **customer portal** at `control.cxt2.xyz/account`: their organizations, plans, billing, invoices and profile. They see only what they own or belong to. |
| Stripe made one invoice by hand. | Stripe Checkout starts a subscription per organization, and the Stripe billing portal changes or cancels it. Signed webhooks set the plan. Upgrades are charged at once; downgrades and cancellations wait for the end of the period. A failed last payment or a cancellation puts the organization back on Free, and keeps its data. |
| | The webhook is registered by the control plane itself, with its secret sealed in its state. No new secret is needed. `STRIPE_WEBHOOK_SECRET` is optional, for a webhook made by hand. |
| | Stripe stays in **test mode** until the live key replaces `STRIPE_SECRET_KEY`. |

### People

| Before | Now |
|---|---|
| An invited person joined the inviter's organization instead of getting a tenant, and someone with a tenant could never accept an invite. | Everyone gets their own tenant. An invitation waits until the person accepts it in the console; they become a **member** with a role and switch between their organizations. Members never pay and never see billing. |
| One invite per email. | One invite per email and organization. |
| The control plane's Agents page read only ThunderID, which had none. | It also lists the agents that hold tokens on the gateway, with a Source column and the tenant and organization of each. |
| Gateways could only be registered. | Their name, address and region can be edited, and their secret rotated without downtime. |

### Sign-in

| Before | Now |
|---|---|
| ThunderID's stock pages, with its own name and look. | After each upgrade a job brands ThunderID's pages (theme, logo, texts) and sets our sign-in, sign-up and recovery flows. Sign-up asks for first name, last name, work email and password, and links the Terms and Privacy pages. |
| | With `identity.customGate: true` sign-in uses our own pages on the console host. The browser talks to ThunderID directly. Rolling back is setting it to `false`. |
| The console's Settings page held tokens, apps and "Signed in as". | An **Account** page: profile, organization, invitations, memberships, tokens, apps and sign out. Plans, billing and deleting the account are in the portal. |

### The chart

| Before | Now |
|---|---|
| | `identity.customGate`, `identity.sameOriginFlow`, `identity.termsUrl`, `identity.privacyUrl`, `identity.verifyEmail`. |
| | `thunderid.branding.enabled` and `thunderid.branding.image` (empty means the gateway's image). |
| | `controlPlane.portal` (default on). The control plane always gets `CP_CONSOLE_URL`, and `CP_STRIPE_WEBHOOK_SECRET` when the Stripe Secret has it. |
| New ThunderID apps put `email, name, groups` in the ID token. | They add `given_name` and `family_name`. The branding job does the same for the live apps. |
| The test checked adapter 2. | The test also checks adapter 3, per-organization plans, invites and members through the gateway's API, the portal's roles, Stripe (skipped without a test key) and the calls our sign-in pages make. Each new check skips, with its reason, while the pinned sources predate it. |

### What customers see

| Before | Now |
|---|---|
| Pages told customers to "set URL and Model in values.yaml", named modules such as presidio, and showed model names. | Customers see only product names and a short status: Available, Not available yet, Installing, Installed, Not on your plan. Setup words, setting names, module names and model names are gone from the screens and from what the API sends a customer. Self-hosted installs keep the technical text. |
| An "Ask the model" panel showed a model name, a source count and "Change in Models". | It is gone for customers, and its API refuses them. Models and providers stay in the control plane, for operators only. |
| The Agents page listed `control:control-plane`, the control plane's own login on the gateway. | Names that start with `control:` are hidden from every customer list, count and usage view. |
| Explanations were abstract ("Memories belong to one agent acting for one user and are kept until forgotten"). | Every description in the console and the customer portal is rewritten in plain words, 6 to 8 words, one line. A check flags long descriptions and jargon. |
| Empty states had long sentences. | One pattern: a title of 2 to 3 words, one short sentence, one button. |
| The organization table had eight columns and three icons. | Name and handle, plan, status and one usage line. A row opens the organization's page, where it is configured, locked or deleted. |
| Loaders sat in odd places in the control plane. | One loader pattern: centered in the content area, inside the button for saves, a placeholder of the same size for tables, no spinner after an error. |
| The browser tab read "Context Gateway (.) Control". | It reads "Context Gateway Control". |

### Security fixes

A review of the new portal and billing code found one serious problem and nine smaller ones. All ten are fixed.

| Found | Now |
|---|---|
| The first person to sign in could become the operator admin, matched by an email that was never checked as verified, while sign-up was open. | The admin is stored by ThunderID person id, and an email counts only when it is verified. With sign-up open, the first-admin fallback needs `CP_FIRST_ADMIN_EMAIL`. Your existing admin is moved to the person id at the next sign-in, so they are not locked out. |
| A customer could delete a tenant they did not own. | Only the owner can close a tenant. Anyone else only removes their own data. |
| Slow Stripe or gateway calls held the control plane's global lock. | Network calls happen outside the lock. |
| The webhook read a body of any size. | It refuses bodies over 1 MB. |
| A customer could make the control plane call every gateway on demand. | Lookups are cached, shared between callers and rate limited. |
| A webhook that failed halfway left half-saved state. | The change is rolled back, the event id is logged and Stripe retries. |
| Members saw each other's full emails. | Only the owner sees them. |
| `CP_AUTH=off` ran on any address. | It refuses to start unless the control plane listens on a loopback address. |

The review found no way for a customer to reach another tenant's data, to forge a webhook, or to change a price.

### New setting

| Setting | What |
|---|---|
| `CP_FIRST_ADMIN_EMAIL` | The verified email (or person id) that may become the first admin on a fresh install while sign-up is open. The chart passes it to the control plane. People in the `cp-admin` group still become admin through the group. |

### Order

1. Release the gateway `0.13.0`, then the control plane `0.5.0`, then chart `0.4.0` with both and the branding job on. The gateway comes first because the control plane's portal and Agents page need what it adds.
2. Deploy chart `0.4.0` as an upgrade, with `customGate` still off. Nobody's sign-in changes; ThunderID's pages only look different. Check that the existing tenant still signs in and a new organization is on Free, that a customer sees the portal and only their organizations, that a test-card Checkout puts an organization on Basic, that a downgrade waits for the period end, and that the Agents page lists the gateway's agents.
3. Chart `0.4.1`: `identity.customGate: true`, only after the check above passes. Try sign-in, sign-up, forgot password, the control plane and ThunderID's admin console. Setting it back to `false` rolls it back.
5. Later: the live Stripe key, `identity.verifyEmail` after a mail test, and the Stripe Dashboard's "cancel after the last retry".

### To know

- **No new required secret.** `CP_SECRET_KEY` is still recommended: without it the webhook secret is sealed with a key derived from the session secret.
- **Existing data.** Organizations keep the plan they have. Invited people get their own tenant on their next sign-in and keep their membership. Old invites are read as before and rewritten on the next change.
- **Our sign-in pages are global in ThunderID**, its own admin console included. Pages ours do not know hand over to ThunderID's.
- **The Terms and Privacy pages** at `cxt2.xyz/terms` and `cxt2.xyz/privacy` must exist before sign-up links to them.
- **Untested against the real services:** Stripe outside its test fakes, our sign-in pages in a real browser, ThunderID's CORS for the console's origin, mail from ThunderID through Resend, and that the control plane and the gateway see the same `sub` for a person.
- **One control plane replica.** Webhook handling assumes it.

## Round 1: tenants and self-service (chart 0.3.1, live)

This update turns the deployment into a self-service SaaS. Everyone who registers is a tenant, with no approval, and the control plane sees them, bills them and lists their agents.

| | Live today | This update |
|---|---|---|
| Chart | `0.2.11` | `0.3.1` |
| Gateway image | `ghcr.io/context2/cxt2/gateway:0.11.1` | `:0.12.0` |
| Control plane image | `ghcr.io/context2/cxt2/control:0.3.1` | `:0.4.0` |

### Tenants and sign-up

| Before | Now |
|---|---|
| A person who signed in landed in "waiting for approval" and an admin had to approve them (`cx link`, Users page). | No approval. The first sign-in creates the person's own workspace: a top-level organization, with the person as its admin. |
| Everyone who signed in shared one organization (`root`). | Each tenant has its own organization (`u-` and 12 characters), and the same one on every sign-in. A tenant cannot see another tenant's organizations. |
| No limit on organizations. | A plan limit `orgs`: 3 per tenant, its own included. The fourth is refused (429 on the gateway, 409 in the control plane). |
| No first-run guidance. | A three-step onboarding (name the workspace, add organizations "1 of 3", next steps) and a "Getting started" checklist on Overview. |
| The Organizations page showed the marketplace picture when empty. | A tree of organizations, an "n of 3" meter, an empty state with a "Create organization" action, invites and an organization switcher. |
| Every new account would have been on Basic at $49. | A **Free** plan is the default for sign-ups and adopted tenants (3 organizations, 1 space, 3 tokens, 200 documents, 30 requests a minute, 200 searches a day, no intelligence). Nothing is charged automatically. |

Turn it off with `gateway.tenants.enabled: false` in the chart. A plain gateway install, with the setting off, behaves as before.

### Control plane

| Before | Now |
|---|---|
| Tenants existed only when an operator created them or someone used the sign-up form. | The control plane adopts every tenant and its organizations from the gateway on its poll (every 60 seconds), keyed by gateway and organization. Adopted tenants appear in Tenants, Billing and Usage. |
| No agents view. | An **Agents** page in the Fleet menu, reading ThunderID's agents, with search and tenant and status filters, an empty state, and a clear message if ThunderID denies the call. Agent counts show on Overview and Tenant. |
| The Models page showed the rollout only. | Two tabs: **Rollout** and **Organizations** (tenant, gateway, plan, models), each with an on-brand empty state. |
| Plugin installs failed with `502 Bad Gateway`: the control plane waited 15 seconds for a `pip install` that takes minutes. | Installs run as background jobs. The row shows "Installing" with a spinner, the result appears when it ends, and it resumes after a page reload. A slow gateway gives a clear 504, never a bare 502. |
| Billing covered tenants created by hand. | Adopted tenants and their organizations are billed too. Free tenants show $0. There is still no "Create invoice" button, and nothing is invoiced automatically. |
| Page descriptions were long and wrapped. | Every page and section description is six or seven words. |

### Names and addresses

| Before | Now |
|---|---|
| Console at `https://console.cxt2.xyz/console/` | `https://console.cxt2.xyz/` (old `/console/...` links redirect). |
| Images `ghcr.io/context2/contextgw` and `contextgw-cp` | `ghcr.io/context2/cxt2/gateway` and `ghcr.io/context2/cxt2/control` (the old names keep their tags and get no new ones). |
| Chart `oci://ghcr.io/context2/charts/...` | `oci://ghcr.io/context2/cxt2/charts/saas`. |
| Kubernetes objects named `contextgw-...` | `gateway`, `control`, `database`, `console-tls` and so on; volumes `saas-r2-...`. |
| ThunderID at `thunderid.cxt2.xyz`; OpenObserve login `root@contextgw.local` | `thunder.cxt2.xyz`; `admin@cxt2.xyz`. |
| API document and discovery document public | Hidden (404). The token key set stays public. |

### Platform

| Before | Now |
|---|---|
| PostgreSQL on the bucket: first start took over an hour and the install kept failing. | PostgreSQL on the server's local disk. The gateway, OpenObserve and ThunderID keys stay on R2 (3 GB, 5 GB, 16 MB). |
| The gateway was registered in the control plane by hand. | The control plane registers it from the chart and connects it by itself. |
| Sign-in to both apps failed (`Authentication flow is not configured`, then `invalid_grant` on a short PKCE value). | Both sign in end to end. The console's ThunderID app takes sign-ups. |
| Actions on old Node 20 versions. | Latest majors (Node 24). |

### What happens next

1. The releases finish: gateway `v0.12.0`, control plane `v0.4.0` and chart `v0.3.1`. The chart's test builds both from source and runs the new checks.
2. The chart is deployed to your cluster as an **upgrade** of the live install. No volume or object name changes, so it doesn't repeat the StatefulSet failure from `0.2.9`.
3. Everything is then tested against your live server: a new sign-in becomes a tenant without approval, the control plane adopts it, a plugin installs in the background, the Agents page lists ThunderID's agents.

### To know

- **Existing signed-in people.** Someone already "pending" before the upgrade becomes a tenant on their next sign-in. Operators (people with a platform role) get no tenant.
- **Replicas.** A new organization reaches other gateway pods within 30 seconds.
- **Plugin jobs** use a lock on one node's shared volume, so they assume a single node.
- **Not covered yet:** a scheduled monthly invoice, Stripe webhooks, proration on plan changes, pricing for anything but searches. A tenant with 3 organizations gets 3 times the per-organization limits.
- **Untested against the real services:** mail through Resend, a browser sign-in by you, whether ThunderID's `sub` equals the agent's owner id, and ThunderID's `/agent-types` response.
