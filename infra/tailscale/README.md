# Tailscale Exit Nodes (`infra/tailscale/`)

Account-agnostic provisioning scripts for personal Tailscale exit nodes in `GSKY_INFRA_PROJECT` (`*-infra`).

## Always Free US Exit Node (`gc-exit-us-west1`)

[`provision-us-west1.sh`](provision-us-west1.sh) provisions a single Always Free Compute Engine VM using the maximum Google Cloud Always Free configuration:

- **Instance:** `gc-exit-us-west1` in `us-west1-b`
- **Machine type:** Non-preemptible `e2-micro` (`--provisioning-model=STANDARD`)
- **Boot disk:** `30GB` Standard persistent disk (`pd-standard`, Debian 12)
- **Networking:** `--network-tier=STANDARD`, ephemeral external IP (no static IP), `--can-ip-forward`
- **Identity & metadata:** `--no-service-account --no-scopes`, secret-free [`startup.sh`](startup.sh) enabling IPv4 + IPv6 forwarding and installing Tailscale
- **Tags & labels:** network tag `tailscale-exit`, label `service=tailscale`
- **VPC firewall rules** (scoped to `tailscale-exit`):
  - `allow-tailscale-udp` (priority `1000`): allow `udp:41641` from `0.0.0.0/0` for direct WireGuard connections
  - `allow-tailscale-iap-ssh` (priority `1000`): allow `tcp:22` **only** from Google IAP (`35.235.240.0/20`)
  - `deny-tailscale-public-ssh` (priority `1100`): deny `tcp:22` from `0.0.0.0/0` (overrides `default-allow-ssh` so port 22 is never exposed publicly)

### Provision & Enroll (Default Interactive Login)

```bash
./infra/tailscale/provision-us-west1.sh
```

After the VM finishes booting (~30–60s), run the IAP SSH command printed by the script to complete one-time browser login:

```bash
gcloud compute ssh gc-exit-us-west1 --project=<infra-project> --zone=us-west1-b --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"
```

Then approve the exit node in the [Tailscale Admin Console](https://login.tailscale.com/admin/machines).

### Optional Automated Enrollment (`TS_AUTHKEY`)

If you prefer non-interactive enrollment, pass a one-time Tailscale auth key via the environment (for example from 1Password) at creation time:

```bash
TS_AUTHKEY="tskey-auth-..." ./infra/tailscale/provision-us-west1.sh
```

`TS_AUTHKEY` is streamed over IAP SSH stdin and never written to git, `~/.config/gsky/config.env`, or VM metadata.

### Day-to-Day Control

```bash
gsky exit-node list
gsky exit-node stop gc-exit-us-west1
gsky exit-node start gc-exit-us-west1
```

## Deferred Follow-Up

On-demand regional exit nodes (e.g., `gc-exit-mumbai` in `asia-south1` or `gc-exit-delhi` in `asia-south2`, kept stopped when idle) are deferred to a later follow-up and will reuse the shared `tailscale-exit` tag, `service=tailscale` label, and firewall rules created here.
