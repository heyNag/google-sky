# Tailscale Exit Nodes (`infra/tailscale/`)

Account-agnostic provisioning scripts for personal Tailscale exit nodes in `GSKY_INFRA_PROJECT` (`*-infra`).

## Supported Profiles & Arbitrary Zones

[`provision.sh`](provision.sh) (also wrapped by `gsky exit-node create`) supports built-in shortcuts/city aliases **plus any valid GCP zone** via `--zone=<zone>`:

| Profile / Alias | Instance | Zone | Machine | Disk | Provisioning | Usage Pattern |
| --- | --- | --- | --- | --- | --- | --- |
| `us-west1` (`us`) | `gc-exit-us-west1` | `us-west1-b` | `e2-micro` | `30GB pd-standard` | `STANDARD` only | Always Free (can stay running) |
| `mumbai` (`asia-south1`) | `gc-exit-mumbai` | `asia-south1-b` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand (stop/delete when idle) |
| `delhi` (`asia-south2`) | `gc-exit-delhi` | `asia-south2-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand (stop/delete when idle) |
| `singapore` (`sg`, `asia-southeast1`) | `gc-exit-singapore` | `asia-southeast1-b` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |
| `bangkok` (`bkk`, `asia-southeast3`) | `gc-exit-bangkok` | `asia-southeast3-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |
| `tokyo` (`asia-northeast1`) | `gc-exit-tokyo` | `asia-northeast1-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |
| `london` (`europe-west2`) | `gc-exit-london` | `europe-west2-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |
| `frankfurt` (`europe-west3`) | `gc-exit-frankfurt` | `europe-west3-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |
| `sydney` (`australia-southeast1`) | `gc-exit-sydney` | `australia-southeast1-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |
| `--zone=<any-gcp-zone>` | `gc-exit-<city\|region>` | `<any-gcp-zone>` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand / ephemeral |

- **Friendly naming & `--name=<slug>`:** Known regions passed via `--zone=` automatically map to their city slug (e.g. `--zone=asia-northeast1-b` → `gc-exit-tokyo`); unmapped regions fall back to `gc-exit-<region>` (e.g. `--zone=europe-north1-a` → `gc-exit-europe-north1`). Pass `--name=<slug>` to override (e.g. `--zone=europe-north1-a --name=finland` → `gc-exit-finland`).
- **Convenience wrappers:** [`provision-us-west1.sh`](provision-us-west1.sh), [`provision-mumbai.sh`](provision-mumbai.sh), and [`provision-delhi.sh`](provision-delhi.sh) delegate to `provision.sh`.

All nodes share the same baseline hardening and networking:
- **OS & network:** Debian 12, `--network-tier=STANDARD`, ephemeral external IP (no static IP), `--can-ip-forward`
- **Identity & startup:** `--no-service-account --no-scopes`, secret-free [`startup.sh`](startup.sh) enabling IPv4 + IPv6 forwarding and installing/enabling `tailscaled`
- **Tags & labels:** network tag `tailscale-exit`, label `service=tailscale`
- **Shared VPC firewall rules** (scoped to `tailscale-exit`, created idempotently on first run and preserved across `delete`):
  - `allow-tailscale-udp` (priority `1000`): allow `udp:41641` from `0.0.0.0/0` for direct WireGuard connections
  - `allow-tailscale-iap-ssh` (priority `1000`): allow `tcp:22` **only** from Google IAP (`35.235.240.0/20`)
  - `deny-tailscale-public-ssh` (priority `1100`): deny `tcp:22` from `0.0.0.0/0` (overrides `default-allow-ssh` so port 22 is never exposed publicly)
- **Spot preemption safety:** Passing `--spot` sets `--provisioning-model=SPOT --instance-termination-action=STOP` (stopping rather than deleting the VM on preemption so Tailscale state stays intact). `--spot` is disallowed on the `us-west1` profile to preserve Always Free eligibility.

## Provision & Enroll (Default Interactive Login)

```bash
# Built-in profiles / city aliases via gsky
gsky exit-node create us-west1
gsky exit-node create mumbai --spot
gsky exit-node create tokyo

# Any GCP zone (with optional --name and --spot)
gsky exit-node create --zone=europe-north1-a --name=finland --spot
```

After the VM finishes booting (~30–60s), run the IAP SSH command printed by the script to complete one-time browser login:

```bash
gcloud compute ssh <instance-name> --project=<infra-project> --zone=<zone> --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"
```

Then approve the exit node in the [Tailscale Admin Console](https://login.tailscale.com/admin/machines).

## Optional Automated Enrollment (`TS_AUTHKEY`)

Pass a one-time (or ephemeral) Tailscale auth key via the environment (for example from 1Password) at creation time:

```bash
TS_AUTHKEY="tskey-auth-..." gsky exit-node create tokyo --spot
```

`TS_AUTHKEY` is streamed over IAP SSH stdin and never written to git, `~/.config/gsky/config.env`, CLI arguments, or VM metadata.

## Full Ephemeral Lifecycle Control

`gsky exit-node` discovers all `service=tailscale` VMs across every GCP zone automatically:

```bash
gsky exit-node list
gsky exit-node start gc-exit-mumbai
gsky exit-node stop gc-exit-mumbai
gsky exit-node delete gc-exit-bangkok          # prompts for confirmation; runs best-effort tailscale logout if RUNNING
gsky exit-node delete gc-exit-bangkok --yes    # non-interactive; deletes VM + boot disk, keeps firewall rules
```

When deleting a `RUNNING` node, `gsky exit-node delete` automatically attempts a best-effort `sudo tailscale logout` over IAP SSH before destroying the VM so ephemeral nodes disappear from Tailscale right away. If the VM was already stopped or SSH logout fails, remove any leftover non-ephemeral entry in the [Tailscale Admin Console](https://login.tailscale.com/admin/machines).
