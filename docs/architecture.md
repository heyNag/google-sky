# Architecture & Design Decisions

This document explains **why** the Google Cloud setup is structured this way, **where** any new resource should be created, and **how** new workloads must be provisioned.

## 1. Where to Create Any New Resource

| Workload / Resource | Target Project | `gcloud` Config | Provisioning Rule |
| --- | --- | --- | --- |
| Gemini API keys, AI Studio, API-billed agents | `*-ai` | `ai` | Enable `generativelanguage.googleapis.com` only; create one named, API-restricted key per app/tool; store secrets in 1Password. |
| Firebase Studio workspaces, web/mobile apps, Cloud Run services | `*-apps` | `apps` | Keep Cloud Run at `min-instances=0` so idle apps cost ₹0. Promote a major public app to its own `*-<app>-prod` project only when it outgrows `*-apps`. |
| Core platform guardrails (`stop-billing`, `billing-alerts`), Tailscale exit nodes, Cloud DNS, Coldline/Archive backups | `*-infra` | `infra` | Name exit nodes `gc-exit-<city\|region>` and label resources (`service=tailscale`, `service=dns`, `service=backups`). Keep 1 US `e2-micro` in Always Free; stop on-demand non-US `e2-micro` VMs when idle, and delete non-`e2-micro` nodes (e.g., Bangkok `n4-highcpu-2` + `hyperdisk-balanced`) when finished. |
| Colab dataset/checkpoint buckets, tutorials, throwaway tests, local workstation ADC & free dev-tooling APIs (e.g., Developer Knowledge MCP) | `*-lab` | `lab` / `default` | Prefix resources by experiment (`exp-<name>-*`, label `service=colab`). Anchor local ADC (`application_default_credentials.json`) here to limit global SDK blast radius. Safe to wipe or recreate anytime (re-enable `developerknowledge.googleapis.com` if recreated). |

## 2. How Quotas, Free Tier & Credits Stack

Route each workload to the lowest-cost layer first:

1. **AI Subscription Quotas (₹0 off Cloud credits):** Run ML/GPU notebooks in **Google Colab** (included monthly compute units), interactive prompting in **AI Studio** (*subscription* mode), coding in **Google Antigravity** / **Gemini Code Assist**, and prototyping in **Firebase Studio** (30 workspaces).
2. **Google Cloud Always Free Tier (₹0 off Cloud credits):** Use US free-tier regions (`us-west1`, `us-central1`, `us-east1`) when India latency isn't required (covers 1 `e2-micro` VM-month, 5 GB regional storage, 2M Cloud Run requests/month, 1 GB Firestore).
3. **Rolling Monthly Cloud Credits (Single Billing Account):** Google Developer Program credits ($10/mo on AI Pro; $40/mo on Ultra 5x; $100/mo on Ultra 20x; each grant valid 12 months) can only auto-apply to **one Cloud Billing account**. Keeping all projects linked to that single billing account pools credits across every workload automatically.
4. **Payment Method (Last Resort):** Only billed if all promotional credits are exhausted—prevented by the monthly budget and two-tier kill-switch.

## 3. Core Platform Guardrail (`platform/stop-billing`)

```mermaid
flowchart LR
    BUD["Single Monthly Budget<br/>(exclude-all-credits)"] -->|50% / 80% / 100% / 120%| PS["Pub/Sub Topic<br/>billing-alerts"]
    PS --> FN["Gen2 Cloud Run Function<br/>stop-billing (default: asia-south1)"]
    FN -->|"< 100%"| NOOP["Log only — no action"]
    FN -->|">= 100% (Tier 1)"| T1["Unlink all workload projects<br/>(*-ai, *-apps, *-lab, any other)<br/>Keep *-infra online"]
    FN -->|">= 120% (Tier 2)"| T2["Unlink *-infra too<br/>(full emergency stop)"]
```

- **One Budget for Everything:** A single monthly account-wide budget (`exclude-all-credits`, thresholds `50%`, `80%`, `100%`, `120%`) publishes to `projects/<infra>/topics/billing-alerts`. Never create duplicate budgets that can drift out of sync.
- **Dynamic Discovery:** `stop-billing` queries the Cloud Billing API at runtime for every project linked to the billing account. Any new project linked to the billing account is automatically protected with zero code changes.
- **Two-Tier Cutoff:**
  - **Tier 1 (`>= 100%`):** Unlinks all workload projects (`*-ai`, `*-apps`, `*-lab`, and any other linked projects) while keeping `*-infra` online so DNS, Tailscale, and `stop-billing` stay reachable.
  - **Tier 2 (`>= 120%`):** Unlinks `*-infra` as well if spend continues rising.
- **Zero Idle Cost:** Deployed as Gen2 Cloud Run (`min-instances=0`, `max-instances=1`, `256Mi`) inside the Always Free tier.

## 4. Checklist When Creating Anything New

1. **Pick the right project** from Section 1 (and activate its `gcloud` config: `ai`, `apps`, `infra`, or `lab`).
2. **If creating a brand-new project:** Link it to the single open billing account (`gsky` / `gcloud billing projects link`)—it automatically inherits the budget and `stop-billing` guardrail.
3. **Enable minimal APIs only:** Do not bulk-enable unused APIs.
4. **Label and name cleanly:** Use `gc-exit-<city|region>` for exit-node VMs, `exp-<experiment>-<lab-project>` for Colab buckets, and `service=<name>` labels (`service=tailscale`, `service=dns`, `service=backups`, `service=colab`) for cost visibility in Billing Reports.
5. **Keep secrets out of Git:** Never commit API keys, service account JSON keys, `~/.config/gcloud/application_default_credentials.json`, `~/.config/gsky/config.env`, or local DNS zone exports (`*.zone`); inject secrets via 1Password / environment variables.

## 5. Scaling Path (Pro → Ultra & Optional Organization)

- **Upgrading AI Pro → AI Ultra (5x or 20x):** Zero infrastructure migration. Higher monthly credit grants auto-apply to the same billing account—just run `gsky budget 3500` (Ultra 5x) or `gsky budget 8800` (Ultra 20x).
- **Organization (`No organisation` vs. custom domain):** Stay under the personal `@gmail.com` account while solo so AI Pro/Ultra quotas, Colab, AI Studio, and Cloud credits remain under one login. If collaborators or Folders are ever needed, create a free Cloud Identity Organization on your custom domain and migrate the existing projects and billing account into it.
