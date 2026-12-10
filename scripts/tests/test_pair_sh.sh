#!/usr/bin/env bash
# Loopback test for scripts/pair.sh: verifies GET /pubkey?code=, idempotent ~/.ssh/authorized_keys
# (0700 / 0600 perms), POST /pair JSON payload, and wrong-code 403 rejection.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
SCRIPT="$REPO/scripts/pair.sh"

TMP_DIR="$(mktemp -d)"
SERVER_PID=""
cleanup() {
  if [ -n "$SERVER_PID" ]; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

CODE="482913"
PUBKEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMockTestKeyForOPadLoopbackVerification opad"
PORT_FILE="$TMP_DIR/port"
POST_FILE="$TMP_DIR/post.json"

python3 - "$CODE" "$PUBKEY" "$PORT_FILE" "$POST_FILE" <<'PY' &
import http.server, json, sys, urllib.parse

code, pubkey, port_file, post_file = sys.argv[1:5]

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass
    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        qs = urllib.parse.parse_qs(parsed.query)
        if parsed.path == "/pubkey":
            if qs.get("code", [""])[0] == code:
                body = (pubkey + "\n").encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            else:
                body = b'{"ok":false,"error":"invalid pairing code"}'
                self.send_response(403)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            return
        self.send_response(404)
        self.end_headers()

    def do_POST(self):
        if self.path == "/pair":
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length)
            data = json.loads(raw.decode("utf-8"))
            if data.get("code") != code:
                body = b'{"ok":false,"error":"invalid pairing code"}'
                self.send_response(403)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            with open(post_file, "wb") as f:
                f.write(raw)
            body = b'{"ok":true,"status":"confirm_on_ipad"}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.send_response(404)
        self.end_headers()

server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
PY
SERVER_PID=$!

for _ in $(seq 1 50); do
  [ -s "$PORT_FILE" ] && break
  sleep 0.05
done
PORT="$(cat "$PORT_FILE")"
[ -n "$PORT" ] || { echo "FAIL: loopback server did not start" >&2; exit 1; }

TEST_HOME="$TMP_DIR/home"
mkdir -p "$TEST_HOME"

# 1. Valid pairing run
OUT1="$(HOME="$TEST_HOME" OPAD_PAIR_LAN_IP="192.168.1.44" OPAD_PAIR_TAILSCALE_IP="100.88.12.34" bash "$SCRIPT" "127.0.0.1:${PORT}" "$CODE")"
echo "$OUT1" | grep -Fq "✓ Sent pairing request to OPad — press Enter on your iPad to confirm!"

AUTH="$TEST_HOME/.ssh/authorized_keys"
[ -f "$AUTH" ] || { echo "FAIL: authorized_keys not created" >&2; exit 1; }
grep -Fqx "$PUBKEY" "$AUTH"

# Check 0700 on ~/.ssh and 0600 on ~/.ssh/authorized_keys (works on macOS stat -f and Linux stat -c)
get_mode() {
  stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1"
}
[ "$(get_mode "$TEST_HOME/.ssh")" = "700" ] || { echo "FAIL: ~/.ssh mode is $(get_mode "$TEST_HOME/.ssh"), expected 700" >&2; exit 1; }
[ "$(get_mode "$AUTH")" = "600" ] || { echo "FAIL: authorized_keys mode is $(get_mode "$AUTH"), expected 600" >&2; exit 1; }

# Verify posted JSON payload
python3 - "$POST_FILE" "$CODE" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["code"] == sys.argv[2], data
assert isinstance(data["name"], str) and data["name"], data
assert isinstance(data["username"], str) and data["username"], data
assert data["lanIp"] == "192.168.1.44", data
assert data["tailscaleIp"] == "100.88.12.34", data
assert data["port"] == 22, data
PY

# 2. Idempotency: running a second time must NOT duplicate authorized_keys
HOME="$TEST_HOME" OPAD_PAIR_LAN_IP="192.168.1.44" OPAD_PAIR_TAILSCALE_IP="100.88.12.34" bash "$SCRIPT" "127.0.0.1:${PORT}" "$CODE" >/dev/null
LINES="$(wc -l < "$AUTH" | tr -d ' ')"
[ "$LINES" = "1" ] || { echo "FAIL: expected 1 line in authorized_keys after idempotent rerun, got $LINES" >&2; exit 1; }

# 3. Wrong code must fail non-zero and not write authorized_keys
BAD_HOME="$TMP_DIR/bad-home"
mkdir -p "$BAD_HOME"
if HOME="$BAD_HOME" bash "$SCRIPT" "127.0.0.1:${PORT}" "000000" >/dev/null 2>&1; then
  echo "FAIL: wrong pairing code should have failed" >&2
  exit 1
fi
[ ! -f "$BAD_HOME/.ssh/authorized_keys" ] || { echo "FAIL: wrong code should not create authorized_keys" >&2; exit 1; }

echo "PASS: scripts/tests/test_pair_sh.sh (fetch, 0700/0600 perms, idempotency, JSON POST, 403 rejection)"
