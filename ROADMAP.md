# Roadmap

Prioritized next milestones for `google-sky` and the `gsky` CLI. Follow [`AGENTS.md`](AGENTS.md) and [`docs/architecture.md`](docs/architecture.md) for all changes.

## Milestone 1 — `gsky status` Idle-Resource Audit (Completed)

- Extend `cli/gsky status` to scan all projects in `GSKY_PROJECTS` and report any running Compute Engine VMs, non-zero-min-instance Cloud Run services, static external IPs, and Cloud Storage buckets (so nothing silently burns credits).
- Keep all output account-agnostic and fast (skip disabled APIs cleanly without errors).

## Milestone 2 — Tailscale Exit Nodes (`infra/tailscale/`) (US Node Completed; India Nodes Follow-Up)

- **Always Free US node (Completed):** Reproducible provisioning under `infra/tailscale/` targeting `GSKY_INFRA_PROJECT`:
  - `gc-exit-us-west1` (non-preemptible `e2-micro` in `us-west1-b`, `30GB` `pd-standard`, `STANDARD` network tier with ephemeral IP, IPv4/IPv6 forwarding + Tailscale startup script, `tailscale-exit` tag, `service=tailscale` label, UDP `41641` + IAP-only TCP `22` firewall rules, interactive browser login over IAP SSH by default with optional `TS_AUTHKEY` env enrollment).
- **CLI lifecycle control (Completed):** `gsky exit-node list|start|stop` subcommands in `cli/gsky`.
- **On-demand India/regional nodes (Deferred Follow-Up):** `gc-exit-mumbai` (`asia-south1`), `gc-exit-delhi` (`asia-south2`), and optional `gc-exit-sg` (`asia-southeast1`), kept **stopped** when idle.

## Milestone 3 — Cloud DNS & Backups (`infra/dns/`, `infra/backups/`)

- Add a single public Cloud DNS managed zone config in `*-infra` for your custom domain (`service=dns` label).
- Add a regional Coldline/Archive backup bucket script with lifecycle retention rules (`service=backups` label).

## Milestone 4 — Colab Dataset Bucket (`*-lab`)

- Add a lightweight helper to provision and clean up a US free-tier regional Cloud Storage bucket in `*-lab` for Colab ML datasets and checkpoints.

## Milestone 5 — Local Dotfiles Hook (Deferred)

- Once local dotfiles reorganization is complete, run `make install` to symlink `cli/gsky` into `~/.local/bin/gsky` (or integrate into dotfiles).
