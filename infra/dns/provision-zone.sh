#!/usr/bin/env bash
set -euo pipefail

CONFIG_DIR="${GSKY_CONFIG_DIR:-$HOME/.config/gsky}"
CONFIG_FILE="$CONFIG_DIR/config.env"

DOMAIN=""
ZONE_NAME=""
DESCRIPTION=""
ENABLE_DNSSEC=0

usage() {
  cat <<'EOF'
Provision a single public Cloud DNS managed zone in GSKY_INFRA_PROJECT (service=dns).

Usage:
  ./infra/dns/provision-zone.sh --domain=<example.com> [--zone-name=<name>] [--dnssec] [--description=<text>]

Options:
  --domain=DOMAIN         Custom domain name (e.g. example.com). Falls back to GSKY_DNS_DOMAIN.
  --zone-name=NAME        Cloud DNS managed zone name (defaults to domain with '.' -> '-').
  --dnssec                Enable DNSSEC (--dnssec-state=on) on zone creation.
  --description=TEXT      Zone description (default: "Personal public DNS zone for <domain>").
  -h, --help              Show this help message.

Configuration:
  Reads GSKY_INFRA_PROJECT (and optional GSKY_DNS_DOMAIN) from the environment or
  ~/.config/gsky/config.env (override directory with GSKY_CONFIG_DIR).
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help)
        usage
        exit 0
        ;;
      --domain=*)
        DOMAIN="${1#--domain=}"
        ;;
      --domain)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --domain" >&2
          usage >&2
          exit 1
        fi
        DOMAIN="$2"
        shift
        ;;
      --zone-name=*)
        ZONE_NAME="${1#--zone-name=}"
        ;;
      --zone-name)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --zone-name" >&2
          usage >&2
          exit 1
        fi
        ZONE_NAME="$2"
        shift
        ;;
      --description=*)
        DESCRIPTION="${1#--description=}"
        ;;
      --description)
        if [[ $# -lt 2 ]]; then
          echo "Missing value for --description" >&2
          usage >&2
          exit 1
        fi
        DESCRIPTION="$2"
        shift
        ;;
      --dnssec)
        ENABLE_DNSSEC=1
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
    local env_domain="${GSKY_DNS_DOMAIN:-}"
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
    [[ -n "$env_infra" ]] && GSKY_INFRA_PROJECT="$env_infra"
    [[ -n "$env_domain" ]] && GSKY_DNS_DOMAIN="$env_domain"
  fi
  if [[ -z "${GSKY_INFRA_PROJECT:-}" ]]; then
    echo "GSKY_INFRA_PROJECT is not set. Run 'gsky init' or export GSKY_INFRA_PROJECT." >&2
    exit 1
  fi
  if [[ -z "$DOMAIN" ]]; then
    DOMAIN="${GSKY_DNS_DOMAIN:-}"
  fi
  if [[ -z "$DOMAIN" ]]; then
    echo "Missing domain. Pass --domain=<example.com> or set GSKY_DNS_DOMAIN." >&2
    usage >&2
    exit 1
  fi
}

validate_inputs() {
  # Strip optional trailing dot and normalize to lowercase.
  DOMAIN="${DOMAIN%.}"
  DOMAIN="$(printf '%s' "$DOMAIN" | tr '[:upper:]' '[:lower:]')"

  if [[ ! "$DOMAIN" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$ ]]; then
    echo "Invalid domain name: '$DOMAIN' (expected e.g. example.com)." >&2
    exit 1
  fi

  if [[ -z "$ZONE_NAME" ]]; then
    ZONE_NAME="${DOMAIN//./-}"
  fi

  if [[ ! "$ZONE_NAME" =~ ^[a-z]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
    echo "Invalid Cloud DNS zone name: '$ZONE_NAME' (must start with a letter and use lowercase letters, digits, hyphens)." >&2
    exit 1
  fi

  if [[ -z "$DESCRIPTION" ]]; then
    DESCRIPTION="Personal public DNS zone for $DOMAIN"
  fi
}

ensure_dns_api() {
  local project="$1"
  local enabled
  enabled="$(gcloud services list --enabled \
    --project="$project" \
    --filter="config.name=dns.googleapis.com" \
    --format="value(config.name)" \
    --quiet)"
  if [[ "$enabled" != "dns.googleapis.com" ]]; then
    echo "Enabling dns.googleapis.com on $project..."
    gcloud services enable dns.googleapis.com --project="$project" --quiet
  else
    echo "dns.googleapis.com is already enabled on $project."
  fi
}

ensure_managed_zone() {
  local project="$1"

  if gcloud dns managed-zones describe "$ZONE_NAME" \
    --project="$project" \
    --quiet >/dev/null 2>&1; then
    echo "Managed zone '$ZONE_NAME' already exists in $project; skipping creation."
    return 0
  fi

  echo "Creating public Cloud DNS managed zone '$ZONE_NAME' (${DOMAIN}.) in $project..."
  local create_args=(
    dns managed-zones create "$ZONE_NAME"
    "--project=$project"
    "--dns-name=${DOMAIN}."
    "--visibility=public"
    "--labels=service=dns"
    "--description=$DESCRIPTION"
    --quiet
  )
  if [[ "$ENABLE_DNSSEC" -eq 1 ]]; then
    create_args+=("--dnssec-state=on")
  fi

  gcloud "${create_args[@]}"
}

print_nameservers() {
  local project="$1"
  echo ""
  echo "Authoritative Cloud DNS name servers for '${DOMAIN}.' (point your registrar NS records here):"
  gcloud dns managed-zones describe "$ZONE_NAME" \
    --project="$project" \
    --format='value(nameServers.list(separator="\n"))' \
    --quiet
}

main() {
  parse_args "$@"
  load_config
  validate_inputs

  local project="$GSKY_INFRA_PROJECT"
  ensure_dns_api "$project"
  ensure_managed_zone "$project"
  print_nameservers "$project"
}

main "$@"
