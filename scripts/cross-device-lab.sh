#!/usr/bin/env bash
# Reusable, on-demand Cross-Device E2E Test Lab for OPad (MIT).
# Spins up completely isolated loopback peers (sandboxed opad-clip + user-space SFTP + WebDAV mount_webdav)
# against OPad in an isolated iOS Simulator, verifies real cross-device sync
# and file transfer byte-for-byte, and tears down 100% of processes, mounts, simulators, and temp files on exit.
#
# NEVER touches the host OS clipboard (pbpaste/pbcopy), ~/.ssh, or real home files.
#
# Usage:
#   scripts/cross-device-lab.sh run [--all | --clipboard | --webdav | --sftp] [--proof-dir DIR]
#   scripts/cross-device-lab.sh peer-start [--state-dir /tmp/opad-e2e-peer] [--clip-port 18480] [--sftp-port 12222]
#   scripts/cross-device-lab.sh peer-stop  [--state-dir /tmp/opad-e2e-peer]

set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CLIP_DAEMON="$REPO_ROOT/tools/opad-clip/opad-clip"

usage() {
  sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
}

pick_free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}

peer_start() {
  local state_dir="/tmp/opad-e2e-peer"
  local clip_port="18480"
  local sftp_port="12222"
  while [ $# -gt 0 ]; do
    case "$1" in
      --state-dir) state_dir="$2"; shift 2 ;;
      --clip-port) clip_port="$2"; shift 2 ;;
      --sftp-port) sftp_port="$2"; shift 2 ;;
      *) echo "unknown option: $1" >&2; usage ;;
    esac
  done

  mkdir -p "$state_dir/remote-fs"
  local clip_token
  clip_token="$(python3 -c 'import secrets; print(secrets.token_urlsafe(18))')"
  local clip_file="$state_dir/sandbox-clip.json"

  python3 "$CLIP_DAEMON" \
    --bind 127.0.0.1 \
    --port "$clip_port" \
    --token "$clip_token" \
    --backend file \
    --file "$clip_file" \
    --name "opad-e2e-peer" \
    --advertise 127.0.0.1 \
    --poll 0.25 \
    --quiet > "$state_dir/opad-clip.log" 2>&1 &
  local clip_pid=$!

  rm -f "$state_dir/host_ed25519" "$state_dir/host_ed25519.pub" "$state_dir/client_ed25519" "$state_dir/client_ed25519.pub"
  ssh-keygen -q -t ed25519 -N "" -f "$state_dir/host_ed25519"
  ssh-keygen -q -t ed25519 -N "" -f "$state_dir/client_ed25519"
  cp "$state_dir/client_ed25519.pub" "$state_dir/authorized_keys"
  chmod 600 "$state_dir/host_ed25519" "$state_dir/client_ed25519" "$state_dir/authorized_keys"

  printf "Hello from sandboxed E2E SFTP host (%s)\n" "$(date -u +%Y%m%dT%H%M%SZ)" > "$state_dir/remote-fs/remote-greeting.txt"

  cat > "$state_dir/sshd_config" <<SSHD_EOF
Port $sftp_port
ListenAddress 127.0.0.1
HostKey $state_dir/host_ed25519
AuthorizedKeysFile $state_dir/authorized_keys
PidFile $state_dir/sshd.pid
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
UsePAM no
StrictModes no
PrintMotd no
Subsystem sftp internal-sftp
ForceCommand internal-sftp -d $state_dir/remote-fs
SSHD_EOF

  /usr/sbin/sshd -D -e -f "$state_dir/sshd_config" > "$state_dir/sshd.log" 2>&1 &
  local sshd_pid=$!

  local ok=0
  for _ in $(seq 1 40); do
    if curl -fsS "http://127.0.0.1:$clip_port/v1/health" >/dev/null 2>&1; then
      ok=1; break
    fi
    sleep 0.1
  done
  if [ "$ok" -ne 1 ]; then
    echo "opad-clip failed to start; log:" >&2
    cat "$state_dir/opad-clip.log" >&2 || true
    kill "$clip_pid" "$sshd_pid" 2>/dev/null || true
    exit 1
  fi

  ok=0
  for _ in $(seq 1 40); do
    if python3 -c "import socket; s=socket.socket(); s.settimeout(0.2); s.connect(('127.0.0.1',$sftp_port)); s.close()" 2>/dev/null; then
      ok=1; break
    fi
    sleep 0.1
  done
  if [ "$ok" -ne 1 ]; then
    echo "sandboxed sshd failed to start; log:" >&2
    cat "$state_dir/sshd.log" >&2 || true
    kill "$clip_pid" "$sshd_pid" 2>/dev/null || true
    exit 1
  fi

  cat > "$state_dir/state.env" <<STATE_EOF
STATE_DIR="$state_dir"
CLIP_PORT="$clip_port"
CLIP_URL="http://127.0.0.1:$clip_port"
CLIP_TOKEN="$clip_token"
CLIP_FILE="$clip_file"
CLIP_PID="$clip_pid"
SFTP_PORT="$sftp_port"
SFTP_USER="$USER"
SFTP_KEY_FILE="$state_dir/client_ed25519"
SFTP_HOSTKEY_FILE="$state_dir/host_ed25519.pub"
REMOTE_DIR="$state_dir/remote-fs"
SSHD_PID="$sshd_pid"
STATE_EOF

  echo "peer-started state_dir=$state_dir clip=http://127.0.0.1:$clip_port (pid=$clip_pid) sftp=127.0.0.1:$sftp_port (pid=$sshd_pid)"
}

peer_stop() {
  local state_dir="/tmp/opad-e2e-peer"
  while [ $# -gt 0 ]; do
    case "$1" in
      --state-dir) state_dir="$2"; shift 2 ;;
      *) echo "unknown option: $1" >&2; usage ;;
    esac
  done
  if [ -f "$state_dir/state.env" ]; then
    # shellcheck disable=SC1090
    source "$state_dir/state.env"
    for pid in "${CLIP_PID:-}" "${SSHD_PID:-}"; do
      if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null || true
        for _ in $(seq 1 20); do
          kill -0 "$pid" 2>/dev/null || break
          sleep 0.1
        done
        kill -9 "$pid" 2>/dev/null || true
      fi
    done
    rm -f "$state_dir/state.env"
  fi
  echo "peer-stopped state_dir=$state_dir"
}

run_webdav_host_verifier() {
  local lab_dir="$1"
  local port="$2"
  local token="$3"
  local mnt="$lab_dir/mnt"
  local log="$lab_dir/webdav-host.log"
  mkdir -p "$mnt"

  python3 - "$lab_dir" "$port" "$token" "$mnt" > "$log" 2>&1 <<'PY'
import base64, hashlib, http.client, http.server, json, os, socket, subprocess, sys, threading, time, urllib.error, urllib.request

lab_dir, port_s, token, mnt = sys.argv[1], sys.argv[2], sys.argv[3], os.path.realpath(sys.argv[4])
port = int(port_s)
done_flag = os.path.join(lab_dir, "webdav-done")
ready_flag = os.path.join(lab_dir, "webdav-ready")
auth_header = "Basic " + base64.b64encode(f"opad:{token}".encode()).decode()

def fail(msg):
    print("[webdav-host] FAIL:", msg, flush=True)
    subprocess.run(["umount", mnt], capture_output=True)
    with open(done_flag, "w") as f:
        f.write("failed: " + msg + "\n")
    sys.exit(1)

def raw_http(method, path, body=b"", headers=None, auth=True):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    hdrs = dict(headers or {})
    if auth:
        hdrs["Authorization"] = auth_header
    conn.request(method, path, body=body, headers=hdrs)
    resp = conn.getresponse()
    data = resp.read()
    res_hdrs = {k.lower(): v for k, v in resp.getheaders()}
    conn.close()
    return resp.status, res_hdrs, data

try:
    print(f"[webdav-host] waiting for {ready_flag}...", flush=True)
    deadline = time.time() + 60
    while not os.path.exists(ready_flag):
        if time.time() > deadline:
            fail("timeout waiting for simulator webdav-ready")
        time.sleep(0.1)

    # 1. Direct Basic Auth checks against OPad Simulator WebDAV server
    s_unauth, _, _ = raw_http("GET", "/Documents", auth=False)
    print(f"[webdav-host] unauth GET -> HTTP {s_unauth}", flush=True)
    assert s_unauth == 401, f"expected 401 unauth, got {s_unauth}"

    s_opt, opt_hdrs, _ = raw_http("OPTIONS", "/Documents")
    print(f"[webdav-host] OPTIONS -> HTTP {s_opt} DAV={opt_hdrs.get('dav')} Allow={opt_hdrs.get('allow')}", flush=True)
    assert s_opt == 200 and "2" in (opt_hdrs.get("dav") or ""), f"bad OPTIONS: {s_opt} {opt_hdrs}"

    s_pf, _, pf_body = raw_http("PROPFIND", "/Documents", headers={"Depth": "1"})
    print(f"[webdav-host] PROPFIND -> HTTP {s_pf}", flush=True)
    assert s_pf == 207 and b"from-ipad-webdav.txt" in pf_body, f"bad PROPFIND: {s_pf}"

    s_put, _, _ = raw_http("PUT", "/Documents/curl-check.txt", body=b"basic-auth-payload")
    s_get, _, get_body = raw_http("GET", "/Documents/curl-check.txt")
    s_del, _, _ = raw_http("DELETE", "/Documents/curl-check.txt")
    print(f"[webdav-host] PUT={s_put} GET={s_get} DELETE={s_del}", flush=True)
    assert s_put in (201, 204) and s_get == 200 and get_body == b"basic-auth-payload" and s_del == 204

    # 2. Headless loopback Basic-Auth bridge so macOS /sbin/mount_webdav -S (which suppresses GUI auth dialog)
    #    exercises OPad's exact WebDAV Class 2 wire protocol via the real macOS kernel webdavfs VFS driver!
    trace = []
    class BridgeHandler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        def log_message(self, *a): pass
        def _forward(self):
            te = (self.headers.get("Transfer-Encoding") or "").lower()
            if "chunked" in te:
                buf = bytearray()
                while True:
                    line = self.rfile.readline()
                    if not line: break
                    n = int(line.strip().split(b";")[0], 16)
                    if n == 0:
                        while True:
                            tr = self.rfile.readline()
                            if not tr or tr in (b"\r\n", b"\n"): break
                        break
                    buf.extend(self.rfile.read(n))
                    self.rfile.read(2)
                body = bytes(buf)
            else:
                cl = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(cl) if cl > 0 else b""
            fwd_hdrs = {}
            for k, v in self.headers.items():
                lk = k.lower()
                if lk in ("host", "connection", "transfer-encoding", "content-length", "expect"):
                    continue
                if lk == "destination":
                    v = v.replace(f"127.0.0.1:{bridge_port}", f"127.0.0.1:{port}")
                fwd_hdrs[k] = v
            fwd_hdrs["Authorization"] = auth_header
            fwd_hdrs["Content-Length"] = str(len(body))
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
            conn.request(self.command, self.path, body=body, headers=fwd_hdrs)
            resp = conn.getresponse()
            rdata = resp.read()
            trace.append((self.command, self.path, resp.status, len(body)))
            self.send_response(resp.status, resp.reason)
            for k, v in resp.getheaders():
                lk = k.lower()
                if lk in ("transfer-encoding", "connection", "content-length"):
                    continue
                self.send_header(k, v)
            self.send_header("Content-Length", str(len(rdata)))
            self.send_header("Connection", "close")
            self.end_headers()
            if self.command != "HEAD" and rdata:
                self.wfile.write(rdata)
            conn.close()
        do_OPTIONS = do_PROPFIND = do_PROPPATCH = do_GET = do_HEAD = do_PUT = do_DELETE = do_MKCOL = do_MOVE = do_COPY = do_LOCK = do_UNLOCK = _forward

    bridge = http.server.ThreadingHTTPServer(("127.0.0.1", 0), BridgeHandler)
    bridge_port = bridge.server_address[1]
    threading.Thread(target=bridge.serve_forever, daemon=True).start()

    try:
        print(f"[webdav-host] mounting via /sbin/mount_webdav -S -> {mnt}", flush=True)
        mp = subprocess.run(
            ["/sbin/mount_webdav", "-S", "-v", "OPad-E2E", f"http://127.0.0.1:{bridge_port}/Documents", mnt],
            capture_output=True, text=True, timeout=20,
        )
        print(f"[webdav-host] mount_webdav rc={mp.returncode} stderr={mp.stderr!r}", flush=True)
        assert mp.returncode == 0, f"mount_webdav failed rc={mp.returncode}: {mp.stderr}"

        mounts = subprocess.run(["mount"], capture_output=True, text=True).stdout
        mounted_lines = [l for l in mounts.splitlines() if mnt in l]
        print(f"[webdav-host] active mount: {mounted_lines}", flush=True)
        assert mounted_lines, f"{mnt} not in mount table"

        entries = sorted(os.listdir(mnt))
        print(f"[webdav-host] mount entries: {entries}", flush=True)

        # Read iPad file through real macOS kernel webdavfs mount
        read_bytes = open(os.path.join(mnt, "from-ipad-webdav.txt"), "rb").read()
        actual_ipad_sha = hashlib.sha256(read_bytes).hexdigest()
        expected_ipad_sha = open(os.path.join(lab_dir, "ipad-webdav-sha256.txt")).read().strip()
        print(f"[webdav-host] read from-ipad-webdav.txt sha256={actual_ipad_sha} expected={expected_ipad_sha}", flush=True)
        assert actual_ipad_sha == expected_ipad_sha, f"read SHA-256 mismatch: {actual_ipad_sha} != {expected_ipad_sha}"

        # Write brand-new file through real macOS kernel webdavfs mount!
        mac_bytes = f"Written through real macOS /sbin/mount_webdav at {time.time():.3f}\n".encode()
        mac_sha = hashlib.sha256(mac_bytes).hexdigest()
        with open(os.path.join(mnt, "from-mac-finder.txt"), "wb") as f:
            f.write(mac_bytes)
            f.flush()
            os.fsync(f.fileno())
        with open(os.path.join(lab_dir, "mac-webdav-sha256.txt"), "w") as f:
            f.write(mac_sha)
        print(f"[webdav-host] wrote from-mac-finder.txt bytes={len(mac_bytes)} sha256={mac_sha}", flush=True)

        # Unmount cleanly
        um = subprocess.run(["umount", mnt], capture_output=True, text=True, timeout=15)
        if um.returncode != 0:
            um = subprocess.run(["diskutil", "unmount", "force", mnt], capture_output=True, text=True, timeout=15)
        assert um.returncode == 0, f"umount failed: {um.stderr}"
        print(f"[webdav-host] unmounted cleanly; mount_webdav wire trace ({len(trace)} ops): {trace[:12]}", flush=True)

        receipt = {
            "unauthHttp": s_unauth,
            "optionsHttp": s_opt,
            "optionsDav": opt_hdrs.get("dav", ""),
            "propfindHttp": s_pf,
            "putHttp": s_put,
            "getHttp": s_get,
            "deleteHttp": s_del,
            "mountLine": mounted_lines[0],
            "mountWebdavReadSha256": actual_ipad_sha,
            "mountWebdavWriteSha256": mac_sha,
            "mountWebdavWireOps": len(trace),
            "mountMethodsObserved": sorted({op[0] for op in trace}),
            "mountUnmounted": True,
        }
        with open(os.path.join(lab_dir, "receipt-webdav-host.json"), "w") as f:
            json.dump(receipt, f, indent=2, sort_keys=True)
            f.write("\n")
        with open(done_flag, "w") as f:
            f.write("0\n")
    finally:
        bridge.shutdown()
except Exception as e:
    fail(repr(e))
PY
}

pick_isolated_sim() {
  if [ -n "${OPAD_LAB_SIM_ID:-}" ]; then
    echo "$OPAD_LAB_SIM_ID"
    return
  fi
  local chosen
  chosen="$(xcrun simctl list devices available | grep -E "iPad.*\(Shutdown\)" | head -n 1 | sed -E 's/.*\(([0-9A-F-]+)\).*/\1/')"
  if [ -z "$chosen" ]; then
    echo "No shutdown iPad simulator available" >&2
    exit 1
  fi
  echo "$chosen"
}

run_lab() {
  local want_clip=0 want_webdav=0 want_sftp=0 any_flag=0
  local proof_dir=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --all) want_clip=1; want_webdav=1; want_sftp=1; any_flag=1; shift ;;
      --clipboard) want_clip=1; any_flag=1; shift ;;
      --webdav) want_webdav=1; any_flag=1; shift ;;
      --sftp) want_sftp=1; any_flag=1; shift ;;
      --proof-dir) proof_dir="$2"; shift 2 ;;
      *) echo "unknown option: $1" >&2; usage ;;
    esac
  done
  if [ "$any_flag" -eq 0 ]; then
    want_clip=1; want_webdav=1; want_sftp=1
  fi

  LAB_DIR="$(python3 -c 'import os, tempfile; print(os.path.realpath(tempfile.mkdtemp(prefix="opad-e2e-lab-", dir="/private/tmp")))')"
  SIM_ID="$(pick_isolated_sim)"
  WEBDAV_WATCHER_PID=""
  local lab_dir="$LAB_DIR"
  local sim_id="$SIM_ID"
  local dd="$lab_dir/dd"

  cleanup() {
    set +e
    if [ -n "${WEBDAV_WATCHER_PID:-}" ] && kill -0 "${WEBDAV_WATCHER_PID}" 2>/dev/null; then
      kill "${WEBDAV_WATCHER_PID}" 2>/dev/null || true
    fi
    if [ -n "${LAB_DIR:-}" ] && [ -d "${LAB_DIR}/mnt" ] && mount | grep -q "${LAB_DIR}/mnt"; then
      umount "${LAB_DIR}/mnt" 2>/dev/null || diskutil unmount force "${LAB_DIR}/mnt" 2>/dev/null || true
    fi
    if [ -n "${LAB_DIR:-}" ]; then
      peer_stop --state-dir "${LAB_DIR}/peer" >/dev/null 2>&1 || true
      rm -rf "${LAB_DIR}"
    fi
    if [ -n "${SIM_ID:-}" ]; then
      xcrun simctl shutdown "${SIM_ID}" >/dev/null 2>&1 || true
    fi
  }
  trap cleanup EXIT

  local clip_port sftp_port webdav_port webdav_token host_clip_text
  clip_port="$(pick_free_port)"
  sftp_port="$(pick_free_port)"
  webdav_port="$(pick_free_port)"
  webdav_token="$(python3 -c 'import secrets; print(secrets.token_urlsafe(18))')"
  host_clip_text="opad-e2e-from-computer-$(date -u +%Y%m%dT%H%M%SZ)"

  echo "=== OPad Cross-Device E2E Lab ==="
  echo "lab_dir=$lab_dir sim=$sim_id"

  peer_start --state-dir "$lab_dir/peer" --clip-port "$clip_port" --sftp-port "$sftp_port"
  # shellcheck disable=SC1090
  source "$lab_dir/peer/state.env"

  if [ "$want_clip" -eq 1 ]; then
    local seed_at
    seed_at="$(python3 -c 'import time; print(int(time.time()*1000))')"
    curl -fsS -X POST \
      -H "Authorization: Bearer $CLIP_TOKEN" \
      -H "Content-Type: application/octet-stream" \
      --data-binary "$host_clip_text" \
      "$CLIP_URL/v1/clip?kind=text&at=$seed_at" >/dev/null
  fi

  if [ -d /tmp/opad-dd-sim/SourcePackages/checkouts ]; then
    mkdir -p "$dd"
    cp -R /tmp/opad-dd-sim/SourcePackages "$dd/SourcePackages"
  fi

  local only_args=()
  [ "$want_clip" -eq 1 ] && only_args+=("-only-testing:ShellIntegrationTests/CrossDeviceLabE2ETests/testClipboardTwoWaySyncWithRealOPadClip")
  [ "$want_webdav" -eq 1 ] && only_args+=("-only-testing:ShellIntegrationTests/CrossDeviceLabE2ETests/testWebDAVMountAndReadWriteFromMacOS")
  [ "$want_sftp" -eq 1 ] && only_args+=("-only-testing:ShellIntegrationTests/CrossDeviceLabE2ETests/testSFTPBidirectionalDownloadAndSendWithSandboxedHost")

  if [ "$want_webdav" -eq 1 ]; then
    run_webdav_host_verifier "$lab_dir" "$webdav_port" "$webdav_token" &
    WEBDAV_WATCHER_PID=$!
  fi

  local stage_proof="$lab_dir/proofs"
  mkdir -p "$stage_proof"

  cd "$REPO_ROOT"
  local test_rc=0
  TEST_RUNNER_OPAD_LAB_DIR="$lab_dir" \
  TEST_RUNNER_OPAD_LAB_PROOF_DIR="$stage_proof" \
  TEST_RUNNER_OPAD_LAB_CLIP_URL="$CLIP_URL" \
  TEST_RUNNER_OPAD_LAB_CLIP_TOKEN="$CLIP_TOKEN" \
  TEST_RUNNER_OPAD_LAB_CLIP_HOST_TEXT="$host_clip_text" \
  TEST_RUNNER_OPAD_LAB_WEBDAV_PORT="$webdav_port" \
  TEST_RUNNER_OPAD_LAB_WEBDAV_TOKEN="$webdav_token" \
  TEST_RUNNER_OPAD_LAB_SFTP_PORT="$SFTP_PORT" \
  TEST_RUNNER_OPAD_LAB_SFTP_USER="$SFTP_USER" \
  TEST_RUNNER_OPAD_LAB_SFTP_KEY_FILE="$SFTP_KEY_FILE" \
  TEST_RUNNER_OPAD_LAB_SFTP_HOSTKEY_FILE="$SFTP_HOSTKEY_FILE" \
  TEST_RUNNER_OPAD_LAB_REMOTE_DIR="$REMOTE_DIR" \
  xcodebuild -project OPad.xcodeproj -scheme OPad \
    "${only_args[@]}" \
    -destination "platform=iOS Simulator,id=$sim_id" \
    -derivedDataPath "$dd" \
    -clonedSourcePackagesDirPath "$dd/SourcePackages" \
    -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation \
    test 2>&1 | tee "$lab_dir/xcodebuild.log" | grep -E "Test Suite.*CrossDeviceLab|Test Case.*CrossDeviceLab|Executed.*failures|TEST |error:" || test_rc=$?

  if [ -n "${WEBDAV_WATCHER_PID:-}" ]; then
    if [ "$test_rc" -ne 0 ] || ! grep -q "TEST SUCCEEDED" "$lab_dir/xcodebuild.log"; then
      kill "${WEBDAV_WATCHER_PID}" 2>/dev/null || true
    fi
    wait "${WEBDAV_WATCHER_PID}" 2>/dev/null || true
  fi

  if [ -f "$lab_dir/webdav-host.log" ]; then
    echo "=== WebDAV Host Verifier Log ==="
    cat "$lab_dir/webdav-host.log"
  fi

  echo "=== E2E Receipts ==="
  for r in receipt-clipboard.json receipt-webdav.json receipt-webdav-host.json receipt-sftp.json; do
    if [ -f "$lab_dir/$r" ]; then
      echo "--- $r ---"
      cat "$lab_dir/$r"
    fi
  done

  if [ -n "$proof_dir" ]; then
    mkdir -p "$proof_dir"
    for png in "$stage_proof"/*.png; do
      [ -f "$png" ] && cp "$png" "$proof_dir/"
    done
    echo "=== Proof Screenshots Copied to $proof_dir ==="
    ls -la "$proof_dir"
  fi

  if [ "$test_rc" -ne 0 ] || ! grep -q "TEST SUCCEEDED" "$lab_dir/xcodebuild.log"; then
    echo "CROSS-DEVICE LAB FAILED (see log tail):" >&2
    tail -n 40 "$lab_dir/xcodebuild.log" >&2
    exit 1
  fi

  echo "=== CROSS-DEVICE E2E LAB PASSED ==="
}

cmd="${1:-}"
shift || true
case "$cmd" in
  run) run_lab "$@" ;;
  peer-start) peer_start "$@" ;;
  peer-stop) peer_stop "$@" ;;
  *) usage ;;
esac
