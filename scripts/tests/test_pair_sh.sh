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

# 4. --local mode sends hostname=127.0.0.1, name="Local Linux", port=2222 (default) & strips NAT IPs
LOCAL_HOME="$TMP_DIR/local-home"
mkdir -p "$LOCAL_HOME"
HOME="$LOCAL_HOME" OPAD_PAIR_LAN_IP="10.0.2.15" OPAD_PAIR_TAILSCALE_IP="" bash "$SCRIPT" --local "127.0.0.1:${PORT}" "$CODE" >/dev/null
python3 - "$POST_FILE" "$CODE" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["code"] == sys.argv[2], data
assert data["name"] == "Local Linux", data
assert data["hostname"] == "127.0.0.1", data
assert data["port"] == 2222, data
assert "lanIp" not in data, data
assert "tailscaleIp" not in data, data
PY

# 5. --local 8022 (Andarium/Termux custom port)
HOME="$LOCAL_HOME" bash "$SCRIPT" --local 8022 "127.0.0.1:${PORT}" "$CODE" >/dev/null
python3 - "$POST_FILE" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["hostname"] == "127.0.0.1", data
assert data["port"] == 8022, data
assert data["name"] == "Local Linux", data
PY

# 6. Auto-detect SLiRP 10.0.2.15 guest NAT IP without passing --local
HOME="$LOCAL_HOME" OPAD_PAIR_LAN_IP="10.0.2.15" OPAD_PAIR_TAILSCALE_IP="" bash "$SCRIPT" "127.0.0.1:${PORT}" "$CODE" >/dev/null
python3 - "$POST_FILE" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["hostname"] == "127.0.0.1", data
assert data["port"] == 2222, data
assert data["name"] == "Local Linux", data
assert "lanIp" not in data, data
PY

# 7. --with-clipboard installs opad-clip, creates 0600 token silently, and posts clipboard payload without echoing token
CLIP_HOME="$TMP_DIR/clip-home"
mkdir -p "$CLIP_HOME"
OUT_CLIP="$(HOME="$CLIP_HOME" OPAD_PAIR_LAN_IP="192.168.1.44" OPAD_PAIR_TAILSCALE_IP="100.88.12.34" OPAD_PAIR_CLIP_NO_DAEMON=1 bash "$SCRIPT" --with-clipboard "127.0.0.1:${PORT}" "$CODE" 2>&1)"
echo "$OUT_CLIP" | grep -Fq "✓ Sent pairing request (+ Universal Clipboard) to OPad — press Enter on your iPad to confirm!"
TOK_FILE="$CLIP_HOME/.config/opad-clip/token"
[ -s "$TOK_FILE" ] || { echo "FAIL: opad-clip token file not created" >&2; exit 1; }
[ "$(get_mode "$TOK_FILE")" = "600" ] || { echo "FAIL: token file mode is $(get_mode "$TOK_FILE"), expected 600" >&2; exit 1; }
[ -x "$CLIP_HOME/.local/bin/opad-clip" ] || { echo "FAIL: ~/.local/bin/opad-clip not installed" >&2; exit 1; }
TOK_VAL="$(tr -d '\r\n' < "$TOK_FILE")"
if printf '%s' "$OUT_CLIP" | grep -Fq -- "$TOK_VAL"; then
  echo "FAIL: bearer token leaked into pair.sh output!" >&2
  exit 1
fi
python3 - "$POST_FILE" "$TOK_VAL" <<'INNER_PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
clip = data.get("clipboard")
assert isinstance(clip, dict), data
assert clip["url"] == "http://192.168.1.44:8480", clip
assert clip["token"] == sys.argv[2], "token mismatch"
INNER_PY

# 8. --no-clipboard omits clipboard object cleanly
HOME="$CLIP_HOME" OPAD_PAIR_LAN_IP="192.168.1.44" OPAD_PAIR_CLIP_NO_DAEMON=1 bash "$SCRIPT" --with-clipboard --no-clipboard "127.0.0.1:${PORT}" "$CODE" >/dev/null
python3 - "$POST_FILE" <<'INNER_PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert "clipboard" not in data, data
INNER_PY

echo "PASS: scripts/tests/test_pair_sh.sh (fetch, 0700/0600 perms, idempotency, JSON POST, 403 rejection, --local, SLiRP auto-detect, --with-clipboard, --no-clipboard)"
