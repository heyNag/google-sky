#!/usr/bin/env bash
set -euo pipefail

# Enable IPv4 and IPv6 forwarding persistently for Tailscale exit node routing.
cat <<'EOF' > /etc/sysctl.d/99-tailscale.conf
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
EOF
sysctl -p /etc/sysctl.d/99-tailscale.conf

# Install Tailscale idempotently.
if ! command -v tailscale >/dev/null 2>&1; then
  if ! command -v curl >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq curl ca-certificates
  fi
  curl -4 -fsSL --connect-timeout 15 --retry 5 --retry-delay 3 --retry-all-errors https://tailscale.com/install.sh | sh
fi

systemctl enable --now tailscaled

# Ensure ethtool is installed on first boot (best-effort; never fail tailscaled startup).
if ! command -v ethtool >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ethtool >/dev/null 2>&1 || true
fi

# Apply Tailscale's recommended UDP GRO forwarding optimization when available.
if command -v ethtool >/dev/null 2>&1 && command -v ip >/dev/null 2>&1; then
  netdev="$(ip -o route get 8.8.8.8 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit }}')"
  if [[ -n "${netdev:-}" ]]; then
    ethtool -K "$netdev" rx-udp-gro-forwarding on rx-gro-list off >/dev/null 2>&1 || true
  fi
fi
