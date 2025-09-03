#!/usr/bin/env bash
set -euo pipefail

SERVICE="ntpsec"
ENABLE_LOCAL_CLOCK=true
UFW_SET=false
SUBNET_CIDR=""

usage() {
  cat <<USAGE
Usage: $0 --subnet <CIDR> [--no-local-clock] [--service ntpsec] [--ufw-set]

  --subnet          Required. Subnet in CIDR form (e.g., 10.168.99.0/24)
  --no-local-clock  Do NOT add 127.127.1.0 fallback (default is to add it)
  --service NAME    Override service name (default: ntpsec)
  --ufw-set      Install UFW if missing and add rule for UDP/123
  -h, --help        Show this help
USAGE
}

err() { echo "[!] $*" >&2; }
log() { echo "[+] $*"; }

cidr_to_netmask() {
  # Input: prefix length (e.g., 24) -> Output: netmask (e.g., 255.255.255.0)
  local pfx=$1
  local mask=0
  for ((i=0;i<32;i++)); do
    mask=$((mask << 1 | (i < pfx ? 1 : 0)))
  done
  printf "%d.%d.%d.%d" \
    $(((mask>>24)&255)) $(((mask>>16)&255)) $(((mask>>8)&255)) $((mask&255))
}

parse_cidr() {
  # Input: CIDR like 10.168.99.0/24
  local cidr=$1
  [[ $cidr =~ ^([0-9]{1,3}(\.[0-9]{1,3}){3})/([0-9]{1,2})$ ]] || return 1
  local ip=${BASH_REMATCH[1]}
  local pfx=${BASH_REMATCH[3]}
  if ((pfx < 0 || pfx > 32)); then return 1; fi
  local mask
  mask=$(cidr_to_netmask "$pfx")
  echo "$ip $mask"
}

# --- Arg parsing ---
while [[ $# -gt 0 ]]; do
  case "$1" in
    --subnet) SUBNET_CIDR=${2:-}; shift 2;;
    --no-local-clock) ENABLE_LOCAL_CLOCK=false; shift;;
    --service) SERVICE=${2:-ntpsec}; shift 2;;
    --ufw-set) UFW_SET=true; shift;;
    -h|--help) usage; exit 0;;
    *) err "Unknown arg: $1"; usage; exit 2;;
  esac
done

if [[ -z "$SUBNET_CIDR" ]]; then
  err "--subnet is required (e.g., --subnet 10.168.99.0/24)"; exit 2
fi

if ! read -r SUBNET_IP SUBNET_MASK < <(parse_cidr "$SUBNET_CIDR"); then
  err "Invalid CIDR: $SUBNET_CIDR"; exit 2
fi

# --- Install ntpsec ---
log "Installing $SERVICE..."
sudo apt update
sudo apt install -y "$SERVICE"

# --- Backup config once ---
if [[ -f /etc/ntpsec/ntp.conf && ! -f /etc/ntpsec/ntp.conf.bak ]]; then
  sudo cp /etc/ntpsec/ntp.conf /etc/ntpsec/ntp.conf.bak
fi

# --- Ensure restrict line exists ---
if ! grep -Eq "^\s*restrict\s+${SUBNET_IP}\s+mask\s+${SUBNET_MASK}\b" /etc/ntpsec/ntp.conf; then
  log "Adding LAN restrict rule for ${SUBNET_IP} mask ${SUBNET_MASK}..."
  sudo tee -a /etc/ntpsec/ntp.conf >/dev/null <<EOF

# Allow clients from subnet
restrict ${SUBNET_IP} mask ${SUBNET_MASK} nomodify notrap
EOF
fi

# --- Optional local clock fallback ---
if $ENABLE_LOCAL_CLOCK && ! grep -q "127\.127\.1\.0" /etc/ntpsec/ntp.conf; then
  log "Adding local clock fallback..."
  sudo tee -a /etc/ntpsec/ntp.conf >/dev/null <<'EOF'

# Local clock fallback
server 127.127.1.0
fudge  127.127.1.0 stratum 10
EOF
fi

# --- Restart + enable ---
log "Restarting and enabling ${SERVICE}..."
sudo systemctl restart "$SERVICE"
sudo systemctl enable "$SERVICE"

# --- Firewall (UFW) ---
if $UFW_SET; then
  if ! command -v ufw >/dev/null 2>&1; then
    log "Installing ufw..."
    sudo apt install -y ufw
  fi
  log "Adding UFW rule: allow UDP/123 from ${SUBNET_CIDR}"
  sudo ufw allow from "$SUBNET_CIDR" to any port 123 proto udp || \
    sudo ufw allow 123/udp || true
  log "Note: run 'sudo ufw enable' if you want to turn the firewall on (careful with SSH)."
fi

# --- Health checks ---
log "ntpq peers:"; ntpq -p || true
echo; log "System variables:"; ntpq -c rl | sed -E 's/, /\n/g' || true
echo; log "Listening sockets on UDP/123:"; sudo ss -ulpn | awk '/:123 /{print}' || true

echo; log "Waiting up to ~90s for a peer to be selected..."
for i in {1..9}; do
  if ntpq -p | awk 'BEGIN{s=1} /^[*]/{s=0} END{exit s}'; then
    echo "✓ NTP synced (peer selected)."
    break
  fi
  sleep 10
done

echo; echo "Done. If no '*' appeared yet, give it a couple minutes and re-run: ntpq -p"
