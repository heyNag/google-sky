# Colab Dataset & Checkpoint Buckets (`infra/lab/`)

Lightweight, account-agnostic helper for provisioning and cleaning up US Always Free regional Cloud Storage buckets in your `*-lab` project for Google Colab ML datasets and checkpoints.

## Always Free Guardrails

- **US free-tier regions only by default:** `us-west1` (default), `us-central1`, or `us-east1` (`STANDARD` class — covered by Google Cloud's 5 GB/month Always Free regional storage quota). Non-US or multi-region locations are rejected unless `--allow-paid-region` is explicitly passed.
- **Zero soft-delete overhead:** Sets `--soft-delete-duration=0` so deleting throwaway datasets/checkpoints stops storage charges immediately instead of retaining deleted data for 7 days.
- **Auto-expiry safety net:** Applies a 30-day object deletion lifecycle rule (customizable with `--expire-days=N` or `--no-expire`) plus 3-day incomplete multipart upload cleanup.
- **Private & cleanly named:** Enforces `--uniform-bucket-level-access`, `--public-access-prevention`, `service=colab,experiment=<slug>` labels, and `exp-<experiment>-<lab-project>` naming per [`docs/architecture.md`](../../docs/architecture.md).

## Usage

Can be invoked via `gsky lab-bucket` or directly via [`colab-bucket.sh`](colab-bucket.sh):

```bash
# Provision default Colab bucket (gs://exp-colab-<lab-project> in us-west1)
gsky lab-bucket create

# Provision an experiment-scoped bucket with a 14-day auto-expiry rule
gsky lab-bucket create vision --location=us-central1 --expire-days=14

# List Colab buckets in *-lab
gsky lab-bucket list

# Wipe all objects while keeping the bucket ready for the next run
gsky lab-bucket clean vision

# Delete the bucket and all objects completely
gsky lab-bucket delete vision --yes
```

## Using in Google Colab

For burst GPU/ML notebooks (including headless or IDE/CLI-connected Google Colab runtimes), run compute on Google AI Pro/Ultra Colab runtimes and stage datasets & checkpoints in your `*-lab` bucket:

```python
from google.colab import auth
auth.authenticate_user()

# Object operations on explicit bucket URIs work directly without a default project
!gcloud storage cp ./checkpoints/ gs://exp-colab-<lab-project>/checkpoints/ --recursive
!gcloud storage ls gs://exp-colab-<lab-project>/

# Project-level bucket listing needs --project=<lab-project> (Colab has no default project)
!gcloud storage buckets list --project=<lab-project>
```
