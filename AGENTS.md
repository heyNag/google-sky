# AGENTS.md — google-sky Operating Rules

Read this file and [`docs/architecture.md`](docs/architecture.md) before creating, modifying, or deleting any Google Cloud resource. Use [`docs/runbook.md`](docs/runbook.md) for everyday operations.

## Core Architecture

1. **Single Billing Account:** Keep one open Cloud Billing account as the billing anchor so rolling monthly Google Developer Program credits (Google AI Pro / Ultra) pool across all projects automatically.
2. **Four Project Boundaries (Blast-Radius Isolation):**
   - `*-ai`: Google AI Studio, paid Gemini API keys (named and restricted to `generativelanguage.googleapis.com`), and API-billed agents. Never run unrelated infra here.
   - `*-apps`: Firebase Studio workspaces, Firebase Auth/Hosting/Firestore, and scale-to-zero Cloud Run apps (`min-instances=0`). Promote major production apps to their own project only when needed.
   - `*-infra`: Core platform services (`stop-billing`, Pub/Sub `billing-alerts`) plus long-lived personal infra (regional Tailscale exit nodes, Cloud DNS, Coldline/Archive backups).
   - `*-lab`: Colab dataset/checkpoint buckets, disposable experiments, and local workstation ADC quota project (including free dev-tooling APIs such as `developerknowledge.googleapis.com`). Safe to wipe or recreate without affecting other projects (just re-enable `developerknowledge.googleapis.com` and update ADC quota project if recreated).
3. **One Budget Controls Everything:** Maintain a single account-wide monthly budget (`exclude-all-credits`, thresholds 50% / 80% / 100% / 120%) connected to `billing-alerts` in `*-infra`. Do not create duplicate or conflicting budgets.
4. **Two-Tier Kill-Switch (`platform/stop-billing`):**
   - **Tier 1 (100%):** Dynamically unlinks billing from all workload projects (including any newly created projects) while keeping `*-infra` online.
   - **Tier 2 (120%):** Unlinks `*-infra` as well if spend continues to rise.

## Cost & Security Guardrails

- **Always Free & Subscription Quotas First:** Run GPU/ML notebooks in Google Colab (included AI Pro/Ultra compute units), not Compute Engine GPU VMs. Use AI Studio / Antigravity / Firebase Studio subscription quotas before paid API keys.
- **No Idle Paid Infra:** Keep Cloud Run at `min-instances=0`, avoid idle Cloud SQL / GKE / unused static IPs, stop on-demand non-US `e2-micro` exit nodes (e.g., Mumbai/Delhi/Singapore) when idle, and delete non-`e2-micro` exit nodes (e.g., Bangkok `n4-highcpu-2` + `hyperdisk-balanced`) when finished.
- **Zero Secrets in Git:** Never commit API keys, service account JSON keys, `~/.config/gcloud/application_default_credentials.json`, `~/.config/gsky/config.env`, or local DNS zone exports (`*.zone`). Store API keys in 1Password and inject via environment variables.
- **Keep the Repo Generic:** `cli/gsky`, `infra/`, `platform/stop-billing/`, and all documentation must remain account-agnostic. Personal project IDs, billing account IDs, custom domains, and local settings belong only in `~/.config/gsky/config.env` (never committed).
