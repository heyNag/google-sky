# Coldline & Archive Backups (`infra/backups/`)

Account-agnostic helper for provisioning a private, regional Cloud Storage backup bucket in `GSKY_INFRA_PROJECT` (`*-infra`) with declarative lifecycle retention rules and the `service=backups` label.

## Provision the Backup Bucket

```bash
# Default: gs://<GSKY_INFRA_PROJECT>-backups in GSKY_REGION (Coldline + versioning + lifecycle.json)
./infra/backups/provision-bucket.sh

# Customize bucket name, region, or default storage class (COLDLINE or ARCHIVE)
./infra/backups/provision-bucket.sh \
  --bucket=my-infra-backups \
  --location=us-west1 \
  --storage-class=ARCHIVE
```

## Security & Lifecycle Policy ([`lifecycle.json`](lifecycle.json))

- **Private by default:** Enforces `--uniform-bucket-level-access` and `--public-access-prevention` (cannot be made public accidentally).
- **Versioning:** Enabled by default (`--no-versioning` to opt out) for overwrite protection; Cloud Storage's default 7-day soft-delete policy also protects against accidental deletes.
- **Automatic cost tiering & hygiene (`lifecycle.json`):**
  1. Transitions live objects from `STANDARD` / `NEARLINE` / `COLDLINE` → **`ARCHIVE`** after **90 days** (live backups are never auto-deleted).
  2. Deletes noncurrent (superseded) object versions once **3 newer versions** exist or after **30 days** noncurrent.
  3. Aborts incomplete multipart uploads after **7 days**.

## Cost Reminders

- Single-region buckets (`asia-south1`, `us-west1`, etc.) avoid higher dual/multi-region pricing.
- Coldline has a **90-day** minimum storage duration and Archive has a **365-day** minimum storage duration—avoid deleting or overwriting Coldline/Archive objects frequently, and prefer encrypted tarballs/restic repos over churn-heavy raw files.
