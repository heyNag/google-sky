# google-sky

Personal Google Cloud Platform (GCP) control plane, two-tier billing guardrails, runbook, and account-agnostic CLI (`gsky`). All personal IDs and account settings stay local in `~/.config/gsky/config.env` (never committed).

## System Architecture

```mermaid
flowchart TB
    subgraph Local["Local Workstation"]
        CLI["gsky CLI"]
        CFG["~/.config/gsky/config.env<br/>(local only, mode 600)"]
        CLI --> CFG
    end

    subgraph Billing["Single Billing Anchor"]
        BA["Cloud Billing Account<br/>(Rolling Monthly AI Pro / Ultra Credits)"]
        BUD["Single Monthly Budget<br/>(50% · 80% · 100% · 120%)"]
        BA --> BUD
    end

    subgraph Projects["4 Isolated GCP Projects"]
        AI["*-ai<br/>AI Studio · Gemini API Keys"]
        APPS["*-apps<br/>Firebase · Cloud Run"]
        INFRA["*-infra (Core Platform)<br/>stop-billing · Tailscale · DNS · Backups"]
        LAB["*-lab<br/>Colab Storage · Local ADC · Sandbox"]
    end

    CLI -.-> BA
    CLI -.-> Projects
    BA --> AI & APPS & INFRA & LAB
    BUD -- "Pub/Sub billing-alerts" --> INFRA
```

## Structure

```text
google-sky/
├── AGENTS.md                     # Rules and boundaries for AI agents
├── Makefile                      # Syntax checks, linting, offline tests, and optional CLI install
├── ROADMAP.md                    # Implemented capabilities and deferred items
├── config.env.example            # Template for local ~/.config/gsky/config.env (never commit real values)
├── cli/
│   └── gsky                      # Account-agnostic GCP control-plane CLI
├── docs/
│   ├── architecture.md           # Design rationale, project boundaries, guardrails, scaling path
│   └── runbook.md                # Everyday operations, budget caps, exit nodes, DNS/backups, ADC, recovery
├── infra/
│   ├── README.md                 # Personal GCP infrastructure overview
│   ├── backups/                  # Regional Coldline/Archive backup bucket & lifecycle policy (*-infra)
│   ├── dns/                      # Public Cloud DNS managed zone provisioner & BIND template (*-infra)
│   ├── lab/                      # US Always Free Colab dataset/checkpoint bucket helper (*-lab)
│   └── tailscale/                # Region-agnostic Tailscale exit-node provisioner (*-infra)
├── platform/
│   └── stop-billing/             # Two-tier Gen2 Cloud Run billing kill-switch
└── tests/
    ├── test_exit_node.sh         # Offline mock-gcloud & PTY tests for Tailscale provisioning & exit-node CLI
    ├── test_gsky_doctor.sh       # Offline mock-gcloud unit tests for read-only gsky doctor
    ├── test_gsky_status.sh       # Offline mock-gcloud unit tests for gsky status & relink
    ├── test_infra_modules.sh     # Offline mock-gcloud unit tests for DNS, backups, and Colab buckets
    └── test_stop_billing.py      # Offline Python unit tests for platform/stop-billing/main.py
```

## Quick Start

1. On a fresh account, run the one-time [Cold-Start Bootstrap](docs/runbook.md#cold-start-bootstrap-day-zero-setup) commands, then initialize your local account config (stored in `~/.config/gsky/config.env`, mode `600`, never committed — or copy [`config.env.example`](config.env.example)):

   ```bash
   ./cli/gsky init
   ```

2. Verify local config and kill-switch health (`gsky doctor`, read-only), and audit budget, linked projects, VMs, disks, Cloud Run, IPs, and buckets (`gsky status`):

   ```bash
   ./cli/gsky doctor
   ./cli/gsky status
   ```

3. Adjust your single monthly budget guardrail (propagates automatically to `stop-billing`):

   ```bash
   ./cli/gsky budget 900
   ```

4. Provision or manage Tailscale exit nodes across any GCP region — run `gsky exit-node create` or `gsky exit-node delete` with no arguments in an interactive terminal for a numbered picker, or pass a profile/zone directly (Always Free `us-west1`, on-demand `e2-micro` aliases like `mumbai`/`delhi`/`singapore`/`tokyo`/`london`/`frankfurt`/`sydney`, 4th-gen-only `bangkok`, or any `--zone=<gcp-zone>`):

   ```bash
   ./cli/gsky exit-node list
   ./cli/gsky exit-node create                   # interactive location, Spot/Standard, hostname, ACL tags & auth-key picker
   ./cli/gsky exit-node create bangkok --spot    # non-interactive / scripted
   ./cli/gsky exit-node delete                   # interactive picker; runs best-effort tailscale logout if RUNNING
   ```

   > For non-`e2-micro` nodes (such as Bangkok's `n4-highcpu-2` + `hyperdisk-balanced`), prefer `--spot` and run `gsky exit-node delete` when done. See [`infra/tailscale/README.md`](infra/tailscale/README.md) for the full location & machine/disk table.

5. Provision personal infra (`*-infra`) or disposable US Always Free Colab dataset buckets (`*-lab`):

   ```bash
   ./infra/dns/provision-zone.sh --domain=example.com
   ./infra/backups/provision-bucket.sh
   ./cli/gsky lab-bucket create                  # US Always Free 5 GB bucket in *-lab (soft-delete=0)
   ./cli/gsky lab-bucket clean                   # wipe objects; or 'lab-bucket delete' to remove bucket
   ```

6. Optionally symlink `gsky` onto your `PATH` (defaults to `~/.local/bin/gsky`) and install Zsh tab completion (`_gsky` — or run `gsky completion zsh|bash` directly):

   ```bash
   make install
   ```

## Validation

Run syntax checks, `shellcheck` linting, and offline mock-`gcloud` test suites (zero live GCP calls):

```bash
make check
make lint
make test
```
