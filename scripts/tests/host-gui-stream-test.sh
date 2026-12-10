#!/usr/bin/env bash
# Fixture tests for scripts/host-gui-stream.sh (no X server, no streaming backend: mocks only).
# Run: bash scripts/tests/host-gui-stream-test.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
SCRIPT="${HERE}/../host-gui-stream.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/opad-gui-test.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
PASS=0
FAIL=0
KEEP_PIDS=()

cleanup() {
    local pid
    for pid in ${KEEP_PIDS[@]+"${KEEP_PIDS[@]}"}; do kill "$pid" 2>/dev/null || true; done
    rm -rf "$WORK"
}
trap cleanup EXIT

ok() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; }

export HOME="${WORK}/home"
export XDG_RUNTIME_DIR="${WORK}/run"
export MOCK_STATE="${WORK}/mock"
mkdir -p "$HOME/.cache/opad-gui/demo" "$XDG_RUNTIME_DIR" "$MOCK_STATE" "${WORK}/bin"
STATE="${XDG_RUNTIME_DIR}/opad-gui"

# A mock xclip: records how it was called and what it was given, holds the "clipboard" until it is killed,
# and answers TARGETS while it holds it.
cat >"${WORK}/bin/xclip" <<'MOCK'
#!/usr/bin/env bash
case " $* " in
    *" -o "*)
        [ -f "$MOCK_STATE/owned" ] && printf 'TARGETS\nimage/png\n'
        exit 0
        ;;
esac
printf 'DISPLAY=%s ARGS=%s\n' "$DISPLAY" "$*" >>"$MOCK_STATE/xclip.log"
for last in "$@"; do :; done
cp "$last" "$MOCK_STATE/received.png"
printf '%s' "$$" >"$MOCK_STATE/owned"
trap 'rm -f "$MOCK_STATE/owned"; exit 0' TERM INT
while true; do sleep 0.1; done
MOCK
# A mock GTK helper python: answers the gi probe, writes the ready file, then holds.
cat >"${WORK}/bin/fake-python" <<'MOCK'
#!/usr/bin/env bash
[ "$1" = "-c" ] || exit 1
case "$2" in *"Gtk.Clipboard"*) ;; *) exit 0 ;; esac
printf 'DISPLAY=%s FILE=%s TTL=%s\n' "$DISPLAY" "$3" "$5" >>"$MOCK_STATE/python.log"
cp "$3" "$MOCK_STATE/received.png"
printf ok >"$4"
trap 'exit 0' TERM INT
while true; do sleep 0.1; done
MOCK
chmod +x "${WORK}/bin/xclip" "${WORK}/bin/fake-python"

# A live fake session: a running backend pid and a display, as `start` would leave them.
make_session() {
    local name="$1"
    mkdir -p "${STATE}/${name}"
    chmod 0700 "$STATE" "${STATE}/${name}"
    sleep 300 &
    KEEP_PIDS+=("$!")
    printf '%s\n' "$!" >"${STATE}/${name}/backend.pid"
    printf ':77' >"${STATE}/${name}/display"
    printf '6000' >"${STATE}/${name}/port"
    printf 'xpra' >"${STATE}/${name}/backend"
    : >"${STATE}/${name}/log"
}

png() {
    local out="$1"
    printf '\x89PNG\r\n\x1a\n' >"$out"
    printf 'IHDR-fixture-bytes-%s' "$RANDOM" >>"$out"
}

run() { # run ENV... -- ARGS...: sets OUT, ERR, CODE
    local envs=()
    while [ "$1" != "--" ]; do envs+=("$1"); shift; done
    shift
    OUT="$(env ${envs[@]+"${envs[@]}"} bash "$SCRIPT" "$@" 2>"${WORK}/err")"
    CODE=$?
    ERR="$(cat "${WORK}/err")"
}

MOCKS=(PATH="${WORK}/bin:${PATH}" OPAD_GUI_XCLIP="${WORK}/bin/xclip" OPAD_GUI_PYTHON=/nonexistent/python3)
CLIPS="${HOME}/.cache/opad-gui/demo"

# --- existing subcommands still parse ---
run -- list
[ "$CODE" -eq 0 ] && ok "list with no sessions exits 0" || bad "list with no sessions exits 0" "$ERR"
run -- status
[ "$CODE" -eq 0 ] && [ "$OUT" = "[]" ] && ok "status with no sessions prints []" || bad "status prints []" "$OUT $ERR"
run -- start --name x --bind 0.0.0.0 -- xterm
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "refusing non-loopback" && ok "start refuses a non-loopback bind" || bad "start refuses a non-loopback bind" "$ERR"
run -- bogus
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "unknown subcommand" && ok "unknown subcommand fails" || bad "unknown subcommand fails" "$ERR"

# --- clip-image: arguments and session ---
run "${MOCKS[@]}" -- clip-image --file "${CLIPS}/a.png"
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "requires --name" && ok "clip-image needs --name" || bad "clip-image needs --name" "$ERR"
run "${MOCKS[@]}" -- clip-image --name demo
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "requires --file" && ok "clip-image needs --file" || bad "clip-image needs --file" "$ERR"
png "${CLIPS}/a.png"
run "${MOCKS[@]}" -- clip-image --name demo --file "${CLIPS}/a.png"
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "no running session 'demo'" && ok "clip-image refuses a missing session" || bad "clip-image refuses a missing session" "$ERR"
[ ! -f "$MOCK_STATE/xclip.log" ] && ok "missing session: xclip never ran" || bad "missing session: xclip never ran"

make_session demo

# --- clip-image: bad files ---
run "${MOCKS[@]}" -- clip-image --name demo --file "${CLIPS}/nope.png"
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "not found" && ok "a missing file is refused" || bad "a missing file is refused" "$ERR"
png "${WORK}/outside.png"
run "${MOCKS[@]}" -- clip-image --name demo --file "${WORK}/outside.png"
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "outside ~/.cache/opad-gui/" && ok "a file outside ~/.cache/opad-gui is refused" || bad "outside file refused" "$ERR"
[ -f "${WORK}/outside.png" ] && ok "a refused file is left alone" || bad "a refused file is left alone"
run "${MOCKS[@]}" -- clip-image --name demo --file "${CLIPS}/../../../../outside.png"
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "outside" && ok "a ../ escape is refused" || bad "a ../ escape is refused" "$ERR"
ln -s "${WORK}/outside.png" "${CLIPS}/link.png"
run "${MOCKS[@]}" -- clip-image --name demo --file "${CLIPS}/link.png"
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "symlink" && ok "a symlink is refused" || bad "a symlink is refused" "$ERR"
printf 'not an image' >"${CLIPS}/text.png"
run "${MOCKS[@]}" -- clip-image --name demo --file "${CLIPS}/text.png"
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "not a PNG" && ok "a non-PNG is refused" || bad "a non-PNG is refused" "$ERR"
png "${CLIPS}/a.txt"
run "${MOCKS[@]}" -- clip-image --name demo --file "${CLIPS}/a.txt"
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "must be a .png" && ok "a non-.png name is refused" || bad "a non-.png name is refused" "$ERR"
: >"${CLIPS}/empty.png"
run "${MOCKS[@]}" -- clip-image --name demo --file "${CLIPS}/empty.png"
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "empty" && ok "an empty file is refused" || bad "an empty file is refused" "$ERR"
png "${CLIPS}/big.png"; head -c 4096 /dev/zero >>"${CLIPS}/big.png"
run "${MOCKS[@]}" OPAD_GUI_CLIP_MAX_BYTES=1024 -- clip-image --name demo --file "${CLIPS}/big.png"
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "larger than" && ok "an oversized file is refused" || bad "an oversized file is refused" "$ERR"
[ ! -f "$MOCK_STATE/xclip.log" ] && ok "bad files: xclip never ran" || bad "bad files: xclip never ran"

# --- clip-image with xclip ---
png "${CLIPS}/a.png"
cp "${CLIPS}/a.png" "${WORK}/a.expected"
run "${MOCKS[@]}" -- clip-image --name demo --file "${CLIPS}/a.png"
[ "$CODE" -eq 0 ] && [ "$OUT" = "ok" ] && ok "clip-image prints ok once the clipboard is held" || bad "clip-image ok" "code=$CODE out=$OUT err=$ERR"
grep -q "DISPLAY=:77 ARGS=-quiet -selection clipboard -t image/png -i ${STATE}/demo/clip.png" "$MOCK_STATE/xclip.log" \
    && ok "xclip gets the session DISPLAY, CLIPBOARD and image/png" || bad "xclip invocation" "$(cat "$MOCK_STATE/xclip.log" 2>/dev/null)"
cmp -s "${WORK}/a.expected" "$MOCK_STATE/received.png" && ok "xclip got the PNG bytes" || bad "xclip got the PNG bytes"
[ ! -e "${CLIPS}/a.png" ] && ok "the uploaded temp file is removed" || bad "the uploaded temp file is removed"
[ "$(stat -f %Lp "${STATE}/demo/clip.png" 2>/dev/null || stat -c %a "${STATE}/demo/clip.png")" = "600" ] && ok "the held copy is 0600" || bad "the held copy is 0600"
first="$(tr -dc 0-9 <"${STATE}/demo/clip.pid")"
kill -0 "$first" 2>/dev/null && ok "the holder is running" || bad "the holder is running"

png "${CLIPS}/b.png"
run "${MOCKS[@]}" -- clip-image --name demo --file "${CLIPS}/b.png"
second="$(tr -dc 0-9 <"${STATE}/demo/clip.pid")"
sleep 0.3
[ "$CODE" -eq 0 ] && [ "$first" != "$second" ] && ! kill -0 "$first" 2>/dev/null && kill -0 "$second" 2>/dev/null \
    && ok "a second paste replaces the first holder" || bad "a second paste replaces the first holder" "first=$first second=$second err=$ERR"

run "${MOCKS[@]}" -- stop --name demo
sleep 0.3
! kill -0 "$second" 2>/dev/null && [ ! -d "${STATE}/demo" ] && ok "stop kills the holder and removes the session" || bad "stop kills the holder"

# --- clip-image with the GTK helper (no xclip) ---
make_session demo
rm -f "$MOCK_STATE/received.png"
png "${CLIPS}/c.png"
cp "${CLIPS}/c.png" "${WORK}/c.expected"
GTK=(PATH="${PATH}" OPAD_GUI_XCLIP=/nonexistent/xclip OPAD_GUI_PYTHON="${WORK}/bin/fake-python" OPAD_GUI_CLIP_TTL_SECS=90)
run "${GTK[@]}" -- clip-image --name demo --file "${CLIPS}/c.png"
[ "$CODE" -eq 0 ] && [ "$OUT" = "ok" ] && ok "GTK fallback prints ok when ready" || bad "GTK fallback ok" "code=$CODE out=$OUT err=$ERR"
grep -q "DISPLAY=:77 FILE=${STATE}/demo/clip.png TTL=90" "$MOCK_STATE/python.log" && ok "GTK helper gets DISPLAY, file and TTL" || bad "GTK helper args" "$(cat "$MOCK_STATE/python.log" 2>/dev/null)"
cmp -s "${WORK}/c.expected" "$MOCK_STATE/received.png" && ok "GTK helper got the PNG bytes" || bad "GTK helper got the PNG bytes"
gpid="$(tr -dc 0-9 <"${STATE}/demo/clip.pid")"
run "${GTK[@]}" -- stop --name demo
sleep 0.3
! kill -0 "$gpid" 2>/dev/null && ok "stop kills the GTK holder" || bad "stop kills the GTK holder"

# --- clip-image with neither tool ---
make_session demo
png "${CLIPS}/d.png"
run PATH="${PATH}" OPAD_GUI_XCLIP=/nonexistent/xclip OPAD_GUI_PYTHON=/nonexistent/python3 -- clip-image --name demo --file "${CLIPS}/d.png"
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "needs xclip or python3 with GTK 3" && ok "no tool: a clear error" || bad "no tool error" "$ERR"
[ ! -e "${STATE}/demo/clip.pid" ] && ok "no tool: no holder left behind" || bad "no tool: no holder left behind"
run -- stop --name demo

# --- P0-1 / P0-2 / P0-3: xpra html5 check, clean xpra stop, X11 env isolation, TCP readiness ---
mkdir -p "${WORK}/xpra-bin" "${WORK}/xpra-www"
printf '<html></html>\n' >"${WORK}/xpra-www/index.html"

cat >"${WORK}/xpra-bin/xpra" <<'MOCK'
#!/usr/bin/env bash
sub="${1:-}"
shift || true
if [ "$sub" = "stop" ]; then
    disp="${1:-}"
    printf 'stop %s\n' "$disp" >>"$MOCK_STATE/xpra.log"
    if [ -f "$MOCK_STATE/xpra-pid-${disp}" ]; then
        pid="$(cat "$MOCK_STATE/xpra-pid-${disp}")"
        kill "$pid" 2>/dev/null || true
    fi
    exit 0
fi
if [ "$sub" = "start-desktop" ]; then
    disp="${1:-}"
    shift || true
    port=""
    html=""
    resize=""
    scaling=""
    pings=""
    dpi=""
    forward_xdg=""
    open_url=""
    for arg in "$@"; do
        case "$arg" in
            --bind-tcp=127.0.0.1:*) port="${arg#--bind-tcp=127.0.0.1:}" ;;
            --html=*) html="${arg#--html=}" ;;
            --resize-display=*) resize="${arg#--resize-display=}" ;;
            --desktop-scaling=*) scaling="${arg#--desktop-scaling=}" ;;
            --pings=*) pings="${arg#--pings=}" ;;
            --dpi=*) dpi="${arg#--dpi=}" ;;
            --forward-xdg-open=*) forward_xdg="${arg#--forward-xdg-open=}" ;;
            --open-url=*) open_url="${arg#--open-url=}" ;;
        esac
    done
    printf 'WAYLAND_DISPLAY=%s\nXDG_SESSION_TYPE=%s\nGDK_BACKEND=%s\nQT_QPA_PLATFORM=%s\nSKIKO_RENDER_API=%s\n' \
        "${WAYLAND_DISPLAY:-}" "${XDG_SESSION_TYPE:-}" "${GDK_BACKEND:-}" "${QT_QPA_PLATFORM:-}" "${SKIKO_RENDER_API:-}" >"$MOCK_STATE/xpra.env"
    printf 'start-desktop %s port=%s resize=%s scaling=%s pings=%s dpi=%s forward_xdg=%s open_url=%s html=%s\n' "$disp" "$port" "$resize" "$scaling" "$pings" "$dpi" "$forward_xdg" "$open_url" "$html" >>"$MOCK_STATE/xpra.log"
    printf '%s' "$$" >"$MOCK_STATE/xpra-pid-${disp}"
    if [ "${MOCK_XPRA_NO_BIND:-0}" = "1" ]; then
        trap 'exit 0' TERM INT
        while true; do sleep 0.1; done
    fi
    delay="${MOCK_XPRA_DELAY_SECS:-0.4}"
    exec python3 - "$port" "$delay" <<'PY'
import signal, socket, sys, time
port = int(sys.argv[1])
delay = float(sys.argv[2])
running = True
def stop(_sig, _frm):
    global running
    running = False
signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)
time.sleep(delay)
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(5)
s.settimeout(0.1)
while running:
    try:
        conn, _ = s.accept()
        conn.close()
    except socket.timeout:
        pass
    except OSError:
        break
s.close()
PY
fi
exit 1
MOCK
chmod +x "${WORK}/xpra-bin/xpra"

# Isolated PATH containing mock xpra plus standard system utilities (no other real streaming backends).
XPRA_PATH="${WORK}/xpra-bin:${PATH}"

# P0-1: xpra installed without html5 web root is rejected and hint mentions xpra-html5 + user-space dir.
run PATH="${XPRA_PATH}" OPAD_GUI_XPRA_HTML_DIR="${WORK}/missing-www" -- start --name nohtml --backend xpra -- /bin/sleep 10
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "no streaming backend installed on host" \
    && printf '%s' "$ERR" | grep -q "sudo pacman -S xpra xorg-server-xvfb && yay -S xpra-html5" \
    && printf '%s' "$ERR" | grep -q "~/.local/share/xpra-html5/www" \
    && ok "P0-1: xpra without html5 web root is rejected with xpra-html5 + user-space install hint" \
    || bad "P0-1: missing xpra html5 hint" "code=$CODE err=$ERR"
[ ! -f "$MOCK_STATE/xpra.log" ] && ok "P0-1: xpra was not launched when html5 web root is missing" || bad "P0-1: xpra ran without html5"

# P0-3: readiness wait + Wayland env unset + X11/Skiko env forced + start-desktop + normalized abs --html=<path>.
rm -f "$MOCK_STATE/xpra.log" "$MOCK_STATE/xpra.env"
run PATH="${XPRA_PATH}" OPAD_GUI_XPRA_HTML_DIR="${WORK}/xpra-www/../xpra-www" \
    WAYLAND_DISPLAY="wayland-1" XDG_SESSION_TYPE="wayland" \
    MOCK_XPRA_DELAY_SECS="0.5" OPAD_GUI_READY_TIMEOUT_SECS="5" \
    -- start --name xpraready --backend xpra --size 670x924 -- /bin/sleep 30
if [ "$CODE" -eq 0 ]; then
    XPRA_PORT="$(printf '%s' "$OUT" | python3 -c 'import json,sys; print(json.load(sys.stdin)["port"])' 2>/dev/null || true)"
    XPRA_READY_OK=0
    if [ -n "$XPRA_PORT" ] && python3 -c "import socket; s=socket.create_connection(('127.0.0.1', int('${XPRA_PORT}')), 0.5); s.close()" 2>/dev/null; then
        XPRA_READY_OK=1
    fi
    [ "$XPRA_READY_OK" -eq 1 ] && ok "P0-3: start waits until 127.0.0.1:port accepts TCP before printing JSON" \
        || bad "P0-3: port not ready when start returned" "out=$OUT"
else
    bad "P0-3: delayed xpra start failed" "code=$CODE out=$OUT err=$ERR"
fi
grep -q "^start-desktop .* resize=670x924 scaling=off pings=0 dpi=96 forward_xdg=yes open_url=yes html=${WORK}/xpra-www$" "$MOCK_STATE/xpra.log" \
    && ok "xpra uses start-desktop with --resize-display, --desktop-scaling=off, --pings=0, --dpi=96, --forward-xdg-open=yes, --open-url=yes, and normalized --html=<dir>" \
    || bad "xpra start-desktop args" "$(cat "$MOCK_STATE/xpra.log" 2>/dev/null)"
grep -q "^WAYLAND_DISPLAY=$" "$MOCK_STATE/xpra.env" && grep -q "^XDG_SESSION_TYPE=$" "$MOCK_STATE/xpra.env" \
    && grep -q "^GDK_BACKEND=x11$" "$MOCK_STATE/xpra.env" && grep -q "^QT_QPA_PLATFORM=xcb$" "$MOCK_STATE/xpra.env" \
    && grep -q "^SKIKO_RENDER_API=SOFTWARE$" "$MOCK_STATE/xpra.env" \
    && ok "P0-3: WAYLAND_DISPLAY/XDG_SESSION_TYPE unset and GDK_BACKEND=x11 QT_QPA_PLATFORM=xcb SKIKO_RENDER_API=SOFTWARE set" \
    || bad "P0-3: X11/Skiko env isolation" "$(cat "$MOCK_STATE/xpra.env" 2>/dev/null)"
[ -f "${STATE}/xpraready/fitter.pid" ] \
    && ok "xpra start records fitter.pid for X11 auto-fitter" \
    || bad "fitter.pid missing"

# P0-2 + fitter cleanup: stop invokes `xpra stop <display>`, kills fitter.pid, and removes the session directory.
sleep 300 &
FAKE_FITTER_PID="$!"
KEEP_PIDS+=("$FAKE_FITTER_PID")
printf '%s\n' "$FAKE_FITTER_PID" >"${STATE}/xpraready/fitter.pid"
XPRA_DISP="$(cat "${STATE}/xpraready/display" 2>/dev/null || true)"
XPRA_PID="$(tr -dc 0-9 <"${STATE}/xpraready/backend.pid" 2>/dev/null || true)"
run PATH="${XPRA_PATH}" -- stop --name xpraready
sleep 0.2
grep -q "stop ${XPRA_DISP}" "$MOCK_STATE/xpra.log" \
    && ok "P0-2: stop invokes 'xpra stop ${XPRA_DISP}'" \
    || bad "P0-2: xpra stop not invoked" "$(cat "$MOCK_STATE/xpra.log" 2>/dev/null)"
[ -n "$XPRA_PID" ] && ! kill -0 "$XPRA_PID" 2>/dev/null && ! kill -0 "$FAKE_FITTER_PID" 2>/dev/null && [ ! -d "${STATE}/xpraready" ] \
    && ok "P0-2: xpra backend + fitter.pid exited and session dir cleaned up" \
    || bad "P0-2: xpra backend, fitter, or dir still alive" "pid=$XPRA_PID fitter=$FAKE_FITTER_PID"

# User-space $HOME/.local/share/xpra-html5/www auto-detection (when system dirs absent and OPAD_GUI_XPRA_HTML_DIR unset).
if [ ! -f /usr/share/xpra/www/index.html ] && [ ! -f /usr/share/xpra-html5/index.html ]; then
    rm -f "$MOCK_STATE/xpra.log"
    mkdir -p "${HOME}/.local/share/xpra-html5/www"
    printf '<html></html>\n' >"${HOME}/.local/share/xpra-html5/www/index.html"
    run PATH="${XPRA_PATH}" MOCK_XPRA_DELAY_SECS="0.1" OPAD_GUI_READY_TIMEOUT_SECS="5" \
        -- start --name xprahome --backend xpra -- /bin/sleep 30
    [ "$CODE" -eq 0 ] && grep -q "html=${HOME}/.local/share/xpra-html5/www$" "$MOCK_STATE/xpra.log" \
        && ok "auto-detects ~/.local/share/xpra-html5/www and passes --html=<abs_path>" \
        || bad "user-space xpra-html5 auto-detection" "code=$CODE err=$ERR log=$(cat "$MOCK_STATE/xpra.log" 2>/dev/null)"
    run PATH="${XPRA_PATH}" -- stop --name xprahome
    rm -rf "${HOME}/.local/share/xpra-html5"
fi

# P0-3 timeout: backend that never binds TCP fails cleanly and cleans up.
run PATH="${XPRA_PATH}" OPAD_GUI_XPRA_HTML_DIR="${WORK}/xpra-www" \
    MOCK_XPRA_NO_BIND="1" OPAD_GUI_READY_TIMEOUT_SECS="1" \
    -- start --name xprastuck --backend xpra -- /bin/sleep 30
[ "$CODE" -ne 0 ] && printf '%s' "$ERR" | grep -q "did not become ready" \
    && [ ! -d "${STATE}/xprastuck" ] \
    && ok "P0-3: stuck backend times out cleanly and cleans up session dir" \
    || bad "P0-3: stuck backend timeout" "code=$CODE err=$ERR"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
