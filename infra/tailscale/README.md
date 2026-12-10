# Tailscale Exit Nodes (`infra/tailscale/`)

Account-agnostic provisioning scripts for personal Tailscale exit nodes in `GSKY_INFRA_PROJECT` (`*-infra`).

## Supported Locations & Profiles

[`provision.sh`](provision.sh) (wrapped by `gsky exit-node create`) defaults to `e2-micro` + `10GB pd-standard` (`STANDARD` network tier) and applies per-region overrides where needed (Always Free `us-west1` and 4th-gen-only `asia-southeast3`):

| Location / Profile | Aliases | Instance | Zone | Machine Type | Boot Disk | Provisioning | Usage / Cost Note |
| --- | --- | --- | --- | --- | --- | --- | --- |
| **US West (Oregon)** (`us-west1`) | `us` | `gc-exit-us-west1` | `us-west1-b` | `e2-micro` | `30GB pd-standard` | `STANDARD` only | Always Free (`--spot` & non-`e2-micro` rejected) |
| **Mumbai** (`mumbai`) | `asia-south1` | `gc-exit-mumbai` | `asia-south1-b` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand (stop or delete when idle) |
| **Delhi** (`delhi`) | `asia-south2` | `gc-exit-delhi` | `asia-south2-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand (stop or delete when idle) |
| **Singapore** (`singapore`) | `sg`, `asia-southeast1` | `gc-exit-singapore` | `asia-southeast1-b` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |
| **Bangkok** (`bangkok`) | `bkk`, `asia-southeast3` | `gc-exit-bangkok` | `asia-southeast3-a` | `n4-highcpu-2` | `10GB hyperdisk-balanced` | `STANDARD` or `--spot` | 4th-gen only (`e2-micro` unavailable); **prefer `--spot` + `delete` when done** |
| **Tokyo** (`tokyo`) | `asia-northeast1` | `gc-exit-tokyo` | `asia-northeast1-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |
| **London** (`london`) | `europe-west2` | `gc-exit-london` | `europe-west2-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |
| **Frankfurt** (`frankfurt`) | `europe-west3` | `gc-exit-frankfurt` | `europe-west3-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |
| **Sydney** (`sydney`) | `australia-southeast1` | `gc-exit-sydney` | `australia-southeast1-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |
| **Any GCP zone** (`--zone=<zone>`) | — | `gc-exit-<city\|region>` | `<zone>` | `e2-micro` (or `--machine-type`) | `10GB pd-standard` (or `--disk-type`) | `STANDARD` or `--spot` | Use `--machine-type=n4-highcpu-2 --disk-type=hyperdisk-balanced` for other 4th-gen-only zones |

- **Friendly naming & `--name=<slug>`:** Known regions passed via `--zone=` automatically map to their city slug (and region overrides, e.g. `--zone=asia-southeast3-b` → `gc-exit-bangkok` with `n4-highcpu-2` + `hyperdisk-balanced`); unmapped regions fall back to `gc-exit-<region>` (e.g. `--zone=europe-north1-a` → `gc-exit-europe-north1`). Pass `--name=<slug>` to override (e.g. `--zone=europe-north1-a --name=finland` → `gc-exit-finland`).
- **Override flags for 4th-gen-only zones:** Pass `--machine-type=TYPE` and `--disk-type=TYPE` (for example `--machine-type=n4-highcpu-2 --disk-type=hyperdisk-balanced`) to provision in any newer GCP region that does not offer `e2-micro` / `pd-standard`. Non-`e2-micro` and non-`pd-standard` overrides are rejected on the `us-west1` Always Free profile.

All nodes share the same baseline hardening and networking:
- **OS & network:** Debian 12, `--network-tier=STANDARD`, ephemeral external IP (no static IP), `--can-ip-forward`
- **Identity & startup:** `--no-service-account --no-scopes`, secret-free [`startup.sh`](startup.sh) enabling IPv4 + IPv6 forwarding, installing/enabling `tailscaled`, and installing `ethtool` best-effort on first boot to apply Tailscale's UDP GRO forwarding optimization
- **Tags & labels:** network tag `tailscale-exit`, label `service=tailscale`
- **Shared VPC firewall rules** (scoped to `tailscale-exit`, created idempotently on first run and preserved across `delete`):
  - `allow-tailscale-udp` (priority `1000`): allow `udp:41641` from `0.0.0.0/0` for direct WireGuard connections
  - `allow-tailscale-iap-ssh` (priority `1000`): allow `tcp:22` **only** from Google IAP (`35.235.240.0/20`)
  - `deny-tailscale-public-ssh` (priority `1100`): deny `tcp:22` from `0.0.0.0/0` (overrides `default-allow-ssh` so port 22 is never exposed publicly)
- **Spot preemption safety:** Passing `--spot` sets `--provisioning-model=SPOT --instance-termination-action=STOP` (stopping rather than deleting the VM on preemption so Tailscale state stays intact). `--spot` is disallowed on the `us-west1` profile to preserve Always Free eligibility.

## Provision & Enroll (Interactive Picker or Direct Flags)

Run `gsky exit-node create` with no arguments in an interactive terminal (`[[ -t 0 ]]`) for a guided numbered picker covering all 9 built-in locations plus `10) custom` (automatically skipping the Spot prompt for Always Free `us-west1`, defaulting to Spot for non-`e2-micro` regions like `bangkok`, defaulting to Standard for `e2-micro` regions, prompting for optional Tailscale hostname and ACL tags pre-filled from `GSKY_TAILSCALE_TAGS`, and silently prompting for an optional `TS_AUTHKEY` via `read -rs` when not already set in the environment):

```bash
# Guided interactive picker (TTY only)
gsky exit-node create

# Direct / non-interactive commands
gsky exit-node create us-west1
gsky exit-node create mumbai --spot
gsky exit-node create tokyo

# Bangkok (4th-gen only: auto-selects n4-highcpu-2 + 10GB hyperdisk-balanced; prefer --spot + delete)
gsky exit-node create bangkok --spot

# Any GCP zone (with optional --name, --machine-type, --disk-type, --spot)
gsky exit-node create --zone=europe-north1-a --name=finland --spot
gsky exit-node create --zone=me-central2-a --name=dammam --machine-type=n4-highcpu-2 --disk-type=hyperdisk-balanced --spot
```

After the VM finishes booting (~30–60s), run the IAP SSH command printed by the script to complete one-time browser login:

```bash
gcloud compute ssh <instance-name> --project=<infra-project> --zone=<zone> --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"
```

Then approve the exit node in the [Tailscale Admin Console](https://login.tailscale.com/admin/machines).

## Optional Automated Enrollment (`TS_AUTHKEY` / `GSKY_TS_AUTHKEY_OP_REF`), Hostname & ACL Tags

Pass a one-time (or ephemeral) Tailscale auth key via `TS_AUTHKEY` in the environment, or store only a 1Password reference URI (`GSKY_TS_AUTHKEY_OP_REF="op://Vault/Item/field"`) in `~/.config/gsky/config.env` so `provision.sh` resolves it on demand via `op read` (Touch ID). Auth precedence: `TS_AUTHKEY` > `GSKY_TS_AUTHKEY_OP_REF` > manual browser login (pass `GSKY_TS_AUTHKEY_OP_REF=""` to opt out).

Set an optional Tailscale node hostname via `--tailscale-hostname=<name>` (or `TS_HOSTNAME`), and pre-tag the node with `--advertise-tags=tag:exit-node` (precedence: `--advertise-tags` > `TS_TAGS` > `GSKY_TAILSCALE_TAGS` in `~/.config/gsky/config.env`; pass `--advertise-tags=""` or `TS_TAGS=""` to explicitly clear a configured default):

```bash
TS_AUTHKEY="tskey-auth-..." gsky exit-node create us-west1 --tailscale-hostname=gc-us-west1 --advertise-tags=tag:exit-node
TS_AUTHKEY="tskey-auth-..." gsky exit-node create bangkok --spot --tailscale-hostname=gc-bangkok --advertise-tags=tag:exit-node
```

`TS_AUTHKEY` (whether passed directly or fetched via `op read`) is streamed over IAP SSH stdin into a `0600` temp file (`--auth-key="file:$key_file"`, deleted on exit) and never written to git, `~/.config/gsky/config.env`, CLI arguments, or VM metadata.

Re-running `gsky exit-node create <profile>` on a node that already exists is wake-aware and idempotent: if the VM is stopped (`TERMINATED`/`STOPPED`), it starts it automatically; it then checks Tailscale status over IAP SSH and skips re-enrollment (and 1Password Touch ID) if the node is already running and registered as an exit node, or proceeds with enrollment if not.

## OS Patching (Long-Lived `gc-exit-us-west1`)

Keep `startup.sh` lean without `unattended-upgrades`. Refresh the long-lived Always Free US node periodically as cattle to pull a fresh base image, kernel, and `tailscale` package in ~60 seconds:

```bash
gsky exit-node delete gc-exit-us-west1
gsky exit-node create us-west1 --tailscale-hostname=gc-us-west1
```

## Full Ephemeral Lifecycle Control

`gsky exit-node` discovers all `service=tailscale` VMs across every GCP zone automatically:

```bash
gsky exit-node list
gsky exit-node start gc-exit-mumbai
gsky exit-node stop gc-exit-mumbai
gsky exit-node delete                          # interactive numbered picker in a TTY (prompts for confirmation)
gsky exit-node delete gc-exit-bangkok          # prompts for confirmation; runs best-effort tailscale logout if RUNNING
gsky exit-node delete gc-exit-bangkok --yes    # non-interactive; deletes VM + boot disk, keeps firewall rules
```

When deleting a `RUNNING` node, `gsky exit-node delete` automatically attempts a best-effort `sudo tailscale logout` over IAP SSH before destroying the VM so ephemeral nodes disappear from Tailscale right away. If the VM was already stopped or SSH logout fails, remove any leftover non-ephemeral entry in the [Tailscale Admin Console](https://login.tailscale.com/admin/machines).
