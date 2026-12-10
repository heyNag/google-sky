# Runbook

Operational reference for managing your personal Google Cloud setup with `gsky`.

## Architecture Overview

- **Billing Anchor:** One open Cloud Billing account with **Auto-apply future Google Developer Program credits** enabled so monthly AI Pro ($10/mo) and AI Ultra ($40 or $100/mo) credits pool automatically across all projects.
- **Projects:**
  - `*-ai` (`gcloud` config `ai`): AI Studio, paid Gemini API keys (restricted to `generativelanguage.googleapis.com`), and API-billed agents.
  - `*-apps` (`gcloud` config `apps`): Firebase Studio workspaces, Firebase Auth/Hosting/Firestore, and scale-to-zero Cloud Run apps.
  - `*-infra` (`gcloud` config `infra`): Core platform layer (`stop-billing` function, Pub/Sub `billing-alerts`) plus personal infra (regional Tailscale exit nodes, Cloud DNS, Coldline/Archive backups).
  - `*-lab` (`gcloud` config `lab` / `default`): Colab dataset/checkpoint buckets, disposable sandbox experiments, and local workstation ADC quota project (including free dev-tooling APIs such as `developerknowledge.googleapis.com`).
- **Two-Tier Kill-Switch (`platform/stop-billing`):**
  - **100% of monthly budget:** Unlinks all workload projects (`*-ai`, `*-apps`, `*-lab`, plus any other linked projects) while keeping `*-infra` online.
  - **120% of monthly budget:** Unlinks `*-infra` too if spend continues to climb.

## Plan-Tier Monthly Budget Caps (INR)

Update your single budget in one place (`gsky budget <amount>`):

| Plan | Monthly Credit | Recommended Cap | Command |
| --- | --- | --- | --- |
| Google AI Pro (conservative) | $10 / mo | ₹500 | `gsky budget 500` |
| Google AI Pro (full allowance) | $10 / mo | ₹900 | `gsky budget 900` |
| Google AI Ultra 5x | $40 / mo | ₹3,500 | `gsky budget 3500` |
| Google AI Ultra 20x | $100 / mo | ₹8,800 | `gsky budget 8800` |

> INR caps above are approximate guidance — periodically verify them against your current Google Developer Program / AI Ultra monthly credit grants and FX rate.

## Cold-Start Bootstrap (Day-Zero Setup)

Run these one-time commands on a fresh account to wire the `stop-billing` kill-switch in your `*-infra` project before running `gsky init` and `gsky deploy-killswitch`:

```bash
INFRA_PROJECT="<infra-project>"
BILLING_ACCOUNT="<billing-account-id>"   # e.g. 012345-6789AB-CDEF01
BUDGET_AMOUNT="900INR"                   # adjust to your plan tier
SA="billing-killer@${INFRA_PROJECT}.iam.gserviceaccount.com"

# 1. Enable the 7 required kill-switch runtime/deploy APIs on *-infra
#    (also enable billingbudgets.googleapis.com on whichever project you run 'gcloud billing budgets' from, e.g. *-infra or *-lab)
gcloud services enable \
  cloudbilling.googleapis.com \
  cloudbuild.googleapis.com \
  cloudfunctions.googleapis.com \
  eventarc.googleapis.com \
  run.googleapis.com \
  pubsub.googleapis.com \
  artifactregistry.googleapis.com \
  --project="$INFRA_PROJECT" --quiet

# 2. Create the Pub/Sub topic for budget notifications
gcloud pubsub topics create billing-alerts --project="$INFRA_PROJECT" --quiet

# 3. Create the billing-killer service account and grant minimal required IAM roles
gcloud iam service-accounts create billing-killer \
  --project="$INFRA_PROJECT" \
  --display-name="Billing Kill-Switch" \
  --quiet

gcloud projects add-iam-policy-binding "$INFRA_PROJECT" \
  --member="serviceAccount:${SA}" \
  --role="roles/eventarc.eventReceiver" --quiet

gcloud projects add-iam-policy-binding "$INFRA_PROJECT" \
  --member="serviceAccount:${SA}" \
  --role="roles/run.invoker" --quiet

# Billing Account Administrator lets stop-billing dynamically list and unlink any
# project linked to this billing account without per-project IAM bindings.
gcloud billing accounts add-iam-policy-binding "$BILLING_ACCOUNT" \
  --member="serviceAccount:${SA}" \
  --role="roles/billing.admin" --quiet

# 4. Create the single account-wide monthly budget linked to billing-alerts
#    (--threshold-rule percent is 1.0-based: 0.50 = 50%, 1.20 = 120%)
gcloud billing budgets create \
  --billing-account="$BILLING_ACCOUNT" \
  --display-name="Monthly Guardrail" \
  --budget-amount="$BUDGET_AMOUNT" \
  --calendar-period=month \
  --credit-types-treatment=exclude-all-credits \
  --threshold-rule=percent=0.50 \
  --threshold-rule=percent=0.80 \
  --threshold-rule=percent=1.00 \
  --threshold-rule=percent=1.20 \
  --notifications-rule-pubsub-topic="projects/${INFRA_PROJECT}/topics/billing-alerts" \
  --quiet

# 5. Save local config, deploy stop-billing, and verify end-to-end health (read-only)
gsky init
gsky deploy-killswitch
gsky doctor
```

## Everyday Operations

```bash
# Switch active gcloud project context
gcloud config configurations activate infra   # ai | apps | infra | lab | default

# Check current budget, linked projects, and idle-resource audit (VMs, Disks, Run, IPs, Buckets)
gsky status

# Verify local config and kill-switch wiring (strictly read-only)
gsky doctor

# Update single monthly budget guardrail
gsky budget 900

# Recover after a kill-switch event (relink all configured projects)
gsky relink

# Redeploy platform/stop-billing after editing main.py
gsky deploy-killswitch

# Manage Tailscale exit nodes in *-infra (across any GCP zone)
gsky exit-node list
gsky exit-node create                           # interactive numbered location picker (TTY); or pass profile/--zone
gsky exit-node start gc-exit-mumbai
gsky exit-node stop gc-exit-mumbai
gsky exit-node delete                           # interactive numbered picker (TTY); or pass <name> [--yes]

# Manage US Always Free Colab dataset buckets in *-lab
gsky lab-bucket create                          # gs://exp-colab-<lab-project> in us-west1 (soft-delete=0)
gsky lab-bucket list
gsky lab-bucket clean                           # empty objects, keep bucket (or 'lab-bucket delete')

# Shell tab-completion (also installed automatically for Zsh by 'make install')
gsky completion zsh                             # or 'gsky completion bash'
```

## Tailscale Exit Nodes (Always Free US + On-Demand / Ephemeral Regions)

All nodes share the `tailscale-exit` firewall rules (UDP `41641`, IAP-only TCP `22`, deny public SSH), `service=tailscale` label, `--no-service-account --no-scopes`, `STANDARD` network tier, and ephemeral external IP:

| Profile | Instance | Zone | Default Machine | Boot Disk | Cost Guidance |
| --- | --- | --- | --- | --- | --- |
| `us-west1` (`us`) | `gc-exit-us-west1` | `us-west1-b` | `e2-micro` | `30GB pd-standard` | Always Free (`STANDARD` only) |
| `mumbai` (`asia-south1`) | `gc-exit-mumbai` | `asia-south1-b` | `e2-micro` | `10GB pd-standard` | Stop or delete when idle |
| `delhi` (`asia-south2`) | `gc-exit-delhi` | `asia-south2-a` | `e2-micro` | `10GB pd-standard` | Stop or delete when idle |
| `singapore` (`sg`, `asia-southeast1`) | `gc-exit-singapore` | `asia-southeast1-b` | `e2-micro` | `10GB pd-standard` | Ephemeral / stop when idle |
| `bangkok` (`bkk`, `asia-southeast3`) | `gc-exit-bangkok` | `asia-southeast3-a` | `n4-highcpu-2` | `10GB hyperdisk-balanced` | 4th-gen only; **use `--spot` + `delete` when done** |
| `tokyo` (`asia-northeast1`) | `gc-exit-tokyo` | `asia-northeast1-a` | `e2-micro` | `10GB pd-standard` | Ephemeral / stop when idle |
| `london` (`europe-west2`) | `gc-exit-london` | `europe-west2-a` | `e2-micro` | `10GB pd-standard` | Ephemeral / stop when idle |
| `frankfurt` (`europe-west3`) | `gc-exit-frankfurt` | `europe-west3-a` | `e2-micro` | `10GB pd-standard` | Ephemeral / stop when idle |
| `sydney` (`australia-southeast1`) | `gc-exit-sydney` | `australia-southeast1-a` | `e2-micro` | `10GB pd-standard` | Ephemeral / stop when idle |

```bash
# Guided interactive picker in a terminal (location, smart Spot/Standard default, optional hostname, ACL tags & silent TS_AUTHKEY)
gsky exit-node create

# Always Free US node (e2-micro, us-west1-b, 30GB pd-standard, STANDARD)
gsky exit-node create us-west1

# On-demand e2-micro nodes (add --spot for Spot VM pricing)
gsky exit-node create mumbai                    # asia-south1-b (or --spot)
gsky exit-node create delhi                     # asia-south2-a (or --spot)

# Bangkok (4th-gen only: n4-highcpu-2 + 10GB hyperdisk-balanced; prefer --spot + delete)
gsky exit-node create bangkok --spot            # asia-southeast3-a -> gc-exit-bangkok (alias: bkk)

# Any GCP zone (override --machine-type and --disk-type for other 4th-gen-only zones)
gsky exit-node create --zone=europe-north1-a --name=finland --spot
gsky exit-node create --zone=me-central2-a --name=dammam --machine-type=n4-highcpu-2 --disk-type=hyperdisk-balanced --spot

# Default interactive enrollment over IAP SSH (printed by create)
gcloud compute ssh <instance-name> \
  --project=<infra-project> \
  --zone=<zone> \
  --tunnel-through-iap \
  --command="sudo tailscale up --advertise-exit-node"

# Optional automated enrollment, custom Tailscale hostname & ACL tags
# (never persist TS_AUTHKEY in git or config.env; passed via file: over IAP SSH stdin)
# Tip: set GSKY_TAILSCALE_TAGS="tag:exit-node" and optional GSKY_TS_AUTHKEY_OP_REF="op://Vault/Item/field"
#      in ~/.config/gsky/config.env (see config.env.example) for zero-paste 1Password Touch ID enrollment.
TS_AUTHKEY="tskey-auth-..." gsky exit-node create us-west1 --tailscale-hostname=gc-us-west1 --advertise-tags=tag:exit-node
TS_AUTHKEY="tskey-auth-..." gsky exit-node create bangkok --spot --tailscale-hostname=gc-bangkok --advertise-tags=tag:exit-node

# Tear down an ephemeral node completely (best-effort tailscale logout if RUNNING + VM + boot disk; keeps shared firewall rules)
gsky exit-node delete gc-exit-bangkok
```

Approve new exit nodes in the [Tailscale Admin Console](https://login.tailscale.com/admin/machines). Keep on-demand `e2-micro` nodes stopped (`gsky exit-node stop <name>`) when idle, and **always delete non-`e2-micro` nodes** (like `gc-exit-bangkok`, which uses `n4-highcpu-2` + `hyperdisk-balanced`) when finished so neither compute nor Hyperdisk charges accumulate. Verify removal in the Tailscale Admin Console if deleting an already-stopped non-ephemeral node.

- **OS Patching / Cattle Refresh (`gc-exit-us-west1`):** Treat even the long-lived Always Free US node as cattle rather than installing `unattended-upgrades` on a 1 GB `e2-micro`. Periodically refresh kernel, base OS packages, and `tailscale` cleanly in ~60 seconds with `gsky exit-node delete gc-exit-us-west1 && gsky exit-node create us-west1 ...`.
- **Optional VPC Default-Firewall Hygiene:** `provision.sh` creates `deny-tailscale-public-ssh` (priority `1100`) so port 22 is blocked publicly even on a fresh `default` VPC. If `*-infra` only hosts `tailscale-exit` VMs, you may manually delete unused default rules (`default-allow-rdp`, `default-allow-ssh`, `default-allow-internal`) — `provision.sh` never deletes default VPC rules automatically.

## Cloud DNS & Backups (`*-infra`)

```bash
# Provision single public Cloud DNS managed zone (label: service=dns) and print NS records
./infra/dns/provision-zone.sh --domain=example.com

# Provision regional Coldline/Archive backup bucket with lifecycle tiering (label: service=backups)
./infra/backups/provision-bucket.sh

# Sync local backups (always preview with --dry-run first)
gcloud storage rsync --recursive --dry-run ~/Backups/ gs://<infra-project>-backups/workstation/
```

## Colab Dataset & Checkpoint Buckets (`*-lab`)

Provision throwaway US Always Free (`us-west1`/`us-central1`/`us-east1`, 5 GB `STANDARD`, `--soft-delete-duration=0`, 30-day auto-expiry) buckets for Colab notebooks:

```bash
gsky lab-bucket create                          # gs://exp-colab-<lab-project> in us-west1
gsky lab-bucket create vision --expire-days=14  # gs://exp-vision-<lab-project>
gsky lab-bucket list
gsky lab-bucket clean vision                    # empty objects, keep bucket
gsky lab-bucket delete vision --yes             # remove bucket and all objects
```

## Local Dev Tooling & ADC (`*-lab`)

Anchor local Application Default Credentials (`~/.config/gcloud/application_default_credentials.json`) to `*-lab` so global workstation SDK/MCP tooling (such as the Google Cloud Developer Knowledge MCP server) keeps blast radius isolated from `*-infra`, `*-ai`, and `*-apps`:

```bash
# One-time browser sign-in creating local ADC anchored to *-lab
gcloud auth application-default login --project=<lab-project>

# Enable the free Developer Knowledge API on *-lab (required by the MCP server)
gcloud services enable developerknowledge.googleapis.com --project=<lab-project>

# Switch ADC quota project later without re-authenticating (e.g. if *-lab is recreated)
gcloud auth application-default set-quota-project <lab-project>
```

## Console & Credits Portals

- [Cloud Billing Console](https://console.cloud.google.com/billing)
- [Google Developer Program Benefits](https://me.developers.google.com/benefits) (monthly grants & expiry)
- [Google AI Studio](https://aistudio.google.com/)
- [Tailscale Admin Console](https://login.tailscale.com/admin/machines)
