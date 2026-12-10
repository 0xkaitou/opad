#!/usr/bin/env bash
# Zero-Form Agent Pairing companion for OPad (macOS & Linux).
# Fetches the iPad's ephemeral Ed25519 public key, installs it idempotently into
# ~/.ssh/authorized_keys, auto-detects host/LAN/Tailscale addresses, and sends a
# pairing request for 1-key Enter confirmation on the iPad.
#
# Usage:
#   bash scripts/pair.sh <ipad-ip>:<port> <6-digit-code>
#   curl -fsSL https://raw.githubusercontent.com/0xkaitou/opad/main/scripts/pair.sh | bash -s -- <ipad-ip>:<port> <code >
set -euo pipefail

usage() {
  echo "usage: $0 <ipad-ip>:<port> <6-digit-code> [ssh-port]" >&2
  exit 2
}

[ $# -ge 2 ] || usage
TARGET="$1"
CODE="$2"
SSH_PORT="${3:-${OPAD_PAIR_SSH_PORT:-22}}"

case "$CODE" in
  [0-9][0-9][0-9][0-9][0-9][0-9]) ;;
  *) echo "error: pairing code must be 6 digits" >&2; exit 2 ;;
esac

case "$SSH_PORT" in
  *[!0-9]*|"") echo "error: ssh port must be a number (1-65535)" >&2; exit 2 ;;
esac
if [ "$SSH_PORT" -lt 1 ] || [ "$SSH_PORT" -gt 65535 ]; then
  echo "error: ssh port must be between 1 and 65535" >&2
  exit 2
fi

if ! command -v curl >/dev/null 2>&1; then
  echo "error: curl is required" >&2
  exit 1
fi

# Strip accidental scheme prefix if someone pasted http://...
TARGET="${TARGET#http://}"
TARGET="${TARGET#https://}"
TARGET="${TARGET%/}"

# 1. Fetch OPad's ephemeral Ed25519 public key.
PUBKEY_RAW="$(curl -fsS --connect-timeout 5 --max-time 10 "http://${TARGET}/pubkey?code=${CODE}")" || {
  echo "error: failed to fetch OPad public key from http://${TARGET} (check IP, port, and 6-digit code)" >&2
  exit 1
}
PUBKEY="$(printf '%s' "$PUBKEY_RAW" | tr -d '\r' | head -n 1)"

case "$PUBKEY" in
  "ssh-ed25519 "*) ;;
  *) echo "error: unexpected public key response from OPad" >&2; exit 1 ;;
esac

if [ "$(printf '%s\n' "$PUBKEY_RAW" | grep -c .)" -ne 1 ]; then
  echo "error: public key response must be a single line" >&2
  exit 1
fi

# 2. Install key idempotently into ~/.ssh/authorized_keys with strict permissions.
SSH_DIR="${HOME}/.ssh"
AUTH_KEYS="${SSH_DIR}/authorized_keys"
mkdir -p "$SSH_DIR"
chmod 700 "$SSH_DIR"
touch "$AUTH_KEYS"
chmod 600 "$AUTH_KEYS"

if ! grep -Fqx "$PUBKEY" "$AUTH_KEYS" 2>/dev/null; then
  # Ensure trailing newline before appending if file is non-empty and lacks one.
  if [ -s "$AUTH_KEYS" ] && [ -n "$(tail -c 1 "$AUTH_KEYS" 2>/dev/null || true)" ]; then
    printf '\n' >> "$AUTH_KEYS"
  fi
  printf '%s\n' "$PUBKEY" >> "$AUTH_KEYS"
fi
chmod 600 "$AUTH_KEYS"

# 3. Auto-detect username, short hostname, LAN IPv4, and Tailscale IPv4.
USERNAME="${USER:-$(id -un)}"
SHORT_NAME="$(hostname -s 2>/dev/null || hostname)"
OS_NAME="$(uname -s 2>/dev/null || echo unknown)"

detect_lan_ip() {
  if [ "$OS_NAME" = "Darwin" ]; then
    for iface in en0 en1 en2 en3; do
      ip="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
      if [ -n "$ip" ]; then
        printf '%s' "$ip"
        return 0
      fi
    done
  else
    if command -v hostname >/dev/null 2>&1; then
      for ip in $(hostname -I 2>/dev/null || true); do
        case "$ip" in
          127.*|169.254.*|100.6[4-9].*|100.[7-9][0-9].*|100.1[0-1][0-9].*|100.12[0-7].*|*:*)
            continue
            ;;
          [0-9]*.[0-9]*.[0-9]*.[0-9]*)
            printf '%s' "$ip"
            return 0
            ;;
        esac
      done
    fi
    if command -v ip >/dev/null 2>&1; then
      ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true)"
      if [ -n "$ip" ]; then
        printf '%s' "$ip"
        return 0
      fi
    fi
  fi
  return 0
}

LAN_IP="${OPAD_PAIR_LAN_IP:-$(detect_lan_ip)}"
TAILSCALE_IP="${OPAD_PAIR_TAILSCALE_IP:-}"
if [ -z "$TAILSCALE_IP" ] && command -v tailscale >/dev/null 2>&1; then
  TAILSCALE_IP="$(tailscale ip -4 2>/dev/null | head -n 1 | tr -d '\r\n' || true)"
fi

if [ -n "$LAN_IP" ]; then
  HOST_FALLBACK="$LAN_IP"
elif [ "$OS_NAME" = "Darwin" ]; then
  HOST_FALLBACK="${SHORT_NAME}.local"
else
  HOST_FALLBACK="$SHORT_NAME"
fi

# 4. Check whether SSH appears to be listening locally (never runs sudo!).
ssh_listening() {
  if command -v nc >/dev/null 2>&1; then
    nc -z -w 1 127.0.0.1 "$SSH_PORT" >/dev/null 2>&1 && return 0
  fi
  if (exec 3<>"/dev/tcp/127.0.0.1/${SSH_PORT}") >/dev/null 2>&1; then
    exec 3>&-
    return 0
  fi
  return 1
}

if ! ssh_listening; then
  if [ "$OS_NAME" = "Darwin" ]; then
    echo "Note: SSH (port ${SSH_PORT}) is not listening yet — enable System Settings -> General -> Sharing -> Remote Login."
  else
    echo "Note: SSH (port ${SSH_PORT}) is not listening yet — run: sudo systemctl enable --now sshd"
  fi
fi

# 5. Build JSON payload safely (no external JSON tool required) and POST to /pair.
json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\r\n'
}

ESC_CODE="$(json_escape "$CODE")"
ESC_NAME="$(json_escape "$SHORT_NAME")"
ESC_HOST="$(json_escape "$HOST_FALLBACK")"
ESC_USER="$(json_escape "$USERNAME")"

PAYLOAD="{\"code\":\"${ESC_CODE}\",\"name\":\"${ESC_NAME}\",\"hostname\":\"${ESC_HOST}\",\"username\":\"${ESC_USER}\",\"port\":${SSH_PORT}"
if [ -n "$LAN_IP" ]; then
  PAYLOAD="${PAYLOAD},\"lanIp\":\"$(json_escape "$LAN_IP")\""
fi
if [ -n "$TAILSCALE_IP" ]; then
  PAYLOAD="${PAYLOAD},\"tailscaleIp\":\"$(json_escape "$TAILSCALE_IP")\""
fi
PAYLOAD="${PAYLOAD}}"

curl -fsS --connect-timeout 5 --max-time 10 \
  -X POST \
  -H "Content-Type: application/json" \
  --data "$PAYLOAD" \
  "http://${TARGET}/pair" >/dev/null || {
  echo "error: failed to send pairing request to http://${TARGET}/pair" >&2
  exit 1
}

echo "✓ Sent pairing request to OPad — press Enter on your iPad to confirm!"
