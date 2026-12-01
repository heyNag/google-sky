#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STARTUP_SCRIPT="$SCRIPT_DIR/startup.sh"
CONFIG_DIR="${GSKY_CONFIG_DIR:-$HOME/.config/gsky}"
CONFIG_FILE="$CONFIG_DIR/config.env"

INSTANCE_NAME="gc-exit-us-west1"
ZONE="us-west1-b"
MACHINE_TYPE="e2-micro"
PROVISIONING_MODEL="STANDARD"
BOOT_DISK_TYPE="pd-standard"
BOOT_DISK_SIZE="30GB"
IMAGE_FAMILY="debian-12"
IMAGE_PROJECT="debian-cloud"
NETWORK_TIER="STANDARD"
NETWORK="default"
NETWORK_TAG="tailscale-exit"
LABEL="service=tailscale"
IAP_SOURCE_RANGE="35.235.240.0/20"

usage() {
  cat <<'EOF'
Provision the Always Free US Tailscale exit node (gc-exit-us-west1) in GSKY_INFRA_PROJECT.

Usage:
  ./infra/tailscale/provision-us-west1.sh

Configuration:
  Reads GSKY_INFRA_PROJECT from the environment or ~/.config/gsky/config.env
  (override config directory with GSKY_CONFIG_DIR).

Enrollment:
  Default: interactive one-time browser login over IAP SSH (no auth key required).
  Optional: set TS_AUTHKEY in the environment at creation time to enroll automatically
            over IAP SSH without persisting the key in git, config, or VM metadata.
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

if [[ $# -gt 0 ]]; then
  echo "Unexpected argument: $1" >&2
  usage >&2
  exit 1
fi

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

  echo "Creating Always Free VM '$INSTANCE_NAME' in $project ($ZONE)..."
  gcloud compute instances create "$INSTANCE_NAME" \
    --project="$project" \
    --zone="$ZONE" \
    --machine-type="$MACHINE_TYPE" \
    --provisioning-model="$PROVISIONING_MODEL" \
    --boot-disk-type="$BOOT_DISK_TYPE" \
    --boot-disk-size="$BOOT_DISK_SIZE" \
    --image-family="$IMAGE_FAMILY" \
    --image-project="$IMAGE_PROJECT" \
    --network="$NETWORK" \
    --network-tier="$NETWORK_TIER" \
    --can-ip-forward \
    --tags="$NETWORK_TAG" \
    --labels="$LABEL" \
    --no-service-account \
    --no-scopes \
    --metadata-from-file="startup-script=$STARTUP_SCRIPT" \
    --quiet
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

main
