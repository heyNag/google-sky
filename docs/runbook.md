# Runbook

Operational reference for managing your personal Google Cloud setup with `gsky`.

## Architecture Overview

- **Billing Anchor:** One open Cloud Billing account with **Auto-apply future Google Developer Program credits** enabled so monthly AI Pro ($10/mo) and future Ultra ($40 or $100/mo) credits pool automatically across all projects.
- **Projects:**
  - `*-ai` (`gcloud` config `ai`): AI Studio, paid Gemini API keys (restricted to `generativelanguage.googleapis.com`), and API-billed agents.
  - `*-apps` (`gcloud` config `apps`): Firebase Studio workspaces, Firebase Auth/Hosting/Firestore, and scale-to-zero Cloud Run apps.
  - `*-infra` (`gcloud` config `infra`): Core platform layer (`stop-billing` function, Pub/Sub `billing-alerts`) plus personal infra (regional Tailscale exit nodes, Cloud DNS, coldline backups).
  - `*-lab` (`gcloud` config `lab` / `default`): Colab dataset/checkpoint buckets and disposable sandbox experiments.
- **Two-Tier Kill-Switch (`platform/stop-billing`):**
  - **100% of monthly budget:** Unlinks all workload projects (`*-ai`, `*-apps`, `*-lab`, plus any future project) while keeping `*-infra` online.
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

# Manage Tailscale exit nodes in *-infra
gsky exit-node list
gsky exit-node stop gc-exit-us-west1
gsky exit-node start gc-exit-us-west1
```

## Tailscale Exit Node (Always Free US)

Provision `gc-exit-us-west1` (`e2-micro`, `us-west1-b`, `30GB pd-standard`, `STANDARD` network tier, ephemeral IP, UDP `41641` + IAP-only SSH):

```bash
# Default: interactive one-time browser login (prints IAP SSH enrollment command)
./infra/tailscale/provision-us-west1.sh

# Enroll over IAP SSH (printed by the provisioning script)
gcloud compute ssh gc-exit-us-west1 \
  --project=<infra-project> \
  --zone=us-west1-b \
  --tunnel-through-iap \
  --command="sudo tailscale up --advertise-exit-node"

# Optional automated enrollment (never persist TS_AUTHKEY in git or config.env)
TS_AUTHKEY="tskey-auth-..." ./infra/tailscale/provision-us-west1.sh
```

Approve the exit node in the Tailscale Admin Console (`https://login.tailscale.com/admin/machines`). On-demand India exit nodes (`gc-exit-mumbai` / `gc-exit-delhi`) are deferred to a future follow-up.

## Console & Credits Portals

- **Cloud Billing Console:** `https://console.cloud.google.com/billing`
- **Google Developer Program Benefits (monthly grants & expiry):** `https://me.developers.google.com/benefits`
- **Google AI Studio:** `https://aistudio.google.com/`
- **Tailscale Admin Console:** `https://login.tailscale.com/admin/machines`
