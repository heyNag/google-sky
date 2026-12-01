# Roadmap

Prioritized next milestones for `google-sky` and the `gsky` CLI. Follow [`AGENTS.md`](AGENTS.md) and [`docs/architecture.md`](docs/architecture.md) for all changes.

## Milestone 1 — `gsky status` Idle-Resource Audit (Completed)

- Extend `cli/gsky status` to scan all projects in `GSKY_PROJECTS` and report any running Compute Engine VMs, non-zero-min-instance Cloud Run services, static external IPs, and Cloud Storage buckets (so nothing silently burns credits).
- Keep all output account-agnostic and fast (skip disabled APIs cleanly without errors).

## Milestone 2 — Regional Tailscale Exit Nodes (`infra/tailscale/`) (Completed)

- **Always Free US node (Completed):** Reproducible provisioning under `infra/tailscale/` (`provision.sh` / `provision-us-west1.sh`) targeting `GSKY_INFRA_PROJECT`:
  - `gc-exit-us-west1` (non-preemptible `e2-micro` in `us-west1-b`, `30GB` `pd-standard`, `STANDARD` network tier with ephemeral IP, IPv4/IPv6 forwarding + Tailscale startup script, `tailscale-exit` tag, `service=tailscale` label, UDP `41641` + IAP-only TCP `22` + public SSH deny firewall rules, interactive browser login over IAP SSH by default with optional `TS_AUTHKEY` over stdin).
- **On-demand India nodes (Completed — Milestone 2b):** `gc-exit-mumbai` (`asia-south1-b`) and `gc-exit-delhi` (`asia-south2-a`), `e2-micro`, `10GB` `pd-standard`, `STANDARD` network tier, optional `--spot` flag (`--instance-termination-action=STOP`), reusing the shared `tailscale-exit` firewall rules and `service=tailscale` label, kept **stopped** when idle.
- **CLI lifecycle control (Completed):** Multi-zone `gsky exit-node list|start|stop` subcommands in `cli/gsky` (with `MODEL` column and deterministic sorting across `us-west1-b`, `asia-south1-b`, and `asia-south2-a`).

## Milestone 3 — Cloud DNS & Backups (`infra/dns/`, `infra/backups/`)

- Add a single public Cloud DNS managed zone config in `*-infra` for your custom domain (`service=dns` label).
- Add a regional Coldline/Archive backup bucket script with lifecycle retention rules (`service=backups` label).

## Milestone 4 — Colab Dataset Bucket (`*-lab`)

- Add a lightweight helper to provision and clean up a US free-tier regional Cloud Storage bucket in `*-lab` for Colab ML datasets and checkpoints.

## Milestone 5 — Local Dotfiles Hook (Deferred)

- Once local dotfiles reorganization is complete, run `make install` to symlink `cli/gsky` into `~/.local/bin/gsky` (or integrate into dotfiles).
