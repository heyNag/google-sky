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

## Everyday Operations

```bash
# Switch active gcloud project context
gcloud config configurations activate infra   # ai | apps | infra | lab | default

# Check current budget, linked projects, and idle-resource audit
gsky status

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
# Guided interactive picker in a terminal (location, smart Spot/Standard default, optional silent TS_AUTHKEY)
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

# Optional automated enrollment & ACL tags (never persist TS_AUTHKEY in git or config.env; passed via file: over IAP SSH stdin)
TS_AUTHKEY="tskey-auth-..." gsky exit-node create bangkok --spot --advertise-tags=tag:exit-node

# Tear down an ephemeral node completely (best-effort tailscale logout if RUNNING + VM + boot disk; keeps shared firewall rules)
gsky exit-node delete gc-exit-bangkok
```

Approve new exit nodes in the [Tailscale Admin Console](https://login.tailscale.com/admin/machines). Keep on-demand `e2-micro` nodes stopped (`gsky exit-node stop <name>`) when idle, and **always delete non-`e2-micro` nodes** (like `gc-exit-bangkok`, which uses `n4-highcpu-2` + `hyperdisk-balanced`) when finished so neither compute nor Hyperdisk charges accumulate. Verify removal in the Tailscale Admin Console if deleting an already-stopped non-ephemeral node.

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
