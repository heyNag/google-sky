# Roadmap

Current capabilities and deferred items for `google-sky` and the `gsky` CLI. Follow [`AGENTS.md`](AGENTS.md) and [`docs/architecture.md`](docs/architecture.md) for all changes.

## Implemented

- **Two-Tier Billing Kill-Switch & Control Plane (`platform/stop-billing/`, `cli/gsky`):**
  - Account-agnostic `gsky` CLI (`init`, `status`, `doctor`, `budget`, `relink`, `deploy-killswitch`, `completion`) backed by local `~/.config/gsky/config.env` (mode `600`, template in [`config.env.example`](config.env.example)) with Zsh/Bash tab-completion.
  - Dynamic two-tier Gen2 Cloud Run kill-switch (`>=100%` unlinks all workload projects while keeping `*-infra` online; `>=120%` unlinks `*-infra` as well) with partial-failure propagation and `.gcloudignore` packaging hygiene.
- **Parallel Idle-Resource Audit (`gsky status`) & Read-Only Preflight (`gsky doctor`):**
  - `gsky status` scans all configured projects in parallel for Compute Engine VMs (including stopped/Spot-preempted `TERMINATED` VMs), Compute Disks (zonal & regional, catching paid Hyperdisks and orphaned disks), non-zero-min-instance Cloud Run services, static external IPs, and Cloud Storage buckets while cleanly skipping disabled APIs.
  - `gsky doctor` verifies local `config.env` permissions, all 7 required kill-switch APIs, Pub/Sub `billing-alerts`, `billing-killer` SA, Billing Account `roles/billing.admin`, budget-to-topic linkage, and `stop-billing` function health strictly read-only.
- **Region-Agnostic Tailscale Exit Nodes (`infra/tailscale/`, `gsky exit-node`):**
  - Single idempotent provisioner under [`infra/tailscale/provision.sh`](infra/tailscale/provision.sh) with shared `tailscale-exit` firewall rules (UDP `41641`, IAP-only TCP `22`, deny public SSH), `service=tailscale` label, `--no-service-account --no-scopes`, and hardened IPv4 startup script with best-effort `ethtool` UDP GRO activation.
  - Always Free US profile (`gc-exit-us-west1`, non-preemptible `e2-micro`, `30GB pd-standard`), 8 built-in on-demand city profiles (`mumbai`, `delhi`, `singapore`, `bangkok`, `tokyo`, `london`, `frankfurt`, `sydney`), arbitrary `--zone=<gcp-zone>`, `--name=<slug>`, `--spot` (`--instance-termination-action=STOP`), `--machine-type`/`--disk-type` overrides (with automatic `n4-highcpu-2` + `hyperdisk-balanced` defaults for 4th-gen-only `asia-southeast3`), `--tailscale-hostname`/`TS_HOSTNAME`, and `--advertise-tags`/`TS_TAGS`/`GSKY_TAILSCALE_TAGS`.
  - Full `gsky exit-node list|create|start|stop|delete` lifecycle with interactive TTY pickers (`create` and `delete`), optional `TS_AUTHKEY` or 1Password CLI (`GSKY_TS_AUTHKEY_OP_REF`) enrollment over IAP SSH stdin with fail-fast startup-script diagnostics, best-effort `tailscale logout` on deleting running nodes, and automatic boot-disk cleanup.
- **Cloud DNS & Coldline/Archive Backups (`infra/dns/`, `infra/backups/`):**
  - [`infra/dns/provision-zone.sh`](infra/dns/provision-zone.sh) and [`infra/dns/records.example.zone`](infra/dns/records.example.zone) for idempotent single-zone public Cloud DNS provisioning (`service=dns`, optional `--dnssec`, authoritative NS output).
  - [`infra/backups/provision-bucket.sh`](infra/backups/provision-bucket.sh) and [`infra/backups/lifecycle.json`](infra/backups/lifecycle.json) for private, versioned regional Coldline/Archive backup buckets (`service=backups`, 90-day `COLDLINE` → `ARCHIVE` tiering, noncurrent & incomplete-upload cleanup).
- **US Always Free Colab Dataset & Checkpoint Buckets (`infra/lab/`, `gsky lab-bucket`):**
  - [`infra/lab/colab-bucket.sh`](infra/lab/colab-bucket.sh) and `gsky lab-bucket create|list|clean|delete` managing `STANDARD` regional buckets in `us-west1`/`us-central1`/`us-east1` (`--soft-delete-duration=0`, 30-day auto-expiry, `service=colab` label) in `*-lab`.
- **Local Dev Tooling & ADC Isolation (`*-lab`):**
  - Documented convention anchoring local Application Default Credentials (`~/.config/gcloud/application_default_credentials.json`) and free dev-tooling APIs (`developerknowledge.googleapis.com`) to `*-lab`.

## Deferred

- **Dotfiles `PATH` Integration:** Symlink `cli/gsky` into `~/.local/bin/gsky` via `make install` (or wire it into a personal dotfiles setup).
