#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_LIFECYCLE_FILE="$SCRIPT_DIR/lifecycle.json"
CONFIG_DIR="${GSKY_CONFIG_DIR:-$HOME/.config/gsky}"
CONFIG_FILE="$CONFIG_DIR/config.env"

BUCKET_NAME=""
LOCATION=""
STORAGE_CLASS="COLDLINE"
LIFECYCLE_FILE="$DEFAULT_LIFECYCLE_FILE"
ENABLE_VERSIONING=1

usage() {
  cat <<'EOF'
Provision a regional Coldline/Archive backup bucket with lifecycle retention rules in GSKY_INFRA_PROJECT (service=backups).

Usage:
  ./infra/backups/provision-bucket.sh [--bucket=<name>] [--location=<region>] [--storage-class=COLDLINE|ARCHIVE] [--lifecycle-file=<path>] [--no-versioning]

Options:
  --bucket=NAME              Globally unique GCS bucket name (default: <GSKY_INFRA_PROJECT>-backups, or GSKY_BACKUP_BUCKET).
  --location=REGION          Single GCP region (default: GSKY_REGION or asia-south1; use us-west1 for US regional backups).
  --storage-class=CLASS      Default storage class: COLDLINE (default) or ARCHIVE.
  --lifecycle-file=PATH      Custom lifecycle JSON file (default: infra/backups/lifecycle.json).
  --no-versioning            Disable object versioning (enabled by default for overwrite protection).
  -h, --help                 Show this help message.

Configuration:
  Reads GSKY_INFRA_PROJECT, GSKY_REGION, and optional GSKY_BACKUP_BUCKET from the environment
  or ~/.config/gsky/config.env (override directory with GSKY_CONFIG_DIR).
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help)
        usage
        exit 0
        ;;
      --bucket=*)
        BUCKET_NAME="${1#--bucket=}"
        ;;
      --bucket)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --bucket" >&2
          usage >&2
          exit 1
        fi
        BUCKET_NAME="$2"
        shift
        ;;
      --location=*)
        LOCATION="${1#--location=}"
        ;;
      --location)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --location" >&2
          usage >&2
          exit 1
        fi
        LOCATION="$2"
        shift
        ;;
      --storage-class=*)
        STORAGE_CLASS="${1#--storage-class=}"
        ;;
      --storage-class)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --storage-class" >&2
          usage >&2
          exit 1
        fi
        STORAGE_CLASS="$2"
        shift
        ;;
      --lifecycle-file=*)
        LIFECYCLE_FILE="${1#--lifecycle-file=}"
        ;;
      --lifecycle-file)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --lifecycle-file" >&2
          usage >&2
          exit 1
        fi
        LIFECYCLE_FILE="$2"
        shift
        ;;
      --no-versioning)
        ENABLE_VERSIONING=0
        ;;
      *)
        echo "Unknown argument: $1" >&2
        usage >&2
        exit 1
        ;;
    esac
    shift
  done
}

load_config() {
  if [[ -f "$CONFIG_FILE" ]]; then
    local env_infra="${GSKY_INFRA_PROJECT:-}"
    local env_region="${GSKY_REGION:-}"
    local env_bucket="${GSKY_BACKUP_BUCKET:-}"
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
    [[ -n "$env_infra" ]] && GSKY_INFRA_PROJECT="$env_infra"
    [[ -n "$env_region" ]] && GSKY_REGION="$env_region"
    [[ -n "$env_bucket" ]] && GSKY_BACKUP_BUCKET="$env_bucket"
  fi
  if [[ -z "${GSKY_INFRA_PROJECT:-}" ]]; then
    echo "GSKY_INFRA_PROJECT is not set. Run 'gsky init' or export GSKY_INFRA_PROJECT." >&2
    exit 1
  fi
}

validate_inputs() {
  if [[ -z "$BUCKET_NAME" ]]; then
    BUCKET_NAME="${GSKY_BACKUP_BUCKET:-${GSKY_INFRA_PROJECT}-backups}"
  fi
  BUCKET_NAME="${BUCKET_NAME#gs://}"
  BUCKET_NAME="${BUCKET_NAME%/}"

  if [[ ! "$BUCKET_NAME" =~ ^[a-z0-9][a-z0-9._-]{1,61}[a-z0-9]$ ]]; then
    echo "Invalid GCS bucket name: '$BUCKET_NAME'." >&2
    exit 1
  fi

  if [[ -z "$LOCATION" ]]; then
    LOCATION="${GSKY_REGION:-asia-south1}"
  fi
  LOCATION="$(printf '%s' "$LOCATION" | tr '[:upper:]' '[:lower:]')"
  if [[ ! "$LOCATION" =~ ^[a-z]+-[a-z0-9-]+$ ]]; then
    echo "Invalid regional GCS location: '$LOCATION' (expected a single region such as asia-south1 or us-west1)." >&2
    exit 1
  fi

  STORAGE_CLASS="$(printf '%s' "$STORAGE_CLASS" | tr '[:lower:]' '[:upper:]')"
  case "$STORAGE_CLASS" in
    COLDLINE|ARCHIVE) ;;
    *)
      echo "Invalid --storage-class: '$STORAGE_CLASS' (expected COLDLINE or ARCHIVE)." >&2
      exit 1
      ;;
  esac

  if [[ ! -f "$LIFECYCLE_FILE" ]]; then
    echo "Missing lifecycle file: $LIFECYCLE_FILE" >&2
    exit 1
  fi
}

ensure_storage_api() {
  local project="$1"
  local enabled
  enabled="$(gcloud services list --enabled \
    --project="$project" \
    --filter="config.name=storage.googleapis.com" \
    --format="value(config.name)" \
    --quiet)"
  if [[ "$enabled" != "storage.googleapis.com" ]]; then
    echo "Enabling storage.googleapis.com on $project..."
    gcloud services enable storage.googleapis.com --project="$project" --quiet
  else
    echo "storage.googleapis.com is already enabled on $project."
  fi
}

ensure_bucket() {
  local project="$1"
  local uri="gs://${BUCKET_NAME}"

  if gcloud storage buckets describe "$uri" \
    --project="$project" \
    --quiet >/dev/null 2>&1; then
    echo "Backup bucket '$uri' already exists; syncing labels, versioning, and lifecycle policy..."
  else
    echo "Creating regional $STORAGE_CLASS backup bucket '$uri' in $project ($LOCATION)..."
    gcloud storage buckets create "$uri" \
      --project="$project" \
      --location="$LOCATION" \
      --default-storage-class="$STORAGE_CLASS" \
      --uniform-bucket-level-access \
      --public-access-prevention \
      --labels="service=backups" \
      --quiet
  fi

  local update_args=(
    storage buckets update "$uri"
    "--project=$project"
    "--update-labels=service=backups"
    "--lifecycle-file=$LIFECYCLE_FILE"
    --uniform-bucket-level-access
    --public-access-prevention
    --quiet
  )
  if [[ "$ENABLE_VERSIONING" -eq 1 ]]; then
    update_args+=(--versioning)
  else
    update_args+=(--no-versioning)
  fi

  gcloud "${update_args[@]}"
}

print_usage_examples() {
  cat <<EOF

Backup bucket ready: gs://${BUCKET_NAME} ($LOCATION, $STORAGE_CLASS, label service=backups)

Example sync command (dry-run first with --dry-run):
  gcloud storage rsync --recursive --dry-run ~/Backups/ gs://${BUCKET_NAME}/workstation/
  gcloud storage rsync --recursive ~/Backups/ gs://${BUCKET_NAME}/workstation/

Verify in gsky idle-resource audit:
  gsky status
EOF
}

main() {
  parse_args "$@"
  load_config
  validate_inputs

  local project="$GSKY_INFRA_PROJECT"
  ensure_storage_api "$project"
  ensure_bucket "$project"
  print_usage_examples
}

main "$@"
