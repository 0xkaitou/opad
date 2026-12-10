#!/usr/bin/env bash
# OPad host helper for per-user, loopback-only Linux GUI app streaming.
# MIT License. Requires no root, no systemd units, and no firewall changes.
#
# Usage:
#   host-gui-stream.sh start --name N [--backend selkies|kasm|xpra|novnc] [--size WxH] -- COMMAND...
#   host-gui-stream.sh stop --name N
#   host-gui-stream.sh status [--name N]
#   host-gui-stream.sh list
#   host-gui-stream.sh resize --name N --size WxH
#   host-gui-stream.sh clip-image --name N --file PATH
#
# clip-image puts a PNG on the session's X11 CLIPBOARD as image/png, so Ctrl+V in the streamed app pastes it.
# PATH must be a PNG under ~/.cache/opad-gui/ (the client uploads it there, mode 0600); it is moved into the
# session directory and the original removed. One clipboard holder runs per session: a new paste replaces it, it
# exits when another app takes the clipboard or after OPAD_GUI_CLIP_TTL_SECS, and stopping the session kills it.

set -euo pipefail

BIND_ADDR="${OPAD_GUI_BIND:-127.0.0.1}"
IDLE_TIMEOUT_SECS="${OPAD_GUI_IDLE_TIMEOUT_SECS:-600}"
REAP_POLL_SECS="${OPAD_GUI_REAP_POLL_SECS:-15}"
READY_TIMEOUT_SECS="${OPAD_GUI_READY_TIMEOUT_SECS:-10}"
CLIP_TTL_SECS="${OPAD_GUI_CLIP_TTL_SECS:-3600}"
CLIP_MAX_BYTES="${OPAD_GUI_CLIP_MAX_BYTES:-20971520}"
CLIP_PYTHON="${OPAD_GUI_PYTHON:-python3}"
CLIP_XCLIP="${OPAD_GUI_XCLIP:-xclip}"
RUNTIME_BASE="${XDG_RUNTIME_DIR:-/tmp/opad-runtime-$(id -u)}"
STATE_ROOT="${RUNTIME_BASE}/opad-gui"

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

ensure_loopback_bind() {
    local addr="$1"
    if [ "$addr" != "127.0.0.1" ]; then
        die "refusing non-loopback bind: ${addr} (only 127.0.0.1 is allowed)"
    fi
}

sanitize_name() {
    local raw="$1"
    local clean
    clean="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9_-]+/-/g; s/^-+//; s/-+$//' | cut -c1-48)"
    if [ -z "$clean" ]; then
        die "invalid session name"
    fi
    printf '%s' "$clean"
}

validate_size() {
    local size="$1"
    if ! printf '%s' "$size" | grep -Eq '^[0-9]{3,5}x[0-9]{3,5}$'; then
        die "invalid size '${size}' (expected WxH, e.g. 1280x800)"
    fi
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '%s' "$s"
}

generate_token() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex 16
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c 'import secrets; print(secrets.token_hex(16))'
    elif [ -r /dev/urandom ]; then
        od -An -tx1 -N16 /dev/urandom | tr -d ' \n'
        printf '\n'
    else
        die "unable to generate random session token"
    fi
}

pick_ephemeral_port() {
    if command -v python3 >/dev/null 2>&1; then
        python3 - <<'PY'
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.bind(("127.0.0.1", 0))
port = s.getsockname()[1]
s.close()
print(port)
PY
        return 0
    fi
    # Fallback without python3: scan random ports in the IANA ephemeral range.
    local i candidate
    for i in $(seq 1 64); do
        candidate=$(( 49152 + (RANDOM % 11000) ))
        if command -v ss >/dev/null 2>&1; then
            if ! ss -ltn 2>/dev/null | grep -Eq ":${candidate}[[:space:]]"; then
                printf '%s\n' "$candidate"
                return 0
            fi
        else
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    die "could not allocate free loopback port"
}

pick_free_display() {
    local d
    for d in $(seq 50 199); do
        if [ ! -e "/tmp/.X${d}-lock" ] && [ ! -S "/tmp/.X11-unix/X${d}" ]; then
            printf ':%s' "$d"
            return 0
        fi
    done
    die "no free X display number available"
}

find_novnc_web_dir() {
    if [ -n "${OPAD_GUI_NOVNC_WEB:-}" ] && [ -d "${OPAD_GUI_NOVNC_WEB}" ]; then
        printf '%s' "${OPAD_GUI_NOVNC_WEB}"
        return 0
    fi
    local candidate
    for candidate in /usr/share/webapps/novnc /usr/share/novnc /usr/local/share/novnc; do
        if [ -d "$candidate" ]; then
            printf '%s' "$candidate"
            return 0
        fi
    done
    return 1
}

find_xpra_html_dir() {
    if [ -n "${OPAD_GUI_XPRA_HTML_DIR:-}" ]; then
        if [ -f "${OPAD_GUI_XPRA_HTML_DIR}/index.html" ]; then
            printf '%s' "$(cd "${OPAD_GUI_XPRA_HTML_DIR}" && pwd -P)"
            return 0
        fi
        return 1
    fi
    local candidate
    for candidate in \
        /usr/share/xpra/www \
        /usr/share/xpra-html5 \
        "${HOME}/.local/share/xpra-html5/www" \
        "${HOME}/.local/share/xpra-html5"; do
        if [ -f "${candidate}/index.html" ]; then
            printf '%s' "$(cd "$candidate" && pwd -P)"
            return 0
        fi
    done
    return 1
}

backend_available() {
    local backend="$1"
    case "$backend" in
        selkies)
            command -v selkies-gstreamer >/dev/null 2>&1
            ;;
        kasm)
            command -v kasmvncserver >/dev/null 2>&1
            ;;
        xpra)
            command -v xpra >/dev/null 2>&1 && find_xpra_html_dir >/dev/null 2>&1
            ;;
        novnc)
            command -v websockify >/dev/null 2>&1 && \
                (command -v x11vnc >/dev/null 2>&1 || command -v Xvnc >/dev/null 2>&1) && \
                find_novnc_web_dir >/dev/null 2>&1
            ;;
        *)
            return 1
            ;;
    esac
}

install_hint() {
    if command -v xpra >/dev/null 2>&1 && ! find_xpra_html_dir >/dev/null 2>&1; then
        printf 'no streaming backend installed on host (xpra found without html5 web root) — install: sudo pacman -S xpra xorg-server-xvfb && yay -S xpra-html5 (or place xpra-html5 in ~/.local/share/xpra-html5/www) | yay -S kasmvncserver-bin | sudo pacman -S x11vnc websockify novnc xorg-server-xvfb'
        return 0
    fi
    printf 'no streaming backend installed on host — install one: sudo pacman -S xpra xorg-server-xvfb && yay -S xpra-html5 (or ~/.local/share/xpra-html5/www) | yay -S kasmvncserver-bin | sudo pacman -S x11vnc websockify novnc xorg-server-xvfb'
}

select_backend() {
    local requested="${1:-}"
    if [ -n "$requested" ]; then
        case "$requested" in
            selkies|kasm|xpra|novnc) ;;
            *) die "unknown backend '${requested}' (expected selkies, kasm, xpra, or novnc)" ;;
        esac
        if ! backend_available "$requested"; then
            die "$(install_hint) (requested backend '${requested}' not found)"
        fi
        printf '%s' "$requested"
        return 0
    fi
    local candidate
    for candidate in selkies kasm xpra novnc; do
        if backend_available "$candidate"; then
            printf '%s' "$candidate"
            return 0
        fi
    done
    die "$(install_hint)"
}

pid_alive() {
    local pid="$1"
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

read_pid_file() {
    local file="$1"
    if [ -f "$file" ]; then
        tr -dc '0-9' <"$file"
    fi
}

kill_pid_safely() {
    local pid="$1"
    if ! pid_alive "$pid"; then
        return 0
    fi
    kill "$pid" 2>/dev/null || true
    local i
    for i in 1 2 3 4 5; do
        if ! pid_alive "$pid"; then
            return 0
        fi
        sleep 0.1
    done
    kill -9 "$pid" 2>/dev/null || true
}

verify_port_loopback_only() {
    local port="$1"
    local line addr
    if command -v ss >/dev/null 2>&1; then
        local listeners
        listeners="$(ss -H -ltn "sport = :${port}" 2>/dev/null || true)"
        if [ -n "$listeners" ]; then
            while IFS= read -r line; do
                [ -z "$line" ] && continue
                addr="$(printf '%s\n' "$line" | awk '{print $4}')"
                case "$addr" in
                    127.0.0.1:"$port") ;;
                    *)
                        return 1
                        ;;
                esac
            done <<EOF
$listeners
EOF
        fi
        return 0
    fi
    if command -v lsof >/dev/null 2>&1; then
        local lsof_out
        lsof_out="$(lsof -nP -iTCP:"${port}" -sTCP:LISTEN 2>/dev/null | tail -n +2 || true)"
        if [ -n "$lsof_out" ]; then
            while IFS= read -r line; do
                [ -z "$line" ] && continue
                case "$line" in
                    *"127.0.0.1:${port}"*) ;;
                    *)
                        return 1
                        ;;
                esac
            done <<EOF
$lsof_out
EOF
        fi
        return 0
    fi
    return 0
}

has_active_clients() {
    local port="$1"
    if command -v ss >/dev/null 2>&1; then
        local count
        count="$(ss -H -tn state established "( sport = :${port} )" 2>/dev/null | wc -l | tr -d ' ')"
        [ "${count:-0}" -gt 0 ]
        return $?
    fi
    if command -v lsof >/dev/null 2>&1; then
        local count
        count="$(lsof -nP -iTCP:"${port}" -sTCP:ESTABLISHED 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')"
        [ "${count:-0}" -gt 0 ]
        return $?
    fi
    return 1
}

session_is_alive() {
    local dir="$1"
    [ -d "$dir" ] || return 1
    local bpid apid
    bpid="$(read_pid_file "${dir}/backend.pid")"
    apid="$(read_pid_file "${dir}/app.pid")"
    if [ -n "$bpid" ] && pid_alive "$bpid"; then
        if [ -z "$apid" ] || pid_alive "$apid"; then
            return 0
        fi
    fi
    return 1
}

port_is_ready() {
    local port="$1"
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$port" <<'PY' >/dev/null 2>&1
import socket, sys
port = int(sys.argv[1])
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.settimeout(0.2)
try:
    s.connect(("127.0.0.1", port))
    sys.exit(0)
except OSError:
    sys.exit(1)
finally:
    s.close()
PY
        return $?
    fi
    if command -v ss >/dev/null 2>&1; then
        ss -H -ltn "sport = :${port}" 2>/dev/null | grep -q "127.0.0.1:${port}"
        return $?
    fi
    if command -v nc >/dev/null 2>&1; then
        nc -z 127.0.0.1 "$port" >/dev/null 2>&1
        return $?
    fi
    return 0
}

wait_for_backend_ready() {
    local dir="$1"
    local port="$2"
    local backend="$3"
    local log="${dir}/log"
    local bpid
    bpid="$(read_pid_file "${dir}/backend.pid")"

    local timeout_secs="${READY_TIMEOUT_SECS:-10}"
    local max_checks=$(( timeout_secs * 10 ))
    if [ "$max_checks" -lt 1 ]; then
        max_checks=1
    fi

    local i=0
    while [ "$i" -lt "$max_checks" ]; do
        if [ -n "$bpid" ] && ! pid_alive "$bpid"; then
            local tail_err
            tail_err="$(tail -n 1 "$log" 2>/dev/null || true)"
            cleanup_session_dir "$dir"
            die "streaming backend '${backend}' exited immediately${tail_err:+: ${tail_err}}"
        fi
        if port_is_ready "$port"; then
            return 0
        fi
        sleep 0.1
        i=$(( i + 1 ))
    done

    if [ -n "$bpid" ] && ! pid_alive "$bpid"; then
        local tail_err
        tail_err="$(tail -n 1 "$log" 2>/dev/null || true)"
        cleanup_session_dir "$dir"
        die "streaming backend '${backend}' exited immediately${tail_err:+: ${tail_err}}"
    fi
    if ! port_is_ready "$port"; then
        local tail_err
        tail_err="$(tail -n 1 "$log" 2>/dev/null || true)"
        cleanup_session_dir "$dir"
        die "streaming backend '${backend}' did not become ready on 127.0.0.1:${port} within ${timeout_secs}s${tail_err:+: ${tail_err}}"
    fi
}

cleanup_session_dir() {
    local dir="$1"
    local skip_reaper="${2:-0}"
    [ -d "$dir" ] || return 0
    local rpid apid bpid dpid vpid cpid fpid backend display
    rpid="$(read_pid_file "${dir}/reaper.pid")"
    fpid="$(read_pid_file "${dir}/fitter.pid")"
    cpid="$(read_pid_file "${dir}/clip.pid")"
    apid="$(read_pid_file "${dir}/app.pid")"
    bpid="$(read_pid_file "${dir}/backend.pid")"
    dpid="$(read_pid_file "${dir}/display.pid")"
    vpid="$(read_pid_file "${dir}/vnc.pid")"
    backend="$(cat "${dir}/backend" 2>/dev/null || true)"
    display="$(cat "${dir}/display" 2>/dev/null || true)"

    if [ "$skip_reaper" != "1" ] && [ -n "$rpid" ]; then
        kill_pid_safely "$rpid"
    fi
    if [ -n "$fpid" ]; then kill_pid_safely "$fpid"; fi
    if [ -n "$cpid" ]; then kill_pid_safely "$cpid"; fi
    if [ -n "$apid" ]; then kill_pid_safely "$apid"; fi
    if [ "$backend" = "xpra" ] && [ -n "$display" ] && command -v xpra >/dev/null 2>&1; then
        xpra stop "$display" >/dev/null 2>&1 || true
        if [ -n "$bpid" ]; then
            local i
            for i in 1 2 3 4 5 6 7 8 9 10; do
                if ! pid_alive "$bpid"; then
                    break
                fi
                sleep 0.1
            done
        fi
    fi
    if [ -n "$bpid" ]; then kill_pid_safely "$bpid"; fi
    if [ -n "$vpid" ]; then kill_pid_safely "$vpid"; fi
    if [ -n "$dpid" ]; then kill_pid_safely "$dpid"; fi
    rm -rf "$dir"
}

spawn_reaper() {
    local dir="$1"
    local port="$2"
    local idle_limit="$IDLE_TIMEOUT_SECS"
    local poll="$REAP_POLL_SECS"
    (
        set +e
        local idle_secs=0
        local apid bpid
        while [ -d "$dir" ]; do
            sleep "$poll"
            [ -d "$dir" ] || exit 0
            bpid="$(read_pid_file "${dir}/backend.pid")"
            apid="$(read_pid_file "${dir}/app.pid")"
            if [ -n "$bpid" ] && ! pid_alive "$bpid"; then
                cleanup_session_dir "$dir" 1
                exit 0
            fi
            if [ -n "$apid" ] && ! pid_alive "$apid"; then
                cleanup_session_dir "$dir" 1
                exit 0
            fi
            if has_active_clients "$port"; then
                idle_secs=0
            else
                idle_secs=$(( idle_secs + poll ))
                if [ "$idle_secs" -ge "$idle_limit" ]; then
                    cleanup_session_dir "$dir" 1
                    exit 0
                fi
            fi
        done
    ) </dev/null >/dev/null 2>&1 &
    printf '%s\n' "$!" >"${dir}/reaper.pid"
}

start_virtual_display() {
    local dir="$1"
    local size="$2"
    local display="$3"
    local log="${dir}/log"
    if command -v Xvfb >/dev/null 2>&1; then
        Xvfb "$display" -screen 0 "${size}x24" -nolisten tcp -ac </dev/null >>"$log" 2>&1 &
        printf '%s\n' "$!" >"${dir}/display.pid"
        sleep 0.2
        return 0
    fi
    return 1
}

start_x11_window_fitter() {
    local dir="$1"
    local display="$2"
    command -v python3 >/dev/null 2>&1 || return 0
    local bpid
    bpid="$(read_pid_file "${dir}/backend.pid")"
    python3 - "$display" "${bpid:-0}" "$dir" </dev/null >/dev/null 2>&1 <<'PY' &
import ctypes
import os
import sys
import time

display_name = sys.argv[1]
backend_pid = int(sys.argv[2]) if sys.argv[2].isdigit() else 0
session_dir = sys.argv[3]

def backend_alive():
    if not os.path.isdir(session_dir):
        return False
    if backend_pid <= 0:
        return True
    try:
        os.kill(backend_pid, 0)
        return True
    except OSError:
        return False

try:
    x11 = ctypes.CDLL("libX11.so.6")
except OSError:
    sys.exit(0)

class XWindowAttributes(ctypes.Structure):
    _fields_ = [
        ("x", ctypes.c_int), ("y", ctypes.c_int),
        ("width", ctypes.c_int), ("height", ctypes.c_int),
        ("border_width", ctypes.c_int), ("depth", ctypes.c_int),
        ("visual", ctypes.c_void_p), ("root", ctypes.c_ulong),
        ("c_class", ctypes.c_int), ("bit_gravity", ctypes.c_int),
        ("win_gravity", ctypes.c_int), ("backing_store", ctypes.c_int),
        ("backing_planes", ctypes.c_ulong), ("backing_pixel", ctypes.c_ulong),
        ("save_under", ctypes.c_int), ("colormap", ctypes.c_ulong),
        ("map_installed", ctypes.c_int), ("map_state", ctypes.c_int),
        ("all_event_masks", ctypes.c_long), ("your_event_mask", ctypes.c_long),
        ("do_not_propagate_mask", ctypes.c_long), ("override_redirect", ctypes.c_int),
        ("screen", ctypes.c_void_p),
    ]

XErrorHandler = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)
XIOErrorHandler = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p)

def _on_x_error(_dpy, _ev):
    return 0

def _on_x_io_error(_dpy):
    os._exit(0)

err_cb = XErrorHandler(_on_x_error)
io_err_cb = XIOErrorHandler(_on_x_io_error)

x11.XSetErrorHandler.argtypes = [XErrorHandler]
x11.XSetErrorHandler.restype = ctypes.c_void_p
x11.XSetIOErrorHandler.argtypes = [XIOErrorHandler]
x11.XSetIOErrorHandler.restype = ctypes.c_void_p
x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
x11.XOpenDisplay.restype = ctypes.c_void_p
x11.XCloseDisplay.argtypes = [ctypes.c_void_p]
x11.XDefaultRootWindow.argtypes = [ctypes.c_void_p]
x11.XDefaultRootWindow.restype = ctypes.c_ulong
x11.XGetWindowAttributes.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(XWindowAttributes)]
x11.XGetWindowAttributes.restype = ctypes.c_int
x11.XQueryTree.argtypes = [
    ctypes.c_void_p, ctypes.c_ulong,
    ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_ulong),
    ctypes.POINTER(ctypes.POINTER(ctypes.c_ulong)), ctypes.POINTER(ctypes.c_uint),
]
x11.XQueryTree.restype = ctypes.c_int
x11.XGetTransientForHint.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(ctypes.c_ulong)]
x11.XGetTransientForHint.restype = ctypes.c_int
x11.XSetWindowBorderWidth.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_uint]
x11.XMoveResizeWindow.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_int, ctypes.c_int, ctypes.c_uint, ctypes.c_uint]
x11.XGetInputFocus.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_int)]
x11.XSetInputFocus.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_int, ctypes.c_ulong]
x11.XFree.argtypes = [ctypes.c_void_p]
x11.XFlush.argtypes = [ctypes.c_void_p]

x11.XSetErrorHandler(err_cb)
x11.XSetIOErrorHandler(io_err_cb)

dpy = None
for _ in range(40):
    if not backend_alive():
        sys.exit(0)
    dpy = x11.XOpenDisplay(display_name.encode("utf-8"))
    if dpy:
        break
    time.sleep(0.25)

if not dpy:
    sys.exit(0)

IS_VIEWABLE = 2
REVERT_TO_PARENT = 2
CURRENT_TIME = 0

try:
    root = x11.XDefaultRootWindow(dpy)
    rattr = XWindowAttributes()
    attr = XWindowAttributes()
    root_ret = ctypes.c_ulong()
    parent_ret = ctypes.c_ulong()
    children = ctypes.POINTER(ctypes.c_ulong)()
    n_children = ctypes.c_uint()
    transient = ctypes.c_ulong()
    focus = ctypes.c_ulong()
    revert = ctypes.c_int()

    while backend_alive():
        changed = False
        if x11.XGetWindowAttributes(dpy, root, ctypes.byref(rattr)) and rattr.width > 0 and rattr.height > 0:
            rw, rh = rattr.width, rattr.height
            children = ctypes.POINTER(ctypes.c_ulong)()
            n_children = ctypes.c_uint(0)
            if x11.XQueryTree(dpy, root, ctypes.byref(root_ret), ctypes.byref(parent_ret), ctypes.byref(children), ctypes.byref(n_children)):
                top_normal = 0
                try:
                    for idx in range(n_children.value):
                        w = children[idx]
                        if not x11.XGetWindowAttributes(dpy, w, ctypes.byref(attr)):
                            continue
                        if attr.map_state != IS_VIEWABLE or attr.override_redirect != 0:
                            continue
                        transient.value = 0
                        if x11.XGetTransientForHint(dpy, w, ctypes.byref(transient)) and transient.value != 0:
                            continue
                        top_normal = w
                        if attr.border_width != 0:
                            x11.XSetWindowBorderWidth(dpy, w, 0)
                            changed = True
                        if attr.x != 0 or attr.y != 0 or attr.width != rw or attr.height != rh:
                            x11.XMoveResizeWindow(dpy, w, 0, 0, rw, rh)
                            changed = True
                finally:
                    if children:
                        x11.XFree(children)
                if top_normal:
                    focus.value = 0
                    x11.XGetInputFocus(dpy, ctypes.byref(focus), ctypes.byref(revert))
                    if focus.value in (0, 1, root):
                        x11.XSetInputFocus(dpy, top_normal, REVERT_TO_PARENT, CURRENT_TIME)
                        changed = True
            if changed:
                x11.XFlush(dpy)
        time.sleep(0.25)
finally:
    x11.XCloseDisplay(dpy)
PY
    printf '%s\n' "$!" >"${dir}/fitter.pid"
}

cmd_start() {
    local raw_name=""
    local requested_backend=""
    local size="1280x800"

    while [ $# -gt 0 ]; do
        case "$1" in
            --name)
                shift
                [ $# -gt 0 ] || die "--name requires a value"
                raw_name="$1"
                shift
                ;;
            --backend)
                shift
                [ $# -gt 0 ] || die "--backend requires a value"
                requested_backend="$1"
                shift
                ;;
            --size)
                shift
                [ $# -gt 0 ] || die "--size requires a value"
                size="$1"
                shift
                ;;
            --bind)
                shift
                [ $# -gt 0 ] || die "--bind requires a value"
                BIND_ADDR="$1"
                shift
                ;;
            --)
                shift
                break
                ;;
            *)
                die "unknown option for start: $1"
                ;;
        esac
    done

    ensure_loopback_bind "$BIND_ADDR"
    validate_size "$size"

    if [ $# -eq 0 ]; then
        die "start requires a command after --"
    fi
    if [ -z "$raw_name" ]; then
        raw_name="$1"
    fi

    local name
    name="$(sanitize_name "$raw_name")"
    mkdir -p "$STATE_ROOT"
    chmod 0700 "$STATE_ROOT"

    local dir="${STATE_ROOT}/${name}"

    # Reattach if the session is already running.
    if session_is_alive "$dir" && [ -f "${dir}/port" ] && [ -f "${dir}/token" ] && [ -f "${dir}/backend" ]; then
        local existing_port existing_token existing_backend
        existing_port="$(cat "${dir}/port")"
        existing_token="$(cat "${dir}/token")"
        existing_backend="$(cat "${dir}/backend")"
        if ! verify_port_loopback_only "$existing_port"; then
            cleanup_session_dir "$dir"
            die "refusing non-loopback bind"
        fi
        printf '{"port":%s,"token":"%s","backend":"%s","reattached":true}\n' \
            "$existing_port" "$(json_escape "$existing_token")" "$(json_escape "$existing_backend")"
        return 0
    fi

    # Clean up stale state directory before starting fresh.
    if [ -d "$dir" ]; then
        cleanup_session_dir "$dir"
    fi

    local backend
    backend="$(select_backend "$requested_backend")"

    local port token display
    port="$(pick_ephemeral_port)"
    token="$(generate_token)"
    display="$(pick_free_display)"

    mkdir -p "$dir"
    chmod 0700 "$dir"
    (umask 0177 && printf '%s' "$token" >"${dir}/token")
    chmod 0600 "${dir}/token"
    printf '%s' "$port" >"${dir}/port"
    printf '%s' "$backend" >"${dir}/backend"
    printf '%s' "$display" >"${dir}/display"
    printf '%s' "$*" >"${dir}/command"
    printf '%s' "$size" >"${dir}/size"

    local log="${dir}/log"
    : >"$log"

    case "$backend" in
        selkies)
            start_virtual_display "$dir" "$size" "$display" || true
            DISPLAY="$display" selkies-gstreamer \
                --addr 127.0.0.1 \
                --port "$port" \
                --enable_basic_auth true \
                --basic_auth_password "$token" \
                </dev/null >>"$log" 2>&1 &
            printf '%s\n' "$!" >"${dir}/backend.pid"
            env -u WAYLAND_DISPLAY -u XDG_SESSION_TYPE \
                GDK_BACKEND=x11 QT_QPA_PLATFORM=xcb \
                DISPLAY="$display" "$@" </dev/null >>"$log" 2>&1 &
            printf '%s\n' "$!" >"${dir}/app.pid"
            ;;
        kasm)
            kasmvncserver "$display" \
                -interface 127.0.0.1 \
                -websocketPort "$port" \
                -geometry "$size" \
                -localhost yes \
                -SecurityTypes None \
                </dev/null >>"$log" 2>&1 &
            printf '%s\n' "$!" >"${dir}/backend.pid"
            sleep 0.2
            env -u WAYLAND_DISPLAY -u XDG_SESSION_TYPE \
                GDK_BACKEND=x11 QT_QPA_PLATFORM=xcb \
                DISPLAY="$display" "$@" </dev/null >>"$log" 2>&1 &
            printf '%s\n' "$!" >"${dir}/app.pid"
            ;;
        xpra)
            local xpra_html_dir
            xpra_html_dir="$(find_xpra_html_dir)"
            env -u WAYLAND_DISPLAY -u XDG_SESSION_TYPE \
                GDK_BACKEND=x11 QT_QPA_PLATFORM=xcb \
                SKIKO_RENDER_API="${SKIKO_RENDER_API:-SOFTWARE}" \
                xpra start-desktop "$display" \
                --bind-tcp="127.0.0.1:${port}" \
                --html="${xpra_html_dir}" \
                --resize-display="${size}" \
                --desktop-scaling=off \
                --pings=0 \
                --dpi=96 \
                --forward-xdg-open=yes \
                --open-url=yes \
                --daemon=no \
                --mdns=no \
                --auth="file:filename=${dir}/token" \
                --exit-with-children=yes \
                --start-child="$*" \
                </dev/null >>"$log" 2>&1 &
            printf '%s\n' "$!" >"${dir}/backend.pid"
            ;;
        novnc)
            local vnc_port web_dir
            vnc_port="$(pick_ephemeral_port)"
            web_dir="$(find_novnc_web_dir)"
            if command -v x11vnc >/dev/null 2>&1; then
                start_virtual_display "$dir" "$size" "$display" || true
                x11vnc -display "$display" \
                    -listen 127.0.0.1 \
                    -rfbport "$vnc_port" \
                    -passwdfile "${dir}/token" \
                    -forever -shared -localhost \
                    </dev/null >>"$log" 2>&1 &
                printf '%s\n' "$!" >"${dir}/vnc.pid"
            else
                Xvnc "$display" \
                    -interface 127.0.0.1 \
                    -rfbport "$vnc_port" \
                    -geometry "$size" \
                    -localhost \
                    -SecurityTypes VncAuth \
                    -PasswordFile "${dir}/token" \
                    </dev/null >>"$log" 2>&1 &
                printf '%s\n' "$!" >"${dir}/vnc.pid"
            fi
            websockify --web="$web_dir" "127.0.0.1:${port}" "127.0.0.1:${vnc_port}" \
                </dev/null >>"$log" 2>&1 &
            printf '%s\n' "$!" >"${dir}/backend.pid"
            env -u WAYLAND_DISPLAY -u XDG_SESSION_TYPE \
                GDK_BACKEND=x11 QT_QPA_PLATFORM=xcb \
                DISPLAY="$display" "$@" </dev/null >>"$log" 2>&1 &
            printf '%s\n' "$!" >"${dir}/app.pid"
            ;;
    esac

    # Wait until the backend accepts TCP connections on 127.0.0.1:port (or exits early).
    wait_for_backend_ready "$dir" "$port" "$backend"

    if ! verify_port_loopback_only "$port"; then
        cleanup_session_dir "$dir"
        die "refusing non-loopback bind"
    fi

    if [ "$backend" = "xpra" ]; then
        start_x11_window_fitter "$dir" "$display"
    fi

    spawn_reaper "$dir" "$port"

    printf '{"port":%s,"token":"%s","backend":"%s"}\n' \
        "$port" "$(json_escape "$token")" "$(json_escape "$backend")"
}

cmd_stop() {
    local raw_name=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --name)
                shift
                [ $# -gt 0 ] || die "--name requires a value"
                raw_name="$1"
                shift
                ;;
            *)
                die "unknown option for stop: $1"
                ;;
        esac
    done
    [ -n "$raw_name" ] || die "stop requires --name"
    local name
    name="$(sanitize_name "$raw_name")"
    cleanup_session_dir "${STATE_ROOT}/${name}"
}

cmd_resize() {
    local raw_name=""
    local size=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --name)
                shift
                [ $# -gt 0 ] || die "--name requires a value"
                raw_name="$1"
                shift
                ;;
            --size)
                shift
                [ $# -gt 0 ] || die "--size requires a value"
                size="$1"
                shift
                ;;
            *)
                die "unknown option for resize: $1"
                ;;
        esac
    done
    [ -n "$raw_name" ] || die "resize requires --name"
    [ -n "$size" ] || die "resize requires --size"
    validate_size "$size"
    local name dir display
    name="$(sanitize_name "$raw_name")"
    dir="${STATE_ROOT}/${name}"
    if session_is_alive "$dir" && [ -f "${dir}/display" ]; then
        display="$(cat "${dir}/display")"
        printf '%s' "$size" >"${dir}/size"
        if command -v xrandr >/dev/null 2>&1; then
            DISPLAY="$display" xrandr --fb "$size" >/dev/null 2>&1 || true
        fi
    fi
}

cmd_status() {
    local filter_name=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --name)
                shift
                [ $# -gt 0 ] || die "--name requires a value"
                filter_name="$(sanitize_name "$1")"
                shift
                ;;
            *)
                die "unknown option for status: $1"
                ;;
        esac
    done

    printf '['
    local first=1
    if [ -d "$STATE_ROOT" ]; then
        local dir name port backend pid command running
        for dir in "${STATE_ROOT}"/*; do
            [ -d "$dir" ] || continue
            name="$(basename "$dir")"
            if [ -n "$filter_name" ] && [ "$name" != "$filter_name" ]; then
                continue
            fi
            if ! session_is_alive "$dir"; then
                cleanup_session_dir "$dir"
                continue
            fi
            port="$(cat "${dir}/port" 2>/dev/null || printf '0')"
            backend="$(cat "${dir}/backend" 2>/dev/null || printf 'xpra')"
            pid="$(read_pid_file "${dir}/backend.pid")"
            command="$(cat "${dir}/command" 2>/dev/null || printf '')"
            running="true"
            if [ "$first" -eq 0 ]; then printf ','; fi
            first=0
            printf '{"name":"%s","port":%s,"backend":"%s","pid":%s,"command":"%s","running":%s}' \
                "$(json_escape "$name")" \
                "$port" \
                "$(json_escape "$backend")" \
                "${pid:-0}" \
                "$(json_escape "$command")" \
                "$running"
        done
    fi
    printf ']\n'
}

cmd_list() {
    if [ ! -d "$STATE_ROOT" ]; then
        return 0
    fi
    local dir name port backend pid command
    for dir in "${STATE_ROOT}"/*; do
        [ -d "$dir" ] || continue
        name="$(basename "$dir")"
        if ! session_is_alive "$dir"; then
            cleanup_session_dir "$dir"
            continue
        fi
        port="$(cat "${dir}/port" 2>/dev/null || printf '0')"
        backend="$(cat "${dir}/backend" 2>/dev/null || printf 'xpra')"
        pid="$(read_pid_file "${dir}/backend.pid")"
        command="$(cat "${dir}/command" 2>/dev/null || printf '')"
        printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$backend" "$port" "${pid:-0}" "$command"
    done
}

# GTK 3 clipboard holder (PyGObject ships with xpra): owns CLIPBOARD as image/png until another owner takes it or
# the TTL passes. argv: PNG path, ready-file path, TTL seconds.
CLIP_GTK_HELPER='
import sys
import gi
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gtk, Gdk, GdkPixbuf, GLib
path, ready, ttl = sys.argv[1], sys.argv[2], int(sys.argv[3])
pixbuf = GdkPixbuf.Pixbuf.new_from_file(path)
board = Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD)
seen = {"ours": False}
def changed(_board, _event):
    if seen["ours"]:
        Gtk.main_quit()
    seen["ours"] = True
board.connect("owner-change", changed)
board.set_image(pixbuf)
board.store()
open(ready, "w").write("ok")
GLib.timeout_add_seconds(ttl, Gtk.main_quit)
Gtk.main()
'

file_size() {
    wc -c <"$1" | tr -d ' '
}

is_png() {
    [ "$(head -c 8 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "89504e470d0a1a0a" ]
}

# Absolute, symlink-free path of an existing file, or nothing.
resolve_file() {
    local path="$1" parent
    parent="$(cd "$(dirname -- "$path")" 2>/dev/null && pwd -P)" || return 1
    printf '%s/%s' "$parent" "$(basename -- "$path")"
}

cmd_clip_image() {
    local raw_name="" file=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --name)
                shift
                [ $# -gt 0 ] || die "--name requires a value"
                raw_name="$1"
                shift
                ;;
            --file)
                shift
                [ $# -gt 0 ] || die "--file requires a value"
                file="$1"
                shift
                ;;
            *)
                die "unknown option for clip-image: $1"
                ;;
        esac
    done
    [ -n "$raw_name" ] || die "clip-image requires --name"
    [ -n "$file" ] || die "clip-image requires --file"
    local name dir display
    name="$(sanitize_name "$raw_name")"
    dir="${STATE_ROOT}/${name}"
    session_is_alive "$dir" && [ -f "${dir}/display" ] || die "no running session '${name}'"
    display="$(cat "${dir}/display")"

    [ ! -L "$file" ] || die "refusing symlinked clip file"
    [ -f "$file" ] || die "clip file not found: ${file}"
    local resolved allowed
    resolved="$(resolve_file "$file")" || die "clip file not found: ${file}"
    allowed="$(cd "${HOME}" && pwd -P)/.cache/opad-gui/"
    case "$resolved" in
        "$allowed"*) ;;
        *) die "refusing clip file outside ~/.cache/opad-gui/" ;;
    esac
    case "$resolved" in
        *.png) ;;
        *) die "clip file must be a .png" ;;
    esac
    local size
    size="$(file_size "$resolved")"
    [ "${size:-0}" -gt 0 ] || die "clip file is empty"
    [ "$size" -le "$CLIP_MAX_BYTES" ] || die "clip file is larger than ${CLIP_MAX_BYTES} bytes"
    is_png "$resolved" || die "clip file is not a PNG"

    # One holder per session: the new image replaces the last one.
    local old
    old="$(read_pid_file "${dir}/clip.pid")"
    if [ -n "$old" ]; then kill_pid_safely "$old"; fi
    rm -f "${dir}/clip.pid" "${dir}/clip.ready"
    local held="${dir}/clip.png"
    (umask 0177 && cp -- "$resolved" "$held")
    chmod 0600 "$held"
    rm -f -- "$resolved"

    local ttl_cmd=()
    if command -v timeout >/dev/null 2>&1; then ttl_cmd=(timeout "$CLIP_TTL_SECS"); fi
    local i
    if command -v "$CLIP_XCLIP" >/dev/null 2>&1; then
        # -quiet keeps xclip in the foreground, so its pid is the holder's; it exits when another owner takes over.
        DISPLAY="$display" ${ttl_cmd[@]+"${ttl_cmd[@]}"} "$CLIP_XCLIP" -quiet -selection clipboard -t image/png -i "$held" \
            </dev/null >>"${dir}/log" 2>&1 &
        printf '%s\n' "$!" >"${dir}/clip.pid"
        for i in $(seq 1 30); do
            if DISPLAY="$display" "$CLIP_XCLIP" -selection clipboard -t TARGETS -o 2>/dev/null | grep -qx 'image/png'; then
                printf 'ok\n'
                return 0
            fi
            pid_alive "$(read_pid_file "${dir}/clip.pid")" || break
            sleep 0.1
        done
        kill_pid_safely "$(read_pid_file "${dir}/clip.pid")"
        rm -f "${dir}/clip.pid"
        die "xclip could not take the clipboard on ${display}"
    fi
    if command -v "$CLIP_PYTHON" >/dev/null 2>&1 && "$CLIP_PYTHON" -c 'import gi; gi.require_version("Gtk", "3.0")' >/dev/null 2>&1; then
        DISPLAY="$display" ${ttl_cmd[@]+"${ttl_cmd[@]}"} "$CLIP_PYTHON" -c "$CLIP_GTK_HELPER" "$held" "${dir}/clip.ready" "$CLIP_TTL_SECS" \
            </dev/null >>"${dir}/log" 2>&1 &
        printf '%s\n' "$!" >"${dir}/clip.pid"
        for i in $(seq 1 50); do
            if [ -f "${dir}/clip.ready" ]; then
                printf 'ok\n'
                return 0
            fi
            pid_alive "$(read_pid_file "${dir}/clip.pid")" || break
            sleep 0.1
        done
        kill_pid_safely "$(read_pid_file "${dir}/clip.pid")"
        rm -f "${dir}/clip.pid"
        die "the GTK clipboard helper could not take the clipboard on ${display}"
    fi
    die "clip-image needs xclip or python3 with GTK 3 (PyGObject) on the host"
}

usage() {
    cat >&2 <<'EOF'
Usage:
  host-gui-stream.sh start --name N [--backend selkies|kasm|xpra|novnc] [--size WxH] -- COMMAND...
  host-gui-stream.sh stop --name N
  host-gui-stream.sh status [--name N]
  host-gui-stream.sh list
  host-gui-stream.sh resize --name N --size WxH
  host-gui-stream.sh clip-image --name N --file PATH
EOF
    exit 2
}

main() {
    [ $# -gt 0 ] || usage
    local subcmd="$1"
    shift
    case "$subcmd" in
        start) cmd_start "$@" ;;
        stop) cmd_stop "$@" ;;
        status) cmd_status "$@" ;;
        list) cmd_list "$@" ;;
        resize) cmd_resize "$@" ;;
        clip-image) cmd_clip_image "$@" ;;
        -h|--help) usage ;;
        *) die "unknown subcommand: $subcmd" ;;
    esac
}

main "$@"
