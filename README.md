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
        INFRA["*-infra (Core Platform)<br/>stop-billing · Tailscale · DNS"]
        LAB["*-lab<br/>Colab Storage · Sandbox"]
    end

    CLI -.-> BA
    CLI -.-> Projects
    BA --> AI & APPS & INFRA & LAB
    BUD -- "Pub/Sub billing-alerts" --> INFRA
```

## Structure

```text
google-sky/
├── AGENTS.md                 # Rules and boundaries for AI agents
├── Makefile                  # Local validation and optional CLI install
├── ROADMAP.md                # Prioritized next milestones for Antigravity
├── cli/
│   └── gsky                  # Account-agnostic CLI (init, status, budget, relink, exit-node)
├── docs/
│   ├── architecture.md       # Design rationale, where to create resources, scaling path
│   └── runbook.md            # Bookmarks, Pro/Ultra budget commands, recovery steps
├── infra/
│   ├── README.md             # Personal GCP infrastructure overview
│   └── tailscale/            # Region-agnostic Tailscale exit-node provisioners (Always Free US + on-demand/ephemeral)
├── platform/
│   └── stop-billing/         # Two-tier Gen2 Cloud Run billing kill-switch
└── tests/
    ├── test_exit_node.sh     # Offline mock-gcloud tests for tailscale provisioning & exit-node CLI
    └── test_gsky_status.sh   # Offline mock-gcloud unit tests for gsky status audit
```

## Quick Start

1. Initialize your local account config (stored in `~/.config/gsky/config.env`, mode `600`, never committed):

   ```bash
   ./cli/gsky init
   ```

2. Check projects, budget, and active resources:

   ```bash
   ./cli/gsky status
   ```

3. Adjust your single monthly budget guardrail (propagates automatically to `stop-billing`):

   ```bash
   ./cli/gsky budget 900
   ```

4. Provision or manage Tailscale exit nodes across any GCP region (Always Free `us-west1`, city aliases like `mumbai`, `delhi`, `bangkok`, `singapore`, `tokyo`, `london`, or any `--zone=<gcp-zone>`):

   ```bash
   ./cli/gsky exit-node list
   ./cli/gsky exit-node create bangkok --spot
   ./cli/gsky exit-node delete gc-exit-bangkok   # runs best-effort tailscale logout if RUNNING
   ```

5. When you're ready to add `gsky` to your `PATH` (after dotfiles setup):

   ```bash
   make install
   ```
