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

# Manage Tailscale exit nodes in *-infra (across US, Mumbai, and Delhi)
gsky exit-node list
gsky exit-node start gc-exit-mumbai
gsky exit-node stop gc-exit-mumbai
gsky exit-node start gc-exit-delhi
gsky exit-node stop gc-exit-delhi
```

## Tailscale Exit Nodes (Always Free US + On-Demand India)

All nodes share the `tailscale-exit` firewall rules (UDP `41641`, IAP-only TCP `22`, deny public SSH), `service=tailscale` label, `--no-service-account --no-scopes`, `STANDARD` network tier, and ephemeral external IP:

```bash
# Always Free US node (e2-micro, us-west1-b, 30GB pd-standard, STANDARD)
./infra/tailscale/provision-us-west1.sh

# On-demand India nodes (e2-micro, 10GB pd-standard; add --spot for Spot VM pricing)
./infra/tailscale/provision-mumbai.sh            # asia-south1-b (or --spot)
./infra/tailscale/provision-delhi.sh             # asia-south2-a (or --spot)

# Default interactive enrollment over IAP SSH (printed by the provisioning script)
gcloud compute ssh <instance-name> \
  --project=<infra-project> \
  --zone=<zone> \
  --tunnel-through-iap \
  --command="sudo tailscale up --advertise-exit-node"

# Optional automated enrollment (never persist TS_AUTHKEY in git or config.env)
TS_AUTHKEY="tskey-auth-..." ./infra/tailscale/provision-mumbai.sh --spot
```

Approve new exit nodes in the Tailscale Admin Console (`https://login.tailscale.com/admin/machines`), and keep `gc-exit-mumbai` / `gc-exit-delhi` stopped (`gsky exit-node stop <name>`) when not in use.

## Console & Credits Portals

- **Cloud Billing Console:** `https://console.cloud.google.com/billing`
- **Google Developer Program Benefits (monthly grants & expiry):** `https://me.developers.google.com/benefits`
- **Google AI Studio:** `https://aistudio.google.com/`
- **Tailscale Admin Console:** `https://login.tailscale.com/admin/machines`
