#!/usr/bin/env bash
set -euo pipefail

# === Adjust these ===
IFACE="enp2s0"
ADDRESS_CIDR="192.168.99.226/24"
GATEWAY="192.168.99.254"
DNS_PRIMARY="8.8.8.8"
DNS_SECONDARY="1.1.1.1"
FINALIZE_DISABLE_OLD="false"    # set to "true" only after you confirm connectivity

NETWORK_FILE="/etc/systemd/network/10-${IFACE}.network"

# 1) Install resolved (if missing) and start both services first (safe over SSH)
sudo apt update
sudo apt install -y systemd-resolved
sudo systemctl enable --now systemd-resolved
sudo systemctl enable --now systemd-networkd

# 2) Point resolv.conf at resolved (so DNS comes from networkd/resolved)
sudo ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf

# 3) Write networkd config for the interface
sudo tee "${NETWORK_FILE}" >/dev/null <<EOF
[Match]
Name=${IFACE}

[Network]
Address=${ADDRESS_CIDR}
Gateway=${GATEWAY}
DNS=${DNS_PRIMARY}
DNS=${DNS_SECONDARY}
EOF

# 4) (Re)start networkd to pick up the file
sudo systemctl restart systemd-networkd

# 5) Verify BEFORE we disable anything else
echo "== networkctl status ${IFACE} =="
networkctl status "${IFACE}" || true

echo
echo "== DNS status (resolvectl) =="
resolvectl status || true

echo
echo "== Test connectivity =="
ping -c 2 8.8.8.8 || true
getent hosts google.com || true

# 6) Optionally disable other managers AFTER verification
if [ "${FINALIZE_DISABLE_OLD}" = "true" ]; then
  echo "Disabling old managers..."
  sudo systemctl disable --now NetworkManager || true
  sudo systemctl disable --now networking || true   # ifupdown
fi

echo
echo "Done. If everything looks good above, you can rerun this script with FINALIZE_DISABLE_OLD=true or disable old managers manually."
