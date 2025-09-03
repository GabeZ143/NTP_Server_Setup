#!/usr/bin/env bash
set -euo pipefail

IFACE="eth0"
ADDRESS_CIDR=""
GATEWAY=""
DNS_PRIMARY="8.8.8.8"
DNS_SECONDARY="1.1.1.1"
FINALIZE=false

usage_net() {
  cat <<USAGE
Usage: sudo $0 --iface <NAME> --address <IP/CIDR> --gateway <IP> [--dns1 IP] [--dns2 IP] [--finalize]

  --iface    Interface name (e.g., eth0). Default: eth0
  --address  Static address in CIDR (e.g., 192.168.99.226/24) [required]
  --gateway  Default gateway IP (e.g., 192.168.99.254) [required]
  --dns1     Primary DNS (default: 8.8.8.8)
  --dns2     Secondary DNS (default: 1.1.1.1)
  --finalize Disable other network managers (dhcpcd, NetworkManager, ifupdown) after verification
  -h, --help Show this help
USAGE
}

err() { echo "[!] $*" >&2; }
log() { echo "[+] $*"; }

# --- Arg parsing ---
while [[ $# -gt 0 ]]; do
  case "$1" in
    --iface) IFACE=${2:-eth0}; shift 2;;
    --address) ADDRESS_CIDR=${2:-}; shift 2;;
    --gateway) GATEWAY=${2:-}; shift 2;;
    --dns1) DNS_PRIMARY=${2:-8.8.8.8}; shift 2;;
    --dns2) DNS_SECONDARY=${2:-1.1.1.1}; shift 2;;
    --finalize) FINALIZE=true; shift;;
    -h|--help) usage_net; exit 0;;
    *) err "Unknown arg: $1"; usage_net; exit 2;;
  esac
done

if [[ -z "$ADDRESS_CIDR" || -z "$GATEWAY" ]]; then
  err "--address and --gateway are required"; usage_net; exit 2
fi

NETWORK_FILE="/etc/systemd/network/10-${IFACE}.network"

# 1) Ensure services installed & running
log "Installing/Enabling systemd-resolved and systemd-networkd..."
sudo apt update
sudo apt install -y systemd-resolved
sudo systemctl enable --now systemd-resolved
sudo systemctl enable --now systemd-networkd

# 2) Point resolv.conf at resolved
log "Pointing /etc/resolv.conf to systemd-resolved..."
sudo ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf

# 3) Write networkd config
log "Writing ${NETWORK_FILE} for ${IFACE}..."
sudo tee "$NETWORK_FILE" >/dev/null <<EOF
[Match]
Name=${IFACE}

[Network]
Address=${ADDRESS_CIDR}
Gateway=${GATEWAY}
DNS=${DNS_PRIMARY}
DNS=${DNS_SECONDARY}
EOF

# 4) Restart networkd
log "Restarting systemd-networkd..."
sudo systemctl restart systemd-networkd

# 5) Verify BEFORE disabling others
log "== networkctl status ${IFACE} =="
networkctl status "$IFACE" || true

echo; log "== DNS status (resolvectl) =="
resolvectl status || true

echo; log "== Test connectivity =="
ping -c 2 8.8.8.8 || true
getent hosts google.com || true

# 6) Optionally disable other managers AFTER verification
if $FINALIZE; then
  echo; log "Disabling other network managers..."
  # Raspberry Pi OS default: dhcpcd
  if systemctl is-enabled --quiet dhcpcd 2>/dev/null || systemctl is-active --quiet dhcpcd 2>/dev/null; then
    sudo systemctl disable --now dhcpcd || true
    log "Disabled dhcpcd"
  fi
  # If NetworkManager present
  if systemctl list-unit-files | grep -q '^NetworkManager\.service'; then
    sudo systemctl disable --now NetworkManager || true
    log "Disabled NetworkManager"
  fi
  # Legacy ifupdown
  if systemctl list-unit-files | grep -q '^networking\.service'; then
    sudo systemctl disable --now networking || true
    log "Disabled ifupdown (networking.service)"
  fi
fi

echo; log "Done. Review output above. If the IP/route/DNS look good, you're set."