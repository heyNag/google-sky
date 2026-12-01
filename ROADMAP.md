# Roadmap

Prioritized next milestones for `google-sky` and the `gsky` CLI. Follow [`AGENTS.md`](AGENTS.md) and [`docs/architecture.md`](docs/architecture.md) for all changes.

## Milestone 1 — `gsky status` Idle-Resource Audit (Completed)

- Extend `cli/gsky status` to scan all projects in `GSKY_PROJECTS` and report any running Compute Engine VMs, non-zero-min-instance Cloud Run services, static external IPs, and Cloud Storage buckets (so nothing silently burns credits).
- Keep all output account-agnostic and fast (skip disabled APIs cleanly without errors).

## Milestone 2 — Regional Tailscale Exit Nodes (`infra/tailscale/`) (Completed)

- **Always Free US node (Completed):** Reproducible provisioning under `infra/tailscale/` (`provision.sh` / `provision-us-west1.sh`) targeting `GSKY_INFRA_PROJECT`:
  - `gc-exit-us-west1` (non-preemptible `e2-micro` in `us-west1-b`, `30GB` `pd-standard`, `STANDARD` network tier with ephemeral IP, IPv4/IPv6 forwarding + hardened IPv4 Tailscale startup script, `tailscale-exit` tag, `service=tailscale` label, UDP `41641` + IAP-only TCP `22` + public SSH deny firewall rules, interactive browser login over IAP SSH by default with optional `TS_AUTHKEY` over stdin and fail-fast startup-script diagnostics).
- **On-demand & global ephemeral nodes (Completed — Milestone 2b+):** Built-in regional/city profiles (`mumbai`, `delhi`, `singapore`, `bangkok`, `tokyo`, `london`, `frankfurt`, `sydney`) plus arbitrary `--zone=<gcp-zone>`, `--name=<slug>`, `--spot` (`--instance-termination-action=STOP`), and `--machine-type`/`--disk-type` overrides (with automatic 4th-gen `n4-highcpu-2` + `hyperdisk-balanced` defaults for Bangkok `asia-southeast3`).
- **Full CLI lifecycle control (Completed):** Region-agnostic `gsky exit-node list|create|start|stop|delete` in `cli/gsky` with interactive TTY pickers (`create` and `delete`), `MODEL` column, best-effort `tailscale logout` before deleting running nodes, and automatic boot-disk cleanup while preserving shared firewall rules.

## Milestone 3 — Cloud DNS & Backups (`infra/dns/`, `infra/backups/`) (Completed)

- Added [`infra/dns/provision-zone.sh`](infra/dns/provision-zone.sh) and [`infra/dns/records.example.zone`](infra/dns/records.example.zone) to idempotently provision a single public Cloud DNS managed zone in `GSKY_INFRA_PROJECT` (`service=dns` label, optional `--dnssec`, prints authoritative NS records).
- Added [`infra/backups/provision-bucket.sh`](infra/backups/provision-bucket.sh) and [`infra/backups/lifecycle.json`](infra/backups/lifecycle.json) to provision a private, versioned regional Coldline/Archive backup bucket in `GSKY_INFRA_PROJECT` (`service=backups` label, automatic 90-day `COLDLINE` → `ARCHIVE` tiering, noncurrent & incomplete-upload cleanup).

## Milestone 4 — Colab Dataset Bucket (`*-lab`) (Completed)

- Added [`infra/lab/colab-bucket.sh`](infra/lab/colab-bucket.sh) and `gsky lab-bucket create|list|clean|delete` to provision, list, empty, and remove US Always Free regional (`us-west1`/`us-central1`/`us-east1`, `STANDARD`, `--soft-delete-duration=0`, 30-day auto-expiry, `service=colab` label) buckets in `*-lab` for Colab ML datasets and checkpoints.

## Milestone 5 — Local Dotfiles Hook (Deferred)

- Once local dotfiles reorganization is complete, run `make install` to symlink `cli/gsky` into `~/.local/bin/gsky` (or integrate into dotfiles).
