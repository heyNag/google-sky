# Infrastructure

Personal GCP infrastructure definitions managed across your `*-infra` and `*-lab` projects:

- [`tailscale/`](tailscale/README.md) — Region-agnostic Tailscale exit-node provisioners (`*-infra`: Always Free US `gc-exit-us-west1` + on-demand/ephemeral global nodes)
- [`dns/`](dns/README.md) — Public Cloud DNS managed zone provisioner and BIND record template (`*-infra`, `service=dns`)
- [`backups/`](backups/README.md) — Private regional Coldline/Archive backup bucket provisioner with lifecycle tiering (`*-infra`, `service=backups`)
- [`lab/`](lab/README.md) — US Always Free Colab dataset & checkpoint bucket helper (`*-lab`, `service=colab`)
