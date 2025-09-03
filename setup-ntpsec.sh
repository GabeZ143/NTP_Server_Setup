#!/usr/bin/env bash
set -euo pipefail

# === Adjust these ===
SUBNET_IP="10.168.99.0"
SUBNET_MASK="255.255.255.0"        # for the restrict line
ENABLE_LOCAL_CLOCK="true"          # "true" to keep your current fallback; "false" to omit it
SERVICE="ntpsec"                   # Debian 12+ uses ntpsec

# --- Install ---
sudo apt update
sudo apt install -y ntpsec

# --- Backup config once ---
if [ -f /etc/ntpsec/ntp.conf ] && [ ! -f /etc/ntpsec/ntp.conf.bak ]; then
  sudo cp /etc/ntpsec/ntp.conf /etc/ntpsec/ntp.conf.bak
fi

# --- Ensure required lines exist (append if missing) ---
# restrict (allow LAN clients)
if ! grep -Eq "^\s*restrict\s+${SUBNET_IP}\s+mask\s+${SUBNET_MASK}\b" /etc/ntpsec/ntp.conf; then
  echo "Adding LAN restrict rule..."
  sudo tee -a /etc/ntpsec/ntp.conf >/dev/null <<EOF

# Allow clients from subnet
restrict ${SUBNET_IP} mask ${SUBNET_MASK} nomodify notrap
EOF
fi

# Local clock fallback (optional)
if [ "$ENABLE_LOCAL_CLOCK" = "true" ] && ! grep -q "127\.127\.1\.0" /etc/ntpsec/ntp.conf; then
  echo "Adding local clock fallback..."
  sudo tee -a /etc/ntpsec/ntp.conf >/dev/null <<'EOF'

# Local clock fallback (only used if real upstreams are unavailable)
server 127.127.1.0
fudge  127.127.1.0 stratum 10
EOF
fi

# --- Restart + enable ---
sudo systemctl restart "${SERVICE}"
sudo systemctl enable "${SERVICE}"

# --- Quick firewall tip (does nothing if ufw not present) ---
if command -v ufw >/dev/null 2>&1; then
  echo "Opening UDP/123 on UFW (LAN-wide). Adjust as needed."
  sudo ufw allow 123/udp || true
fi

# --- Health checks ---
echo "== ntpq peers (look for a leading '*') =="
ntpq -p || true

echo
echo "== System variables (look for 'clock_sync' and sensible stratum) =="
ntpq -c rl | sed -E 's/, /\n/g' || true

echo
echo "== Listening sockets on UDP/123 =="
sudo ss -ulpn | awk '/:123 / {print}' || true

# --- Wait briefly for sync (non-fatal timeout) ---
echo
echo "Waiting up to ~90s for a peer to be selected..."
for i in {1..9}; do
  if ntpq -p | awk 'BEGIN{s=1} /^[*]/{s=0} END{exit s}'; then
    echo "✓ NTP synced (peer selected)."
    break
  fi
  sleep 10
done

echo
echo "Done. If no '*' appeared yet, give it a couple minutes and re-run:  ntpq -p"
