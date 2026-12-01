# Tailscale Exit Nodes (`infra/tailscale/`)

Account-agnostic provisioning scripts for personal Tailscale exit nodes in `GSKY_INFRA_PROJECT` (`*-infra`).

## Supported Profiles

[`provision.sh`](provision.sh) provisions exit nodes across three profiles (also exposed via thin convenience wrappers):

| Profile | Wrapper | Instance | Zone | Machine | Disk | Provisioning | Usage Pattern |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `us-west1` (`us`) | [`provision-us-west1.sh`](provision-us-west1.sh) | `gc-exit-us-west1` | `us-west1-b` | `e2-micro` | `30GB pd-standard` | `STANDARD` only | Always Free (can stay running) |
| `mumbai` (`asia-south1`) | [`provision-mumbai.sh`](provision-mumbai.sh) | `gc-exit-mumbai` | `asia-south1-b` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand (stop when idle) |
| `delhi` (`asia-south2`) | [`provision-delhi.sh`](provision-delhi.sh) | `gc-exit-delhi` | `asia-south2-a` | `e2-micro` | `10GB pd-standard` | `STANDARD` or `--spot` | On-demand (stop when idle) |

All nodes share the same baseline hardening and networking:
- **OS & network:** Debian 12, `--network-tier=STANDARD`, ephemeral external IP (no static IP), `--can-ip-forward`
- **Identity & startup:** `--no-service-account --no-scopes`, secret-free [`startup.sh`](startup.sh) enabling IPv4 + IPv6 forwarding and installing/enabling `tailscaled`
- **Tags & labels:** network tag `tailscale-exit`, label `service=tailscale`
- **Shared VPC firewall rules** (scoped to `tailscale-exit`, created idempotently on first run):
  - `allow-tailscale-udp` (priority `1000`): allow `udp:41641` from `0.0.0.0/0` for direct WireGuard connections
  - `allow-tailscale-iap-ssh` (priority `1000`): allow `tcp:22` **only** from Google IAP (`35.235.240.0/20`)
  - `deny-tailscale-public-ssh` (priority `1100`): deny `tcp:22` from `0.0.0.0/0` (overrides `default-allow-ssh` so port 22 is never exposed publicly)
- **Spot preemption safety:** Passing `--spot` on `mumbai` or `delhi` sets `--provisioning-model=SPOT --instance-termination-action=STOP` (stopping rather than deleting the VM on preemption so Tailscale state stays intact). `--spot` is disallowed on `us-west1` to preserve Always Free eligibility.

## Provision & Enroll (Default Interactive Login)

```bash
# Always Free US node
./infra/tailscale/provision-us-west1.sh

# On-demand India nodes (standard or Spot VM)
./infra/tailscale/provision-mumbai.sh          # or: ./infra/tailscale/provision.sh mumbai --spot
./infra/tailscale/provision-delhi.sh           # or: ./infra/tailscale/provision.sh delhi --spot
```

After the VM finishes booting (~30–60s), run the IAP SSH command printed by the script to complete one-time browser login:

```bash
gcloud compute ssh <instance-name> --project=<infra-project> --zone=<zone> --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"
```

Then approve the exit node in the [Tailscale Admin Console](https://login.tailscale.com/admin/machines).

## Optional Automated Enrollment (`TS_AUTHKEY`)

Pass a one-time Tailscale auth key via the environment (for example from 1Password) at creation time:

```bash
TS_AUTHKEY="tskey-auth-..." ./infra/tailscale/provision-mumbai.sh --spot
```

`TS_AUTHKEY` is streamed over IAP SSH stdin and never written to git, `~/.config/gsky/config.env`, CLI arguments, or VM metadata.

## Day-to-Day Control

Keep on-demand India nodes stopped when idle so they don't burn Cloud credits:

```bash
gsky exit-node list
gsky exit-node start gc-exit-mumbai
gsky exit-node stop gc-exit-mumbai
gsky exit-node start gc-exit-delhi
gsky exit-node stop gc-exit-delhi
```
