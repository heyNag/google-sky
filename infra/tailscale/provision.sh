#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STARTUP_SCRIPT="$SCRIPT_DIR/startup.sh"
CONFIG_DIR="${GSKY_CONFIG_DIR:-$HOME/.config/gsky}"
CONFIG_FILE="$CONFIG_DIR/config.env"

MACHINE_TYPE="e2-micro"
BOOT_DISK_TYPE="pd-standard"
IMAGE_FAMILY="debian-12"
IMAGE_PROJECT="debian-cloud"
NETWORK_TIER="STANDARD"
NETWORK="default"
NETWORK_TAG="tailscale-exit"
LABEL="service=tailscale"
IAP_SOURCE_RANGE="35.235.240.0/20"

PROFILE=""
CUSTOM_ZONE=""
CUSTOM_NAME=""
USE_SPOT=0
INSTANCE_NAME=""
ZONE=""
BOOT_DISK_SIZE=""
PROVISIONING_MODEL="STANDARD"
ON_DEMAND=0

usage() {
  cat <<'EOF'
Provision a Google Cloud Tailscale exit node in GSKY_INFRA_PROJECT.

Usage:
  ./infra/tailscale/provision.sh <profile> [--name=SLUG] [--spot]
  ./infra/tailscale/provision.sh --region=<profile> [--name=SLUG] [--spot]
  ./infra/tailscale/provision.sh --zone=<gcp-zone> [--name=SLUG] [--spot]

Built-in Profiles & City Aliases:
  us-west1  (alias: us)                   gc-exit-us-west1   us-west1-b              30GB pd-standard  Always Free (STANDARD only)
  mumbai    (alias: asia-south1)          gc-exit-mumbai     asia-south1-b           10GB pd-standard  On-demand (optional --spot)
  delhi     (alias: asia-south2)          gc-exit-delhi      asia-south2-a           10GB pd-standard  On-demand (optional --spot)
  singapore (alias: sg, asia-southeast1)  gc-exit-singapore  asia-southeast1-b       10GB pd-standard  On-demand (optional --spot)
  bangkok   (alias: bkk, asia-southeast3) gc-exit-bangkok    asia-southeast3-a       10GB pd-standard  On-demand (optional --spot)
  tokyo     (alias: asia-northeast1)      gc-exit-tokyo      asia-northeast1-a       10GB pd-standard  On-demand (optional --spot)
  london    (alias: europe-west2)         gc-exit-london     europe-west2-a          10GB pd-standard  On-demand (optional --spot)
  frankfurt (alias: europe-west3)         gc-exit-frankfurt  europe-west3-a          10GB pd-standard  On-demand (optional --spot)
  sydney    (alias: australia-southeast1) gc-exit-sydney     australia-southeast1-a  10GB pd-standard  On-demand (optional --spot)

Arbitrary GCP Zone:
  --zone=asia-northeast1-b                Maps known regions to city slug (gc-exit-tokyo)
  --zone=europe-north1-a                  Falls back to gc-exit-<region> (gc-exit-europe-north1)
  --zone=europe-north1-a --name=finland   Overrides auto-name -> gc-exit-finland

Convenience wrappers:
  ./infra/tailscale/provision-us-west1.sh
  ./infra/tailscale/provision-mumbai.sh [--spot]
  ./infra/tailscale/provision-delhi.sh [--spot]

Options:
  --region=PROFILE   Select a built-in profile or city/region alias
  --zone=ZONE        Provision in any valid GCP zone (10GB pd-standard, e2-micro,
                     STANDARD network tier, optional --spot)
  --name=SLUG        Custom node name slug (produces gc-exit-<slug>; leading
                     'gc-exit-' is accepted without duplicating the prefix)
  --spot             Use Spot VM pricing (--provisioning-model=SPOT, stop on preemption).
                     Supported on on-demand/custom nodes; disallowed on the us-west1
                     profile to preserve Always Free eligibility.
  -h, --help         Show this help message

Configuration:
  Reads GSKY_INFRA_PROJECT from the environment or ~/.config/gsky/config.env
  (override config directory with GSKY_CONFIG_DIR).

Enrollment:
  Default: interactive one-time browser login over IAP SSH (no auth key required).
  Optional: set TS_AUTHKEY in the environment at creation time to enroll automatically
            over IAP SSH without persisting the key in git, config, or VM metadata.
EOF
}

region_to_slug() {
  local region="$1"
  case "$region" in
    asia-south1) printf '%s' "mumbai" ;;
    asia-south2) printf '%s' "delhi" ;;
    asia-southeast1) printf '%s' "singapore" ;;
    asia-southeast3) printf '%s' "bangkok" ;;
    asia-northeast1) printf '%s' "tokyo" ;;
    europe-west2) printf '%s' "london" ;;
    europe-west3) printf '%s' "frankfurt" ;;
    australia-southeast1) printf '%s' "sydney" ;;
    *) printf '%s' "$region" ;;
  esac
}

normalize_name_slug() {
  local raw="$1"
  raw="${raw#gc-exit-}"
  if [[ -z "$raw" || ! "$raw" =~ ^[a-z0-9]([a-z0-9-]{0,53}[a-z0-9])?$ ]]; then
    echo "Invalid --name slug: '$1' (must use lowercase letters, digits, and hyphens, e.g. 'tokyo')." >&2
    exit 1
  fi
  printf 'gc-exit-%s' "$raw"
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help)
        usage
        exit 0
        ;;
      --spot)
        USE_SPOT=1
        ;;
      --region=*)
        PROFILE="${1#--region=}"
        ;;
      --region)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --region" >&2
          usage >&2
          exit 1
        fi
        PROFILE="$2"
        shift
        ;;
      --zone=*)
        CUSTOM_ZONE="${1#--zone=}"
        ;;
      --zone)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --zone" >&2
          usage >&2
          exit 1
        fi
        CUSTOM_ZONE="$2"
        shift
        ;;
      --name=*)
        CUSTOM_NAME="${1#--name=}"
        ;;
      --name)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --name" >&2
          usage >&2
          exit 1
        fi
        CUSTOM_NAME="$2"
        shift
        ;;
      -*)
        echo "Unknown option: $1" >&2
        usage >&2
        exit 1
        ;;
      *)
        if [[ -z "$PROFILE" ]]; then
          PROFILE="$1"
        else
          echo "Unexpected argument: $1" >&2
          usage >&2
          exit 1
        fi
        ;;
    esac
    shift
  done

  if [[ -n "$PROFILE" && -n "$CUSTOM_ZONE" ]]; then
    echo "Cannot combine a profile/region ('$PROFILE') with --zone ('$CUSTOM_ZONE'); pass only one." >&2
    usage >&2
    exit 1
  fi

  if [[ -z "$PROFILE" && -z "$CUSTOM_ZONE" ]]; then
    echo "Missing exit-node target (pass a profile like us-west1|mumbai|delhi|tokyo|singapore|london or --zone=<gcp-zone>)." >&2
    usage >&2
    exit 1
  fi

  if [[ -n "$CUSTOM_ZONE" ]]; then
    if [[ ! "$CUSTOM_ZONE" =~ ^[a-z]+-[a-z0-9-]+-[a-z]$ ]]; then
      echo "Invalid GCP zone: $CUSTOM_ZONE (expected format like asia-northeast1-a)." >&2
      exit 1
    fi
    local derived_region="${CUSTOM_ZONE%-*}"
    local default_slug
    default_slug="$(region_to_slug "$derived_region")"
    INSTANCE_NAME="gc-exit-${default_slug}"
    ZONE="$CUSTOM_ZONE"
    BOOT_DISK_SIZE="10GB"
    ON_DEMAND=1
  else
    case "$PROFILE" in
      us-west1|us)
        INSTANCE_NAME="gc-exit-us-west1"
        ZONE="us-west1-b"
        BOOT_DISK_SIZE="30GB"
        ON_DEMAND=0
        if [[ "$USE_SPOT" -eq 1 ]]; then
          echo "--spot is not allowed for us-west1 (gc-exit-us-west1 must use STANDARD provisioning to qualify for Always Free)." >&2
          exit 1
        fi
        ;;
      mumbai|asia-south1)
        INSTANCE_NAME="gc-exit-mumbai"
        ZONE="asia-south1-b"
        BOOT_DISK_SIZE="10GB"
        ON_DEMAND=1
        ;;
      delhi|asia-south2)
        INSTANCE_NAME="gc-exit-delhi"
        ZONE="asia-south2-a"
        BOOT_DISK_SIZE="10GB"
        ON_DEMAND=1
        ;;
      singapore|sg|asia-southeast1)
        INSTANCE_NAME="gc-exit-singapore"
        ZONE="asia-southeast1-b"
        BOOT_DISK_SIZE="10GB"
        ON_DEMAND=1
        ;;
      bangkok|bkk|asia-southeast3)
        INSTANCE_NAME="gc-exit-bangkok"
        ZONE="asia-southeast3-a"
        BOOT_DISK_SIZE="10GB"
        ON_DEMAND=1
        ;;
      tokyo|asia-northeast1)
        INSTANCE_NAME="gc-exit-tokyo"
        ZONE="asia-northeast1-a"
        BOOT_DISK_SIZE="10GB"
        ON_DEMAND=1
        ;;
      london|europe-west2)
        INSTANCE_NAME="gc-exit-london"
        ZONE="europe-west2-a"
        BOOT_DISK_SIZE="10GB"
        ON_DEMAND=1
        ;;
      frankfurt|europe-west3)
        INSTANCE_NAME="gc-exit-frankfurt"
        ZONE="europe-west3-a"
        BOOT_DISK_SIZE="10GB"
        ON_DEMAND=1
        ;;
      sydney|australia-southeast1)
        INSTANCE_NAME="gc-exit-sydney"
        ZONE="australia-southeast1-a"
        BOOT_DISK_SIZE="10GB"
        ON_DEMAND=1
        ;;
      *)
        echo "Unknown exit-node profile: $PROFILE (use a built-in profile or pass --zone=<gcp-zone>)." >&2
        usage >&2
        exit 1
        ;;
    esac
  fi

  if [[ -n "$CUSTOM_NAME" ]]; then
    INSTANCE_NAME="$(normalize_name_slug "$CUSTOM_NAME")"
  fi

  if [[ "$USE_SPOT" -eq 1 ]]; then
    PROVISIONING_MODEL="SPOT"
  else
    PROVISIONING_MODEL="STANDARD"
  fi
}

load_infra_project() {
  if [[ -z "${GSKY_INFRA_PROJECT:-}" && -f "$CONFIG_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
  fi
  if [[ -z "${GSKY_INFRA_PROJECT:-}" ]]; then
    echo "GSKY_INFRA_PROJECT is not set. Run 'gsky init' or export GSKY_INFRA_PROJECT." >&2
    exit 1
  fi
}

ensure_compute_api() {
  local project="$1"
  local enabled
  enabled="$(gcloud services list --enabled \
    --project="$project" \
    --filter="config.name=compute.googleapis.com" \
    --format="value(config.name)" \
    --quiet)"
  if [[ "$enabled" != "compute.googleapis.com" ]]; then
    echo "Enabling compute.googleapis.com on $project..."
    gcloud services enable compute.googleapis.com --project="$project" --quiet
  else
    echo "compute.googleapis.com is already enabled on $project."
  fi
}

ensure_firewall_rule() {
  local project="$1"
  local name="$2"
  shift 2

  if gcloud compute firewall-rules describe "$name" \
    --project="$project" \
    --quiet >/dev/null 2>&1; then
    echo "Firewall rule '$name' already exists on $project; skipping."
    return 0
  fi

  echo "Creating firewall rule '$name' on $project..."
  gcloud compute firewall-rules create "$name" \
    --project="$project" \
    --network="$NETWORK" \
    --direction=INGRESS \
    --target-tags="$NETWORK_TAG" \
    "$@" \
    --quiet
}

ensure_firewall_rules() {
  local project="$1"

  ensure_firewall_rule "$project" "allow-tailscale-udp" \
    --action=ALLOW \
    --rules=udp:41641 \
    --source-ranges=0.0.0.0/0 \
    --priority=1000 \
    --description="Allow direct Tailscale UDP 41641 connections to Tailscale exit nodes"

  ensure_firewall_rule "$project" "allow-tailscale-iap-ssh" \
    --action=ALLOW \
    --rules=tcp:22 \
    --source-ranges="$IAP_SOURCE_RANGE" \
    --priority=1000 \
    --description="Allow SSH over Google IAP (35.235.240.0/20) to Tailscale exit nodes"

  ensure_firewall_rule "$project" "deny-tailscale-public-ssh" \
    --action=DENY \
    --rules=tcp:22 \
    --source-ranges=0.0.0.0/0 \
    --priority=1100 \
    --description="Block direct public SSH (port 22) to Tailscale exit nodes"
}

ensure_instance() {
  local project="$1"

  if gcloud compute instances describe "$INSTANCE_NAME" \
    --project="$project" \
    --zone="$ZONE" \
    --quiet >/dev/null 2>&1; then
    echo "Instance '$INSTANCE_NAME' already exists in $project ($ZONE); skipping creation."
    return 0
  fi

  if [[ ! -f "$STARTUP_SCRIPT" ]]; then
    echo "Missing startup script: $STARTUP_SCRIPT" >&2
    exit 1
  fi

  local tier_desc="Always Free"
  if [[ "$ON_DEMAND" -eq 1 ]]; then
    if [[ "$USE_SPOT" -eq 1 ]]; then
      tier_desc="On-demand Spot"
    else
      tier_desc="On-demand"
    fi
  fi

  echo "Creating $tier_desc VM '$INSTANCE_NAME' in $project ($ZONE)..."
  local create_args=(
    compute instances create "$INSTANCE_NAME"
    "--project=$project"
    "--zone=$ZONE"
    "--machine-type=$MACHINE_TYPE"
    "--provisioning-model=$PROVISIONING_MODEL"
    "--boot-disk-type=$BOOT_DISK_TYPE"
    "--boot-disk-size=$BOOT_DISK_SIZE"
    "--image-family=$IMAGE_FAMILY"
    "--image-project=$IMAGE_PROJECT"
    "--network=$NETWORK"
    "--network-tier=$NETWORK_TIER"
    --can-ip-forward
    "--tags=$NETWORK_TAG"
    "--labels=$LABEL"
    --no-service-account
    --no-scopes
    "--metadata-from-file=startup-script=$STARTUP_SCRIPT"
    --quiet
  )

  if [[ "$USE_SPOT" -eq 1 ]]; then
    create_args+=("--instance-termination-action=STOP")
  fi

  gcloud "${create_args[@]}"
}

print_manual_enrollment() {
  local project="$1"
  cat <<EOF

Next step — enroll $INSTANCE_NAME via one-time interactive browser login over IAP SSH:
  gcloud compute ssh $INSTANCE_NAME --project=$project --zone=$ZONE --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"

Wait ~30-60 seconds after initial creation for the startup script to finish installing Tailscale.
Then approve the exit node in the Tailscale Admin Console:
  https://login.tailscale.com/admin/machines
EOF
  if [[ "$ON_DEMAND" -eq 1 ]]; then
    cat <<EOF

Cost reminder — $INSTANCE_NAME is an on-demand regional node; stop or delete it when done:
  gsky exit-node stop $INSTANCE_NAME
  gsky exit-node delete $INSTANCE_NAME
EOF
  fi
}

enroll_with_authkey() {
  local project="$1"
  local attempts="${GSKY_SSH_RETRY_ATTEMPTS:-10}"
  local delay="${GSKY_SSH_RETRY_DELAY:-5}"
  local remote_cmd
  remote_cmd="$(cat <<'EOF'
set -eu
umask 077
key_file="$(mktemp)"
trap 'rm -f "$key_file"' EXIT
cat > "$key_file"
i=0
while [ "$i" -lt 30 ]; do
  if command -v tailscale >/dev/null 2>&1 && systemctl is-active --quiet tailscaled; then
    break
  fi
  i=$((i + 1))
  sleep 2
done
sudo tailscale up --advertise-exit-node --auth-key="$(cat "$key_file")"
EOF
)"

  echo "TS_AUTHKEY detected in environment; enrolling $INSTANCE_NAME over IAP SSH..."
  local attempt=1
  while [[ "$attempt" -le "$attempts" ]]; do
    if printf '%s\n' "$TS_AUTHKEY" | gcloud compute ssh "$INSTANCE_NAME" \
      --project="$project" \
      --zone="$ZONE" \
      --tunnel-through-iap \
      --quiet \
      --command="$remote_cmd"; then
      echo ""
      echo "Automated Tailscale enrollment succeeded for $INSTANCE_NAME."
      echo "Approve the exit node in the Tailscale Admin Console (unless auto-approved by ACL/tag):"
      echo "  https://login.tailscale.com/admin/machines"
      if [[ "$ON_DEMAND" -eq 1 ]]; then
        echo ""
        echo "Cost reminder — $INSTANCE_NAME is an on-demand regional node; stop or delete it when done:"
        echo "  gsky exit-node stop $INSTANCE_NAME"
        echo "  gsky exit-node delete $INSTANCE_NAME"
      fi
      return 0
    fi
    if [[ "$attempt" -lt "$attempts" ]]; then
      echo "Waiting for IAP SSH on $INSTANCE_NAME (attempt $attempt/$attempts)..." >&2
      sleep "$delay"
    fi
    attempt=$((attempt + 1))
  done

  echo "Automatic enrollment failed after $attempts attempts." >&2
  print_manual_enrollment "$project" >&2
  return 1
}

main() {
  parse_args "$@"
  load_infra_project
  local project="$GSKY_INFRA_PROJECT"

  ensure_compute_api "$project"
  ensure_firewall_rules "$project"
  ensure_instance "$project"

  if [[ -n "${TS_AUTHKEY:-}" ]]; then
    enroll_with_authkey "$project"
  else
    print_manual_enrollment "$project"
  fi
}

main "$@"
