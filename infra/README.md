# Infrastructure

Personal GCP infrastructure definitions managed in your `*-infra` project:

- [`tailscale/`](tailscale/README.md) — Always Free US Tailscale exit node (`gc-exit-us-west1` in `us-west1-b`); on-demand India/regional nodes (`asia-south1` / `asia-southeast1`) deferred to a future follow-up
- Cloud DNS managed zone records (e.g., `example.com`)
- Coldline/Archive backup bucket lifecycle configs
