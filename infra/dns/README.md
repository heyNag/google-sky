# Cloud DNS (`infra/dns/`)

Account-agnostic helper for provisioning a single public Cloud DNS managed zone in `GSKY_INFRA_PROJECT` (`*-infra`) with the `service=dns` cost-tracking label.

## Provision a Managed Zone

```bash
# Pass your custom domain via --domain (or export GSKY_DNS_DOMAIN)
./infra/dns/provision-zone.sh --domain=example.com

# Optional: enable DNSSEC and specify a custom zone name
./infra/dns/provision-zone.sh --domain=example.com --zone-name=example-public --dnssec
```

The script is idempotent:
1. Enables `dns.googleapis.com` on `GSKY_INFRA_PROJECT` if not already enabled.
2. Creates a single public managed zone (`--visibility=public`, `--labels=service=dns`) if it does not exist.
3. Prints the authoritative Cloud DNS `NS` records to configure at your domain registrar.

## Managing DNS Records

Keep real zone exports outside Git (`*.zone` is gitignored except `*.example.zone`); see [`records.example.zone`](records.example.zone) for a BIND template:

```bash
# Export existing records
gcloud dns record-sets export ./records.zone \
  --zone=<zone-name> \
  --project=<infra-project> \
  --zone-file-format

# Import changes safely (replaces matching RRsets; pass --delete-all-existing with care)
gcloud dns record-sets import ./records.zone \
  --zone=<zone-name> \
  --project=<infra-project> \
  --zone-file-format
```

## Cost Note

Cloud DNS bills ~$0.20/month per managed zone plus ~$0.40 per million queries—easily covered by rolling monthly Google Developer Program credits while keeping all domains isolated in `*-infra`.
