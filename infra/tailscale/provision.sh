#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STARTUP_SCRIPT="$SCRIPT_DIR/startup.sh"
CONFIG_DIR="${GSKY_CONFIG_DIR:-$HOME/.config/gsky}"
CONFIG_FILE="$CONFIG_DIR/config.env"
SSH_ERR_FILE=""

cleanup() {
  if [[ -n "${SSH_ERR_FILE:-}" && -f "$SSH_ERR_FILE" ]]; then
    rm -f "$SSH_ERR_FILE"
  fi
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

DEFAULT_MACHINE_TYPE="e2-micro"
DEFAULT_BOOT_DISK_TYPE="pd-standard"
DEFAULT_BOOT_DISK_SIZE="10GB"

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
CUSTOM_MACHINE_TYPE=""
CUSTOM_DISK_TYPE=""
CUSTOM_TS_TAGS=""
HAS_CUSTOM_TS_TAGS=0
CUSTOM_TS_HOSTNAME=""
USE_SPOT=0

INSTANCE_NAME=""
ZONE=""
REGION=""
MACHINE_TYPE="$DEFAULT_MACHINE_TYPE"
BOOT_DISK_TYPE="$DEFAULT_BOOT_DISK_TYPE"
BOOT_DISK_SIZE="$DEFAULT_BOOT_DISK_SIZE"
PROVISIONING_MODEL="STANDARD"
TAILSCALE_TAGS=""
TAILSCALE_HOSTNAME=""
ON_DEMAND=1
IS_ALWAYS_FREE_US=0
INSTANCE_EXISTED=0
INSTANCE_STARTED=0

usage() {
  cat <<'EOF'
Provision a Google Cloud Tailscale exit node in GSKY_INFRA_PROJECT.

Usage:
  ./infra/tailscale/provision.sh <profile> [--name=SLUG] [--spot] [--machine-type=TYPE] [--disk-type=TYPE] [--advertise-tags=TAGS] [--tailscale-hostname=NAME]
  ./infra/tailscale/provision.sh --region=<profile> [--name=SLUG] [--spot] [--machine-type=TYPE] [--disk-type=TYPE] [--advertise-tags=TAGS] [--tailscale-hostname=NAME]
  ./infra/tailscale/provision.sh --zone=<gcp-zone> [--name=SLUG] [--spot] [--machine-type=TYPE] [--disk-type=TYPE] [--advertise-tags=TAGS] [--tailscale-hostname=NAME]

Built-in Profiles & City Aliases:
  us-west1  (alias: us)                   gc-exit-us-west1   us-west1-b              e2-micro      30GB pd-standard         Always Free (STANDARD only)
  mumbai    (alias: asia-south1)          gc-exit-mumbai     asia-south1-b           e2-micro      10GB pd-standard         On-demand (optional --spot)
  delhi     (alias: asia-south2)          gc-exit-delhi      asia-south2-a           e2-micro      10GB pd-standard         On-demand (optional --spot)
  singapore (alias: sg, asia-southeast1)  gc-exit-singapore  asia-southeast1-b       e2-micro      10GB pd-standard         On-demand (optional --spot)
  bangkok   (alias: bkk, asia-southeast3) gc-exit-bangkok    asia-southeast3-a       n4-highcpu-2  10GB hyperdisk-balanced  On-demand (4th-gen only; prefer --spot + delete)
  tokyo     (alias: asia-northeast1)      gc-exit-tokyo      asia-northeast1-a       e2-micro      10GB pd-standard         On-demand (optional --spot)
  london    (alias: europe-west2)         gc-exit-london     europe-west2-a          e2-micro      10GB pd-standard         On-demand (optional --spot)
  frankfurt (alias: europe-west3)         gc-exit-frankfurt  europe-west3-a          e2-micro      10GB pd-standard         On-demand (optional --spot)
  sydney    (alias: australia-southeast1) gc-exit-sydney     australia-southeast1-a  e2-micro      10GB pd-standard         On-demand (optional --spot)

Arbitrary GCP Zone:
  --zone=asia-northeast1-b                Maps known regions to city slug (gc-exit-tokyo)
  --zone=asia-southeast3-b                Applies Bangkok 4th-gen defaults (n4-highcpu-2 + hyperdisk-balanced)
  --zone=europe-north1-a                  Defaults to e2-micro + 10GB pd-standard (gc-exit-europe-north1)
  --zone=europe-north1-a --name=finland   Overrides auto-name -> gc-exit-finland

Options:
  --region=PROFILE           Select a built-in profile or city/region alias
  --zone=ZONE                Provision in any valid GCP zone (default: e2-micro, 10GB pd-standard,
                             STANDARD network tier, optional --spot)
  --name=SLUG                Custom node name slug (produces gc-exit-<slug>; leading
                             'gc-exit-' is accepted without duplicating the prefix)
  --machine-type=TYPE        Override Compute Engine machine type (e.g. n4-highcpu-2 for
                             4th-gen-only zones). Non-e2-micro overrides are rejected on us-west1.
  --disk-type=TYPE           Override boot disk type (e.g. hyperdisk-balanced for N4/C4 VMs).
                             Non-pd-standard overrides are rejected on us-west1.
  --spot                     Use Spot VM pricing (--provisioning-model=SPOT, stop on preemption).
                             Recommended for non-e2-micro nodes (e.g. bangkok) and ephemeral use;
                             disallowed on the us-west1 profile to preserve Always Free eligibility.
  --advertise-tags=TAGS      Optional comma-separated Tailscale ACL tags (e.g. tag:exit-node).
                             Precedence: --advertise-tags > TS_TAGS > GSKY_TAILSCALE_TAGS in config.env.
                             Pass --advertise-tags="" or TS_TAGS="" to explicitly clear defaults.
  --tailscale-hostname=NAME  Optional Tailscale node hostname passed to 'tailscale up --hostname'
                             (e.g. gc-us-west1). Falls back to TS_HOSTNAME env var; defaults to VM name.
  -h, --help                 Show this help message

Cost note:
  Non-e2-micro nodes (such as bangkok's n4-highcpu-2 + hyperdisk-balanced) cost more per hour
  than e2-micro. Use --spot and delete them with 'gsky exit-node delete <name>' when finished.

Configuration:
  Reads GSKY_INFRA_PROJECT and optional GSKY_TAILSCALE_TAGS / GSKY_TS_AUTHKEY_OP_REF from the
  environment or ~/.config/gsky/config.env (override config directory with GSKY_CONFIG_DIR).

Enrollment:
  Precedence: TS_AUTHKEY env var > GSKY_TS_AUTHKEY_OP_REF (via 1Password CLI 'op read') > interactive browser login.
  Idempotency: if the VM already exists and is stopped, it is started automatically; if it is already
               running and registered as a Tailscale exit node, enrollment is skipped ("nothing more to do").
  Default:  interactive one-time browser login over IAP SSH (no auth key required).
  Optional: set TS_AUTHKEY in the environment or GSKY_TS_AUTHKEY_OP_REF="op://Vault/Item/field" in
            ~/.config/gsky/config.env to enroll automatically over IAP SSH without persisting any
            secret in git, config.env, or VM metadata. Pass GSKY_TS_AUTHKEY_OP_REF="" to opt out.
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

apply_region_overrides() {
  local region="$1"
  MACHINE_TYPE="$DEFAULT_MACHINE_TYPE"
  BOOT_DISK_TYPE="$DEFAULT_BOOT_DISK_TYPE"
  BOOT_DISK_SIZE="$DEFAULT_BOOT_DISK_SIZE"
  ON_DEMAND=1

  if [[ "$IS_ALWAYS_FREE_US" -eq 1 ]]; then
    BOOT_DISK_SIZE="30GB"
    ON_DEMAND=0
    return 0
  fi

  # Per-region overrides for zones without e2-micro / pd-standard support.
  case "$region" in
    asia-southeast3)
      MACHINE_TYPE="n4-highcpu-2"
      BOOT_DISK_TYPE="hyperdisk-balanced"
      ;;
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

validate_gcp_token() {
  local flag="$1"
  local value="$2"
  if [[ -z "$value" || ! "$value" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]]; then
    echo "Invalid $flag value: '$value'." >&2
    exit 1
  fi
}

validate_ts_hostname() {
  local value="$1"
  if [[ -z "$value" || ! "$value" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
    echo "Invalid --tailscale-hostname value: '$value' (expected lowercase DNS label, e.g. 'gc-us-west1')." >&2
    exit 1
  fi
}

normalize_ts_tags() {
  local raw="$1"
  local result=""
  local item normalized
  local IFS=','
  local -a parts=()

  if [[ -z "$raw" || "$raw" == ,* || "$raw" == *, || "$raw" == *,,* ]]; then
    echo "Invalid --advertise-tags value: '$raw' (expected comma-separated Tailscale tags, e.g. 'tag:exit-node')." >&2
    exit 1
  fi

  read -r -a parts <<< "$raw"
  for item in "${parts[@]}"; do
    if [[ ! "$item" =~ ^(tag:)?[a-z0-9][a-z0-9-]*$ ]]; then
      echo "Invalid --advertise-tags value: '$raw' (each tag must match '[tag:]<lowercase-alnum-hyphen>', e.g. 'tag:exit-node')." >&2
      exit 1
    fi
    normalized="tag:${item#tag:}"
    if [[ -n "$result" ]]; then
      result="${result},${normalized}"
    else
      result="$normalized"
    fi
  done

  printf '%s' "$result"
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
      --machine-type=*)
        CUSTOM_MACHINE_TYPE="${1#--machine-type=}"
        ;;
      --machine-type)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --machine-type" >&2
          usage >&2
          exit 1
        fi
        CUSTOM_MACHINE_TYPE="$2"
        shift
        ;;
      --disk-type=*)
        CUSTOM_DISK_TYPE="${1#--disk-type=}"
        ;;
      --disk-type)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --disk-type" >&2
          usage >&2
          exit 1
        fi
        CUSTOM_DISK_TYPE="$2"
        shift
        ;;
      --advertise-tags=*)
        CUSTOM_TS_TAGS="${1#--advertise-tags=}"
        HAS_CUSTOM_TS_TAGS=1
        ;;
      --advertise-tags)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --advertise-tags" >&2
          usage >&2
          exit 1
        fi
        CUSTOM_TS_TAGS="$2"
        HAS_CUSTOM_TS_TAGS=1
        shift
        ;;
      --tailscale-hostname=*)
        CUSTOM_TS_HOSTNAME="${1#--tailscale-hostname=}"
        ;;
      --tailscale-hostname)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --tailscale-hostname" >&2
          usage >&2
          exit 1
        fi
        CUSTOM_TS_HOSTNAME="$2"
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
    echo "Missing exit-node target (pass a profile like us-west1|mumbai|delhi|bangkok|singapore|tokyo|london or --zone=<gcp-zone>)." >&2
    usage >&2
    exit 1
  fi

  if [[ -n "$CUSTOM_ZONE" ]]; then
    if [[ ! "$CUSTOM_ZONE" =~ ^[a-z]+-[a-z0-9-]+-[a-z]$ ]]; then
      echo "Invalid GCP zone: $CUSTOM_ZONE (expected format like asia-northeast1-a)." >&2
      exit 1
    fi
    ZONE="$CUSTOM_ZONE"
    REGION="${CUSTOM_ZONE%-*}"
    INSTANCE_NAME="gc-exit-$(region_to_slug "$REGION")"
    IS_ALWAYS_FREE_US=0
  else
    case "$PROFILE" in
      us-west1|us)
        ZONE="us-west1-b"
        REGION="us-west1"
        INSTANCE_NAME="gc-exit-us-west1"
        IS_ALWAYS_FREE_US=1
        ;;
      mumbai|asia-south1)
        ZONE="asia-south1-b"
        REGION="asia-south1"
        INSTANCE_NAME="gc-exit-mumbai"
        ;;
      delhi|asia-south2)
        ZONE="asia-south2-a"
        REGION="asia-south2"
        INSTANCE_NAME="gc-exit-delhi"
        ;;
      singapore|sg|asia-southeast1)
        ZONE="asia-southeast1-b"
        REGION="asia-southeast1"
        INSTANCE_NAME="gc-exit-singapore"
        ;;
      bangkok|bkk|asia-southeast3)
        ZONE="asia-southeast3-a"
        REGION="asia-southeast3"
        INSTANCE_NAME="gc-exit-bangkok"
        ;;
      tokyo|asia-northeast1)
        ZONE="asia-northeast1-a"
        REGION="asia-northeast1"
        INSTANCE_NAME="gc-exit-tokyo"
        ;;
      london|europe-west2)
        ZONE="europe-west2-a"
        REGION="europe-west2"
        INSTANCE_NAME="gc-exit-london"
        ;;
      frankfurt|europe-west3)
        ZONE="europe-west3-a"
        REGION="europe-west3"
        INSTANCE_NAME="gc-exit-frankfurt"
        ;;
      sydney|australia-southeast1)
        ZONE="australia-southeast1-a"
        REGION="australia-southeast1"
        INSTANCE_NAME="gc-exit-sydney"
        ;;
      *)
        echo "Unknown exit-node profile: $PROFILE (use a built-in profile or pass --zone=<gcp-zone>)." >&2
        usage >&2
        exit 1
        ;;
    esac
  fi

  apply_region_overrides "$REGION"

  if [[ -n "$CUSTOM_MACHINE_TYPE" ]]; then
    validate_gcp_token "--machine-type" "$CUSTOM_MACHINE_TYPE"
    if [[ "$IS_ALWAYS_FREE_US" -eq 1 && "$CUSTOM_MACHINE_TYPE" != "e2-micro" ]]; then
      echo "--machine-type=$CUSTOM_MACHINE_TYPE is not allowed for us-west1 (gc-exit-us-west1 must use e2-micro to qualify for Always Free)." >&2
      exit 1
    fi
    MACHINE_TYPE="$CUSTOM_MACHINE_TYPE"
  fi

  if [[ -n "$CUSTOM_DISK_TYPE" ]]; then
    validate_gcp_token "--disk-type" "$CUSTOM_DISK_TYPE"
    if [[ "$IS_ALWAYS_FREE_US" -eq 1 && "$CUSTOM_DISK_TYPE" != "pd-standard" ]]; then
      echo "--disk-type=$CUSTOM_DISK_TYPE is not allowed for us-west1 (gc-exit-us-west1 must use pd-standard to qualify for Always Free)." >&2
      exit 1
    fi
    BOOT_DISK_TYPE="$CUSTOM_DISK_TYPE"
  fi

  if [[ "$IS_ALWAYS_FREE_US" -eq 1 && "$USE_SPOT" -eq 1 ]]; then
    echo "--spot is not allowed for us-west1 (gc-exit-us-west1 must use STANDARD provisioning to qualify for Always Free)." >&2
    exit 1
  fi

  if [[ -n "$CUSTOM_NAME" ]]; then
    INSTANCE_NAME="$(normalize_name_slug "$CUSTOM_NAME")"
  fi

  if [[ "$USE_SPOT" -eq 1 ]]; then
    PROVISIONING_MODEL="SPOT"
  else
    PROVISIONING_MODEL="STANDARD"
  fi

  if [[ -n "$CUSTOM_TS_TAGS" ]]; then
    normalize_ts_tags "$CUSTOM_TS_TAGS" >/dev/null
  fi

  if [[ -n "$CUSTOM_TS_HOSTNAME" ]]; then
    validate_ts_hostname "$CUSTOM_TS_HOSTNAME"
  fi
}

load_config() {
  local has_env_infra=0 env_infra=""
  local has_env_gsky_tags=0 env_gsky_tags=""
  local has_env_op_ref=0 env_op_ref=""
  if [[ -n "${GSKY_INFRA_PROJECT+x}" ]]; then
    has_env_infra=1
    env_infra="$GSKY_INFRA_PROJECT"
  fi
  if [[ -n "${GSKY_TAILSCALE_TAGS+x}" ]]; then
    has_env_gsky_tags=1
    env_gsky_tags="$GSKY_TAILSCALE_TAGS"
  fi
  if [[ -n "${GSKY_TS_AUTHKEY_OP_REF+x}" ]]; then
    has_env_op_ref=1
    env_op_ref="$GSKY_TS_AUTHKEY_OP_REF"
  fi

  if [[ -f "$CONFIG_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
  fi

  [[ "$has_env_infra" -eq 1 ]] && GSKY_INFRA_PROJECT="$env_infra"
  [[ "$has_env_gsky_tags" -eq 1 ]] && GSKY_TAILSCALE_TAGS="$env_gsky_tags"
  [[ "$has_env_op_ref" -eq 1 ]] && GSKY_TS_AUTHKEY_OP_REF="$env_op_ref"

  if [[ -z "${GSKY_INFRA_PROJECT:-}" ]]; then
    echo "GSKY_INFRA_PROJECT is not set. Run 'gsky init' or export GSKY_INFRA_PROJECT." >&2
    exit 1
  fi
}

resolve_tailscale_options() {
  local raw_ts_tags=""
  if [[ "$HAS_CUSTOM_TS_TAGS" -eq 1 ]]; then
    raw_ts_tags="$CUSTOM_TS_TAGS"
  elif [[ -n "${TS_TAGS+x}" ]]; then
    raw_ts_tags="$TS_TAGS"
  elif [[ -n "${GSKY_TAILSCALE_TAGS:-}" ]]; then
    raw_ts_tags="$GSKY_TAILSCALE_TAGS"
  fi

  if [[ -n "$raw_ts_tags" ]]; then
    TAILSCALE_TAGS="$(normalize_ts_tags "$raw_ts_tags")"
  else
    TAILSCALE_TAGS=""
  fi

  local raw_ts_hostname="${CUSTOM_TS_HOSTNAME:-${TS_HOSTNAME:-}}"
  if [[ -n "$raw_ts_hostname" ]]; then
    validate_ts_hostname "$raw_ts_hostname"
    TAILSCALE_HOSTNAME="$raw_ts_hostname"
  else
    TAILSCALE_HOSTNAME=""
  fi

  if [[ -z "${TS_AUTHKEY:-}" && -n "${GSKY_TS_AUTHKEY_OP_REF:-}" ]]; then
    if [[ "$GSKY_TS_AUTHKEY_OP_REF" != op://* ]]; then
      echo "Invalid GSKY_TS_AUTHKEY_OP_REF: '$GSKY_TS_AUTHKEY_OP_REF' (must start with 'op://', e.g. 'op://Personal/Tailscale/credential')." >&2
      exit 1
    fi
    if ! command -v op >/dev/null 2>&1; then
      echo "GSKY_TS_AUTHKEY_OP_REF is set, but 1Password CLI ('op') is not installed." >&2
      exit 1
    fi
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
  local existing_status=""

  if existing_status="$(gcloud compute instances describe "$INSTANCE_NAME" \
    --project="$project" \
    --zone="$ZONE" \
    --format="value(status)" \
    --quiet 2>/dev/null)"; then
    INSTANCE_EXISTED=1
    existing_status="${existing_status:-RUNNING}"
    case "$existing_status" in
      TERMINATED|STOPPED|SUSPENDED)
        echo "Instance '$INSTANCE_NAME' already exists in $project ($ZONE) with status $existing_status; starting it..."
        gcloud compute instances start "$INSTANCE_NAME" \
          --project="$project" \
          --zone="$ZONE" \
          --quiet
        INSTANCE_STARTED=1
        ;;
      *)
        echo "Instance '$INSTANCE_NAME' already exists in $project ($ZONE) (status: $existing_status); skipping creation."
        ;;
    esac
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

  echo "Creating $tier_desc VM '$INSTANCE_NAME' ($MACHINE_TYPE, $BOOT_DISK_SIZE $BOOT_DISK_TYPE) in $project ($ZONE)..."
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

print_cost_reminder() {
  if [[ "$ON_DEMAND" -ne 1 ]]; then
    return 0
  fi

  if [[ "$MACHINE_TYPE" != "e2-micro" ]]; then
    cat <<EOF

Cost note — $INSTANCE_NAME uses $MACHINE_TYPE ($BOOT_DISK_TYPE), which costs more than e2-micro.
Prefer --spot and delete when finished to avoid idle disk and compute charges:
  gsky exit-node delete $INSTANCE_NAME
  gsky exit-node stop $INSTANCE_NAME
EOF
  else
    cat <<EOF

Cost reminder — $INSTANCE_NAME is an on-demand regional node; stop or delete it when done:
  gsky exit-node stop $INSTANCE_NAME
  gsky exit-node delete $INSTANCE_NAME
EOF
  fi
}

print_manual_enrollment() {
  local project="$1"
  local ts_up_cmd="sudo tailscale up --advertise-exit-node"
  if [[ -n "$TAILSCALE_HOSTNAME" ]]; then
    ts_up_cmd="$ts_up_cmd --hostname=$TAILSCALE_HOSTNAME"
  fi
  if [[ -n "$TAILSCALE_TAGS" ]]; then
    ts_up_cmd="$ts_up_cmd --advertise-tags=$TAILSCALE_TAGS"
  fi
  cat <<EOF

Next step — enroll $INSTANCE_NAME via one-time interactive browser login over IAP SSH:
  gcloud compute ssh $INSTANCE_NAME --project=$project --zone=$ZONE --tunnel-through-iap --command="$ts_up_cmd"

Wait ~30-60 seconds after initial creation for the startup script to finish installing Tailscale.
Then approve the exit node in the Tailscale Admin Console:
  https://login.tailscale.com/admin/machines
EOF
  print_cost_reminder
}

enroll_with_authkey() {
  local project="$1"
  local attempts="${GSKY_SSH_RETRY_ATTEMPTS:-10}"
  local delay="${GSKY_SSH_RETRY_DELAY:-5}"
  SSH_ERR_FILE="$(mktemp "${TMPDIR:-/tmp}/gsky-ssh-err.XXXXXX")"
  local ssh_err="$SSH_ERR_FILE"
  local ts_up_flags="--advertise-exit-node"
  if [[ -n "$TAILSCALE_HOSTNAME" ]]; then
    ts_up_flags="$ts_up_flags --hostname=$TAILSCALE_HOSTNAME"
  fi
  if [[ -n "$TAILSCALE_TAGS" ]]; then
    ts_up_flags="$ts_up_flags --advertise-tags=$TAILSCALE_TAGS"
  fi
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
  if ! command -v tailscale >/dev/null 2>&1; then
    startup_state="$(systemctl is-active google-startup-scripts.service 2>/dev/null || true)"
    if [ "$startup_state" != "activating" ] && ! systemctl is-active --quiet google-startup-scripts.service; then
      started_ts="$(systemctl show -p ExecMainStartTimestampMonotonic --value google-startup-scripts.service 2>/dev/null || echo 0)"
      if [ "$startup_state" = "failed" ] || [ "${started_ts:-0}" != "0" ]; then
        echo "Startup script finished (state: ${startup_state:-unknown}) without installing tailscale. Last 10 journal lines:" >&2
        sudo journalctl -u google-startup-scripts.service --no-pager -n 10 >&2 || true
        exit 42
      fi
    fi
  fi
  i=$((i + 1))
  sleep 2
done
if ! command -v tailscale >/dev/null 2>&1; then
  echo "Timed out waiting for tailscale installation. Last 10 journal lines:" >&2
  sudo journalctl -u google-startup-scripts.service --no-pager -n 10 >&2 || true
  exit 42
fi
EOF
)"
  remote_cmd="${remote_cmd}"$'\n'"sudo tailscale up ${ts_up_flags} --auth-key=\"file:\$key_file\""

  echo "TS_AUTHKEY detected in environment; enrolling $INSTANCE_NAME over IAP SSH..."
  local attempt=1
  local ssh_rc=0
  while [[ "$attempt" -le "$attempts" ]]; do
    ssh_rc=0
    printf '%s\n' "$TS_AUTHKEY" | gcloud compute ssh "$INSTANCE_NAME" \
      --project="$project" \
      --zone="$ZONE" \
      --tunnel-through-iap \
      --quiet \
      --command="$remote_cmd" 2>"$ssh_err" || ssh_rc=$?

    if [[ "$ssh_rc" -eq 0 ]]; then
      rm -f "$ssh_err"
      echo ""
      echo "Automated Tailscale enrollment succeeded for $INSTANCE_NAME."
      echo "Approve the exit node in the Tailscale Admin Console (unless auto-approved by ACL/tag):"
      echo "  https://login.tailscale.com/admin/machines"
      print_cost_reminder
      return 0
    fi

    if [[ "$ssh_rc" -eq 42 ]]; then
      echo "Startup script on $INSTANCE_NAME failed to install Tailscale; aborting enrollment." >&2
      [[ -s "$ssh_err" ]] && cat "$ssh_err" >&2
      rm -f "$ssh_err"
      print_manual_enrollment "$project" >&2
      return 1
    fi

    if [[ "$attempt" -lt "$attempts" ]]; then
      echo "Waiting for $INSTANCE_NAME to finish booting SSH (attempt $attempt/$attempts)..."
      sleep "$delay"
    fi
    attempt=$((attempt + 1))
  done

  echo "Automatic enrollment failed after $attempts attempts." >&2
  [[ -s "$ssh_err" ]] && cat "$ssh_err" >&2
  rm -f "$ssh_err"
  print_manual_enrollment "$project" >&2
  return 1
}

enroll_with_op_ref() {
  local project="$1"
  local op_err_file
  op_err_file="$(mktemp "${TMPDIR:-/tmp}/gsky-op-err.XXXXXX")"
  echo "Reading Tailscale auth key from 1Password ($GSKY_TS_AUTHKEY_OP_REF)..."
  local resolved_key=""
  local op_rc=0
  resolved_key="$(op read "$GSKY_TS_AUTHKEY_OP_REF" 2>"$op_err_file")" || op_rc=$?
  if [[ "$op_rc" -ne 0 || -z "$resolved_key" ]]; then
    echo "Failed to read Tailscale auth key from 1Password ($GSKY_TS_AUTHKEY_OP_REF)." >&2
    [[ -s "$op_err_file" ]] && cat "$op_err_file" >&2
    rm -f "$op_err_file"
    print_manual_enrollment "$project" >&2
    return 1
  fi
  rm -f "$op_err_file"

  local rc=0
  TS_AUTHKEY="$resolved_key" enroll_with_authkey "$project" || rc=$?
  unset resolved_key
  return "$rc"
}

check_existing_tailscale_registered() {
  local project="$1"
  local attempts="${GSKY_SSH_CHECK_ATTEMPTS:-2}"
  if [[ "$INSTANCE_STARTED" -eq 1 ]]; then
    attempts="${GSKY_SSH_RETRY_ATTEMPTS:-10}"
  fi
  local delay="${GSKY_SSH_RETRY_DELAY:-5}"
  SSH_ERR_FILE="$(mktemp "${TMPDIR:-/tmp}/gsky-ssh-err.XXXXXX")"
  local ssh_err="$SSH_ERR_FILE"
  local check_cmd
  check_cmd="$(cat <<'EOF'
set -eu
if ! command -v tailscale >/dev/null 2>&1 || ! systemctl is-active --quiet tailscaled; then
  exit 10
fi
status_json="$(sudo tailscale status --peers=false --json 2>/dev/null || true)"
if printf '%s' "$status_json" | grep -q '"BackendState"[[:space:]]*:[[:space:]]*"Running"' \
  && printf '%s' "$status_json" | grep -q '"ExitNodeOption"[[:space:]]*:[[:space:]]*true'; then
  exit 0
fi
exit 10
EOF
)"

  local attempt=1
  local ssh_rc=0
  while [[ "$attempt" -le "$attempts" ]]; do
    ssh_rc=0
    gcloud compute ssh "$INSTANCE_NAME" \
      --project="$project" \
      --zone="$ZONE" \
      --tunnel-through-iap \
      --quiet \
      --command="$check_cmd" </dev/null >/dev/null 2>"$ssh_err" || ssh_rc=$?

    if [[ "$ssh_rc" -eq 0 ]]; then
      rm -f "$ssh_err"
      return 0
    fi

    if [[ "$ssh_rc" -eq 10 ]]; then
      rm -f "$ssh_err"
      return 1
    fi

    if [[ "$attempt" -lt "$attempts" ]]; then
      echo "Waiting for $INSTANCE_NAME SSH to check Tailscale status (attempt $attempt/$attempts)..."
      sleep "$delay"
    fi
    attempt=$((attempt + 1))
  done

  echo "Warning: could not verify Tailscale status on $INSTANCE_NAME over IAP SSH; continuing to enrollment." >&2
  rm -f "$ssh_err"
  return 1
}

main() {
  parse_args "$@"
  load_config
  resolve_tailscale_options
  local project="$GSKY_INFRA_PROJECT"

  ensure_compute_api "$project"
  ensure_firewall_rules "$project"
  ensure_instance "$project"

  if [[ "$INSTANCE_EXISTED" -eq 1 ]]; then
    echo "Checking Tailscale registration on existing VM '$INSTANCE_NAME' over IAP SSH..."
    if check_existing_tailscale_registered "$project"; then
      if [[ "$INSTANCE_STARTED" -eq 1 ]]; then
        echo "Started '$INSTANCE_NAME' ($ZONE); it is already registered in Tailscale — nothing more to do."
      else
        echo "Instance '$INSTANCE_NAME' ($ZONE) is already running and registered in Tailscale — nothing more to do."
      fi
      print_cost_reminder
      return 0
    fi
    echo "Instance '$INSTANCE_NAME' is not yet registered as a Tailscale exit node; continuing with enrollment..."
  fi

  if [[ -n "${TS_AUTHKEY:-}" ]]; then
    enroll_with_authkey "$project"
  elif [[ -n "${GSKY_TS_AUTHKEY_OP_REF:-}" ]]; then
    enroll_with_op_ref "$project"
  else
    print_manual_enrollment "$project"
  fi
}

main "$@"
