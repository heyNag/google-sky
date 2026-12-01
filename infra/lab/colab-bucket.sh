#!/usr/bin/env bash
set -euo pipefail

CONFIG_DIR="${GSKY_CONFIG_DIR:-$HOME/.config/gsky}"
CONFIG_FILE="$CONFIG_DIR/config.env"
TMP_DIR=""

cleanup() {
  if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

usage() {
  cat <<'EOF'
Provision and clean up a US Always Free regional Cloud Storage bucket in *-lab for Colab ML datasets and checkpoints.

Usage:
  ./infra/lab/colab-bucket.sh create [experiment] [--bucket=NAME] [--location=REGION] [--expire-days=N|--no-expire] [--project=ID] [--allow-paid-region]
  ./infra/lab/colab-bucket.sh list [--project=ID]
  ./infra/lab/colab-bucket.sh clean [experiment|--bucket=NAME] [--project=ID] [--yes]
  ./infra/lab/colab-bucket.sh delete [experiment|--bucket=NAME] [--project=ID] [--yes]

Also available via:
  gsky lab-bucket create|list|clean|delete ...

Defaults & Guardrails:
  - Target project: --project, GSKY_LAB_PROJECT, or auto-detected '*-lab' project in GSKY_PROJECTS.
  - Bucket naming:  exp-<experiment>-<lab-project> (default experiment: 'colab').
  - Location:       us-west1 (Always Free US regions: us-west1, us-central1, us-east1; 5 GB Standard free).
  - Storage class:  STANDARD with --soft-delete-duration=0 (no 7-day soft-delete billing after wiping throwaway runs).
  - Security:       --uniform-bucket-level-access, --public-access-prevention, labels service=colab,experiment=<slug>.
  - Auto-expiry:    Deletes objects after 30 days (--expire-days=N or --no-expire) and aborts incomplete uploads after 3 days.
EOF
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

resolve_lab_project() {
  local explicit_project="$1"
  if [[ -n "$explicit_project" ]]; then
    LAB_PROJECT="$explicit_project"
    return 0
  fi

  local env_lab="${GSKY_LAB_PROJECT:-}"
  local env_projects="${GSKY_PROJECTS:-}"
  if [[ -f "$CONFIG_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
    [[ -n "$env_lab" ]] && GSKY_LAB_PROJECT="$env_lab"
    [[ -n "$env_projects" ]] && GSKY_PROJECTS="$env_projects"
  fi

  if [[ -n "${GSKY_LAB_PROJECT:-}" ]]; then
    LAB_PROJECT="$GSKY_LAB_PROJECT"
    return 0
  fi

  if [[ -n "${GSKY_PROJECTS:-}" ]]; then
    local raw_projects=()
    IFS=',' read -r -a raw_projects <<< "$GSKY_PROJECTS"
    local p
    for p in "${raw_projects[@]+"${raw_projects[@]}"}"; do
      p="$(trim "$p")"
      if [[ "$p" == *-lab ]]; then
        LAB_PROJECT="$p"
        return 0
      fi
    done
  fi

  echo "Could not determine *-lab project. Set GSKY_LAB_PROJECT, include a '*-lab' project in GSKY_PROJECTS, or pass --project=<id>." >&2
  exit 1
}

normalize_experiment_slug() {
  local raw="$1"
  raw="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]')"
  raw="${raw#exp-}"
  if [[ -z "$raw" || ! "$raw" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]]; then
    echo "Invalid experiment name: '$1' (use lowercase letters, digits, hyphens, e.g. 'colab' or 'vision')." >&2
    exit 1
  fi
  printf '%s' "$raw"
}

resolve_bucket_name() {
  local explicit_bucket="$1"
  local experiment="$2"
  local project="$3"
  local b=""

  if [[ -n "$explicit_bucket" ]]; then
    b="$explicit_bucket"
  else
    b="exp-${experiment}-${project}"
  fi
  b="${b#gs://}"
  b="${b%/}"

  if [[ ! "$b" =~ ^[a-z0-9][a-z0-9._-]{1,61}[a-z0-9]$ ]]; then
    echo "Invalid GCS bucket name: '$b'." >&2
    exit 1
  fi
  printf '%s' "$b"
}

print_tsv_table() {
  local header="$1"
  local data_file="$2"
  {
    printf '%s\n' "$header"
    cat "$data_file"
  } | awk -F'\t' '
    {
      rows[NR] = $0
      for (i = 1; i <= NF; i++) {
        if (length($i) > width[i]) width[i] = length($i)
      }
    }
    END {
      for (r = 1; r <= NR; r++) {
        n = split(rows[r], cols, "\t")
        for (i = 1; i <= n; i++) {
          if (i < n) {
            printf "%-*s  ", width[i], cols[i]
          } else {
            printf "%s\n", cols[i]
          }
        }
      }
    }
  '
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
  fi
}

cmd_create() {
  local experiment="colab"
  local has_experiment=0
  local explicit_bucket=""
  local explicit_project=""
  local location="us-west1"
  local expire_days="30"
  local no_expire=0
  local allow_paid_region=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help)
        usage
        return 0
        ;;
      --bucket=*) explicit_bucket="${1#--bucket=}" ;;
      --bucket)
        [[ $# -lt 2 ]] && { echo "Missing value for --bucket" >&2; exit 1; }
        explicit_bucket="$2"; shift ;;
      --location=*) location="${1#--location=}" ;;
      --location)
        [[ $# -lt 2 ]] && { echo "Missing value for --location" >&2; exit 1; }
        location="$2"; shift ;;
      --project=*) explicit_project="${1#--project=}" ;;
      --project)
        [[ $# -lt 2 ]] && { echo "Missing value for --project" >&2; exit 1; }
        explicit_project="$2"; shift ;;
      --expire-days=*) expire_days="${1#--expire-days=}" ;;
      --expire-days)
        [[ $# -lt 2 ]] && { echo "Missing value for --expire-days" >&2; exit 1; }
        expire_days="$2"; shift ;;
      --no-expire) no_expire=1 ;;
      --allow-paid-region) allow_paid_region=1 ;;
      -*)
        echo "Unknown option: $1" >&2
        usage >&2
        exit 1
        ;;
      *)
        if [[ "$has_experiment" -eq 0 ]]; then
          experiment="$1"
          has_experiment=1
        else
          echo "Unexpected argument: $1" >&2
          usage >&2
          exit 1
        fi
        ;;
    esac
    shift
  done

  experiment="$(normalize_experiment_slug "$experiment")"
  location="$(printf '%s' "$location" | tr '[:upper:]' '[:lower:]')"
  case "$location" in
    us-west1|us-central1|us-east1) ;;
    *)
      if [[ "$allow_paid_region" -ne 1 ]]; then
        echo "Location '$location' is outside the US Always Free regions (us-west1, us-central1, us-east1). Pass --allow-paid-region to override." >&2
        exit 1
      fi
      if [[ ! "$location" =~ ^[a-z]+-[a-z0-9-]+$ ]]; then
        echo "Invalid regional GCS location: '$location'." >&2
        exit 1
      fi
      ;;
  esac

  if [[ "$no_expire" -ne 1 ]]; then
    if [[ ! "$expire_days" =~ ^[1-9][0-9]*$ ]]; then
      echo "Invalid --expire-days value: '$expire_days' (expected positive integer)." >&2
      exit 1
    fi
  fi

  resolve_lab_project "$explicit_project"
  local project="$LAB_PROJECT"
  local bucket
  bucket="$(resolve_bucket_name "$explicit_bucket" "$experiment" "$project")"
  local uri="gs://${bucket}"

  ensure_storage_api "$project"

  if gcloud storage buckets describe "$uri" --project="$project" --quiet >/dev/null 2>&1; then
    echo "Colab bucket '$uri' already exists in $project; syncing labels and lifecycle policy..."
  else
    echo "Creating Always Free Colab bucket '$uri' in $project ($location, STANDARD, soft-delete=0)..."
    gcloud storage buckets create "$uri" \
      --project="$project" \
      --location="$location" \
      --default-storage-class=STANDARD \
      --uniform-bucket-level-access \
      --public-access-prevention \
      --soft-delete-duration=0 \
      --labels="service=colab,experiment=${experiment}" \
      --quiet
  fi

  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/gsky-colab.XXXXXX")"
  local lifecycle_file="$TMP_DIR/lifecycle.json"
  if [[ "$no_expire" -eq 1 ]]; then
    cat > "$lifecycle_file" <<'EOF'
{
  "rule": [
    {
      "action": { "type": "AbortIncompleteMultipartUpload" },
      "condition": { "age": 3 }
    }
  ]
}
EOF
  else
    cat > "$lifecycle_file" <<EOF
{
  "rule": [
    {
      "action": { "type": "Delete" },
      "condition": { "age": ${expire_days} }
    },
    {
      "action": { "type": "AbortIncompleteMultipartUpload" },
      "condition": { "age": 3 }
    }
  ]
}
EOF
  fi

  gcloud storage buckets update "$uri" \
    --project="$project" \
    --update-labels="service=colab,experiment=${experiment}" \
    --lifecycle-file="$lifecycle_file" \
    --soft-delete-duration=0 \
    --uniform-bucket-level-access \
    --public-access-prevention \
    --quiet

  cat <<EOF

Colab dataset bucket ready: ${uri} (${location}, STANDARD, project: ${project})
Always Free quota: 5 GB regional Standard storage in us-west1/us-central1/us-east1.

Google Colab quick snippet:
  from google.colab import auth
  auth.authenticate_user()
  !gcloud storage ls ${uri}/
  !gcloud storage cp ./checkpoints/ ${uri}/checkpoints/ --recursive

Cleanup commands when done:
  gsky lab-bucket clean ${experiment}
  gsky lab-bucket delete ${experiment}
EOF
}

cmd_list() {
  local explicit_project=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help) usage; return 0 ;;
      --project=*) explicit_project="${1#--project=}" ;;
      --project)
        [[ $# -lt 2 ]] && { echo "Missing value for --project" >&2; exit 1; }
        explicit_project="$2"; shift ;;
      *)
        echo "Unexpected argument: $1" >&2
        usage >&2
        exit 1
        ;;
    esac
    shift
  done

  resolve_lab_project "$explicit_project"
  local project="$LAB_PROJECT"
  local tab=$'\t'
  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/gsky-colab.XXXXXX")"
  local tmp_raw="$TMP_DIR/list.raw"
  local tmp_tsv="$TMP_DIR/list.tsv"

  if ! gcloud storage buckets list \
    --project="$project" \
    --filter="labels.service=colab" \
    --format="value[separator=\"${tab}\"](name,location,location_type,default_storage_class,labels.experiment)" \
    --quiet >"$tmp_raw"; then
    return 1
  fi

  if [[ ! -s "$tmp_raw" ]]; then
    echo "No Colab buckets found in $project (label service=colab)."
    return 0
  fi

  awk -F'\t' 'NF > 0 && $1 != "" {
    loc = ($2 != "" ? $2 : "-")
    ltype = ($3 != "" ? $3 : "-")
    sclass = ($4 != "" ? $4 : "-")
    experiment = ($5 != "" ? $5 : "-")
    printf "%s\t%s\t%s\t%s\t%s\n", $1, loc, ltype, sclass, experiment
  }' "$tmp_raw" > "$tmp_tsv"

  print_tsv_table "BUCKET${tab}LOCATION${tab}TYPE${tab}STORAGE_CLASS${tab}EXPERIMENT" "$tmp_tsv"
}

cmd_clean_or_delete() {
  local mode="$1"
  shift
  local target=""
  local explicit_bucket=""
  local explicit_project=""
  local skip_confirm=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help) usage; return 0 ;;
      --bucket=*) explicit_bucket="${1#--bucket=}" ;;
      --bucket)
        [[ $# -lt 2 ]] && { echo "Missing value for --bucket" >&2; exit 1; }
        explicit_bucket="$2"; shift ;;
      --project=*) explicit_project="${1#--project=}" ;;
      --project)
        [[ $# -lt 2 ]] && { echo "Missing value for --project" >&2; exit 1; }
        explicit_project="$2"; shift ;;
      --yes|-y) skip_confirm=1 ;;
      -*)
        echo "Unknown option: $1" >&2
        usage >&2
        exit 1
        ;;
      *)
        if [[ -z "$target" ]]; then
          target="$1"
        else
          echo "Unexpected argument: $1" >&2
          usage >&2
          exit 1
        fi
        ;;
    esac
    shift
  done

  resolve_lab_project "$explicit_project"
  local project="$LAB_PROJECT"
  local bucket=""

  if [[ -n "$explicit_bucket" ]]; then
    bucket="$(resolve_bucket_name "$explicit_bucket" "colab" "$project")"
  elif [[ -z "$target" ]]; then
    bucket="$(resolve_bucket_name "" "colab" "$project")"
  elif [[ "$target" == gs://* || "$target" == exp-*-"$project" ]]; then
    bucket="$(resolve_bucket_name "$target" "colab" "$project")"
  else
    local slug
    slug="$(normalize_experiment_slug "$target")"
    bucket="$(resolve_bucket_name "" "$slug" "$project")"
  fi

  local uri="gs://${bucket}"
  if ! gcloud storage buckets describe "$uri" --project="$project" --quiet >/dev/null 2>&1; then
    echo "Bucket '$uri' not found in $project." >&2
    return 1
  fi

  if [[ "$skip_confirm" -ne 1 ]]; then
    local prompt=""
    if [[ "$mode" == "clean" ]]; then
      prompt="Delete ALL objects inside '${uri}' (keeping the empty bucket) in ${project}? [y/N]: "
    else
      prompt="Delete bucket '${uri}' AND all objects inside it in ${project}? [y/N]: "
    fi
    local reply=""
    read -r -p "$prompt" reply || true
    case "$reply" in
      y|Y|yes|YES) ;;
      *)
        echo "Aborted."
        return 1
        ;;
    esac
  fi

  if [[ "$mode" == "clean" ]]; then
    echo "Removing all objects from ${uri}..."
    TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/gsky-colab.XXXXXX")"
    local rm_err="$TMP_DIR/rm.err"
    if ! gcloud storage rm --recursive --all-versions "${uri}/**" --project="$project" --quiet 2>"$rm_err"; then
      if grep -qiE 'matched no objects|not found' "$rm_err"; then
        echo "Bucket '${uri}' is already empty."
        return 0
      fi
      cat "$rm_err" >&2
      return 1
    fi
    echo "Emptied '${uri}' (bucket kept ready for reuse)."
  else
    echo "Deleting bucket '${uri}' and all objects inside it..."
    gcloud storage rm --recursive --all-versions "$uri" --project="$project" --quiet
    echo "Deleted '${uri}'."
  fi
}

case "${1:-}" in
  create) shift; cmd_create "$@" ;;
  list) shift; cmd_list "$@" ;;
  clean) shift; cmd_clean_or_delete clean "$@" ;;
  delete) shift; cmd_clean_or_delete delete "$@" ;;
  -h|--help|"") usage ;;
  *) echo "Unknown command: $1" >&2; usage >&2; exit 1 ;;
esac
