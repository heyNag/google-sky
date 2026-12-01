# Infrastructure

Personal GCP infrastructure definitions managed in your `*-infra` project:

- [`tailscale/`](tailscale/README.md) — Always Free US (`gc-exit-us-west1` in `us-west1-b`) and on-demand India (`gc-exit-mumbai` in `asia-south1-b`, `gc-exit-delhi` in `asia-south2-a`) Tailscale exit-node provisioners
- Cloud DNS managed zone records (e.g., `example.com`)
- Coldline/Archive backup bucket lifecycle configs
