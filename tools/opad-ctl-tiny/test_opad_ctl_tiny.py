#!/usr/bin/env python3
"""Automated unit & HTTP/1.1 Keep-Alive test suite for tools/opad-ctl-tiny/opad-ctl.c."""

import http.server
import json
import os
import socketserver
import subprocess
import tempfile
import threading
import unittest
import urllib.parse


SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
BUILD_SH = os.path.join(SCRIPT_DIR, "build.sh")


class TrackingHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, server_address, RequestHandlerClass):
        super().__init__(server_address, RequestHandlerClass)
        self.lock = threading.Lock()
        self.connections_accepted = 0
        self.requests = []
        self.next_status = 200
        self.chunked_next = False
        self.png_bytes = b"\x89PNG\r\n\x1a\nMOCKPNGDATA1234567890"
        self.current_etag = '"etag-shot-v1"'

    def get_request(self):
        conn, addr = super().get_request()
        with self.lock:
            self.connections_accepted += 1
        return conn, addr


class MockControlHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        pass

    def _record_and_reply(self, method):
        cl = int(self.headers.get("Content-Length", "0"))
        raw_body = self.rfile.read(cl) if cl > 0 else b""
        parsed_body = None
        if raw_body:
            try:
                parsed_body = json.loads(raw_body.decode("utf-8"))
            except ValueError:
                parsed_body = raw_body.decode("utf-8", errors="replace")

        parsed_url = urllib.parse.urlsplit(self.path)
        rec = {
            "method": method,
            "path": parsed_url.path,
            "query": urllib.parse.parse_qs(parsed_url.query),
            "headers": {k.lower(): v for k, v in self.headers.items()},
            "body": parsed_body,
        }
        with self.server.lock:
            self.server.requests.append(rec)
            status_override = self.server.next_status
            self.server.next_status = 200
            use_chunked = self.server.chunked_next
            self.server.chunked_next = False

        if status_override != 200:
            payload = json.dumps({"ok": False, "error": "forced", "code": status_override}).encode()
            self.send_response(status_override)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Connection", "keep-alive")
            self.end_headers()
            self.wfile.write(payload)
            return

        if parsed_url.path in ("/v1/screenshot", "/v1/bg/screen"):
            inm = self.headers.get("If-None-Match")
            if inm and inm.strip() == self.server.current_etag:
                self.send_response(304)
                self.send_header("ETag", self.server.current_etag)
                self.send_header("Connection", "keep-alive")
                self.end_headers()
                return
            png = self.server.png_bytes
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(png)))
            self.send_header("ETag", self.server.current_etag)
            self.send_header("X-OPad-Refs", '[{"ref":1,"label":"Search"}]')
            self.send_header("Connection", "keep-alive")
            self.end_headers()
            self.wfile.write(png)
            return

        payload = json.dumps({
            "ok": True,
            "echoPath": parsed_url.path,
            "echoMethod": method,
            "echoQuery": parsed_url.query,
            "echoBody": parsed_body,
        }, indent=2).encode("utf-8")

        if use_chunked:
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Transfer-Encoding", "chunked")
            self.send_header("Connection", "keep-alive")
            self.end_headers()
            mid = len(payload) // 2
            for part in (payload[:mid], payload[mid:]):
                self.wfile.write(f"{len(part):x}\r\n".encode() + part + b"\r\n")
            self.wfile.write(b"0\r\n\r\n")
            return

        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Connection", "keep-alive")
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        self._record_and_reply("GET")

    def do_POST(self):
        self._record_and_reply("POST")


class OpadCtlTinyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmpdir = tempfile.TemporaryDirectory(prefix="opad-ctl-tiny-test-")
        cls.bin_path = os.path.join(cls.tmpdir.name, "opad-ctl-native")
        subprocess.run([BUILD_SH, "native", cls.bin_path], check=True)
        cls.server = TrackingHTTPServer(("127.0.0.1", 0), MockControlHandler)
        cls.port = cls.server.server_address[1]
        cls.url = f"http://127.0.0.1:{cls.port}"
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.tmpdir.cleanup()

    def setUp(self):
        with self.server.lock:
            self.server.requests.clear()
            self.server.connections_accepted = 0
            self.server.next_status = 200
            self.server.chunked_next = False

    def run_cli(self, *args, env_extra=None, stdin_text=None):
        env = os.environ.copy()
        env["OPAD_URL"] = self.url
        env.pop("OPAD_TOKEN", None)
        env["OPAD_CTL_CONFIG_DIR"] = os.path.join(self.tmpdir.name, "empty-cfg")
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            [self.bin_path, *args],
            input=stdin_text,
            text=True,
            capture_output=True,
            env=env,
            timeout=10,
        )

    def test_help_and_version(self):
        r = self.run_cli("--version")
        self.assertEqual(r.returncode, 0)
        self.assertIn("opad-ctl-tiny", r.stdout)
        r = self.run_cli("--help")
        self.assertEqual(r.returncode, 0)
        self.assertIn("pipe", r.stdout)

    def test_orientation_and_reads(self):
        for cmd, expected_path, expected_q in [
            (["what"], "/v1/what", {}),
            (["what", "--tiles"], "/v1/what", {"tiles": ["1"]}),
            (["state"], "/v1/state", {}),
            (["capabilities"], "/v1/capabilities", {}),
            (["themes"], "/v1/themes", {}),
            (["fingerprint"], "/v1/fingerprint", {}),
            (["content"], "/v1/tile/content", {}),
            (["read", "tile-42"], "/v1/tile/content", {"id": ["tile-42"]}),
        ]:
            r = self.run_cli(*cmd)
            self.assertEqual(r.returncode, 0, f"{cmd}: {r.stderr}")
            data = json.loads(r.stdout)
            self.assertTrue(data["ok"])
            last = self.server.requests[-1]
            self.assertEqual(last["method"], "GET")
            self.assertEqual(last["path"], expected_path)
            self.assertEqual(last["query"], expected_q)

    def test_compact_mode_single_line(self):
        r = self.run_cli("--compact", "what")
        self.assertEqual(r.returncode, 0)
        lines = r.stdout.strip().splitlines()
        self.assertEqual(len(lines), 1)
        self.assertTrue(json.loads(lines[0])["ok"])

    def test_settings_typed_encoding_and_theme_wallpaper(self):
        r = self.run_cli("settings")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["method"], "GET")

        r = self.run_cli(
            "settings",
            "animations=false",
            "stayAwake=true",
            "terminalFontSize=15",
            "theme=kanagawa",
            "popupAllowlist=a.com, b.com",
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        body = self.server.requests[-1]["body"]
        self.assertEqual(body, {
            "animations": False,
            "stayAwake": True,
            "terminalFontSize": 15,
            "theme": "kanagawa",
            "popupAllowlist": ["a.com", "b.com"],
        })

        r = self.run_cli("theme", "tokyo-night")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {"theme": "tokyo-night"})

        r = self.run_cli("wallpaper", "next")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["path"], "/v1/action")
        self.assertEqual(self.server.requests[-1]["body"], {"action": "cycle-wallpaper"})

        r = self.run_cli("wallpaper", "2")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["path"], "/v1/settings")
        self.assertEqual(self.server.requests[-1]["body"], {"wallpaperIndex": 2})

    def test_workspace_action_and_tile_lifecycle(self):
        r = self.run_cli("ws", "4")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {"workspace": 4})

        r = self.run_cli("action", "toggle-menu")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {"action": "toggle-menu"})

        r = self.run_cli("open", "browser", "https://example.com", "--workspace", "3", "--floating", "--wait-ready", "1200")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.server.requests[-1]["body"], {
            "kind": "browser",
            "url": "https://example.com",
            "floating": True,
            "workspace": 3,
            "waitReadyMs": 1200,
        })

        r = self.run_cli("open", "local-linux")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"]["kind"], "localLinux")

        r = self.run_cli("focus", "T1")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {"id": "T1"})

        r = self.run_cli("move", "T1", "6")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {"id": "T1", "workspace": 6})

        r = self.run_cli("fullscreen", "T1", "--on")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {"id": "T1", "fullscreen": True})

        r = self.run_cli("resize", "T1", "0.15")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {"id": "T1", "delta": 0.15})

        r = self.run_cli("close", "T1")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {"id": "T1"})

    def test_terminal_and_json_escaping(self):
        tricky = 'echo "hi\\there"\t\nline2'
        r = self.run_cli("term", "send", "--id", "TERM1", "--wait-idle", "200", "--timeout", "4000", tricky)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.server.requests[-1]["body"], {
            "id": "TERM1",
            "text": tricky,
            "newline": True,
            "waitIdleMs": 200,
            "timeoutMs": 4000,
        })

        r = self.run_cli("term", "key", "--id", "TERM1", "ctrl-c")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {"id": "TERM1", "key": "ctrl-c"})

    def test_web_commands(self):
        r = self.run_cli("web", "elements", "--id", "W1")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {"action": "elements", "id": "W1"})

        r = self.run_cli("web", "click", "--id", "W1", "--ref", "4", "--name", "Sign In", "--selector", "button.go")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {
            "action": "click", "id": "W1", "ref": 4, "name": "Sign In", "selector": "button.go",
        })

        r = self.run_cli("web", "fill", "--id", "W1", "--ref", "5", "--clear", "--enter", 'search "rust"')
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {
            "action": "fill", "id": "W1", "ref": 5, "clear": True, "enter": True, "value": 'search "rust"',
        })

        r = self.run_cli("web", "navigate", "--id", "W1", "https://example.org/docs")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {
            "action": "navigate", "id": "W1", "url": "https://example.org/docs",
        })

        r = self.run_cli("web", "wait", "--id", "W1", "--load", "--selector", "#ok", "--text", "Ready", "--idle", "--timeout", "2500", "--return-elements")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {
            "action": "wait", "id": "W1", "load": True, "selector": "#ok", "text": "Ready",
            "idle": True, "timeoutMs": 2500, "returnElements": True,
        })

        r = self.run_cli("web", "scroll", "--id", "W1", "--direction", "down", "--pixels", "320")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {
            "action": "scroll", "id": "W1", "direction": "down", "pixels": 320,
        })

        r = self.run_cli("web", "press", "--id", "W1", "--key", "Enter")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["body"], {"action": "press", "id": "W1", "key": "Enter"})

    def test_batch_inline_and_file(self):
        steps = json.dumps([{"action": "workspace", "workspace": 2}, {"action": "open", "kind": "terminal"}])
        r = self.run_cli("batch", steps, "--no-atomic", "--restore-focus", "--continue", "--delay", "25")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.server.requests[-1]["body"], {
            "steps": [{"action": "workspace", "workspace": 2}, {"action": "open", "kind": "terminal"}],
            "stopOnError": False,
            "atomic": False,
            "restoreFocus": True,
            "delayMs": 25,
        })

        batch_file = os.path.join(self.tmpdir.name, "batch.json")
        with open(batch_file, "w", encoding="utf-8") as f:
            json.dump({"steps": [{"action": "theme", "theme": "nord"}]}, f)
        r = self.run_cli("batch", batch_file, "--restore-focus")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.server.requests[-1]["body"], {
            "steps": [{"action": "theme", "theme": "nord"}],
            "restoreFocus": True,
        })

    def test_screenshot_som_grid_and_etag_304(self):
        out_png = os.path.join(self.tmpdir.name, "shot.png")
        r = self.run_cli("screenshot", "-o", out_png, "--som", "--grid", "200", "--workspace", "2")
        self.assertEqual(r.returncode, 0, r.stderr)
        with open(out_png, "rb") as f:
            self.assertEqual(f.read(), self.server.png_bytes)
        meta = json.loads(r.stdout)
        self.assertEqual(meta["etag"], self.server.current_etag)
        self.assertEqual(meta["refs"], [{"ref": 1, "label": "Search"}])
        req = self.server.requests[-1]
        self.assertEqual(req["query"], {"workspace": ["2"], "som": ["1"], "grid": ["200"]})

        # Now test 304 Not Modified with matching --etag
        r2 = self.run_cli("screenshot", "-o", out_png, "--etag", self.server.current_etag)
        self.assertEqual(r2.returncode, 0, r2.stderr)
        data2 = json.loads(r2.stdout)
        self.assertTrue(data2["notModified"])
        self.assertEqual(self.server.requests[-1]["headers"].get("if-none-match"), self.server.current_etag)

    def test_notify_bg_bearer_and_chunked(self):
        r = self.run_cli("--token", "secret-123", "notify", "Done", "Ready", "--app", "opad", "--sticky")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["headers"].get("authorization"), "Bearer secret-123")
        self.assertEqual(self.server.requests[-1]["body"], {
            "summary": "Done", "body": "Ready", "app": "opad", "sticky": True,
        })

        tid = "11111111-2222-3333-4444-555555555555"
        r = self.run_cli("notify", "Build done", "All green", "--app", "Codex", "--workspace", "2", "--tile", tid)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.server.requests[-1]["path"], "/v1/notify")
        self.assertEqual(self.server.requests[-1]["body"], {
            "summary": "Build done", "body": "All green", "app": "Codex", "workspace": 2, "tile": tid,
        })
        r_bad = self.run_cli("notify", "Oops", "--workspace", "10")
        self.assertEqual(r_bad.returncode, 2)

        r_cls = self.run_cli("close", "--workspace", "7")
        self.assertEqual(r_cls.returncode, 0, r_cls.stderr)
        self.assertEqual(self.server.requests[-1]["path"], "/v1/tile/close")
        self.assertEqual(self.server.requests[-1]["body"], {"workspace": 7})
        r_cls_bad = self.run_cli("close", "--workspace", "10")
        self.assertEqual(r_cls_bad.returncode, 2)

        r = self.run_cli("bg", "--session", "s1", "open", "browser", "https://example.com")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["path"], "/v1/bg/open")
        self.assertEqual(self.server.requests[-1]["body"]["session"], "s1")

        r = self.run_cli("bg", "--session", "s1", "clean")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.server.requests[-1]["path"], "/v1/bg/clean")

        with self.server.lock:
            self.server.chunked_next = True
        r = self.run_cli("what")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(json.loads(r.stdout)["ok"])

    def test_pipe_mode_reuses_single_keepalive_connection(self):
        piped = "\n".join([
            "# comment line",
            "what",
            "what --tiles",
            "ws 2",
            "theme kanagawa",
            'notify "Pipe Title" "Body with spaces"',
            "quit",
        ]) + "\n"
        r = self.run_cli("--compact", "pipe", stdin_text=piped)
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = [ln for ln in r.stdout.splitlines() if ln.strip()]
        self.assertEqual(len(lines), 5)
        for ln in lines:
            self.assertTrue(json.loads(ln)["ok"])
        self.assertEqual(len(self.server.requests), 5)
        self.assertEqual(self.server.connections_accepted, 1,
                         f"pipe mode must reuse ONE keep-alive TCP connection (got {self.server.connections_accepted})")

    def test_error_exit_codes(self):
        with self.server.lock:
            self.server.next_status = 404
        r = self.run_cli("what")
        self.assertEqual(r.returncode, 1)

        r = self.run_cli("--url", "http://127.0.0.1:1", "--timeout", "1", "what")
        self.assertEqual(r.returncode, 2)

        r = self.run_cli("nonexistent-subcommand")
        self.assertEqual(r.returncode, 2)


    def test_pencil_draw_and_what_workspace(self):
        r = self.run_cli("what", "--workspace", "2")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.server.requests[-1]["path"], "/v1/what")
        self.assertEqual(self.server.requests[-1]["query"], {"tiles": ["1"], "workspace": ["2"]})

        r = self.run_cli("open", "pencil", "--workspace", "2")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.server.requests[-1]["path"], "/v1/tile/open")
        self.assertEqual(self.server.requests[-1]["body"]["kind"], "sketch")
        self.assertEqual(self.server.requests[-1]["body"]["workspace"], 2)

        r = self.run_cli(
            "pencil", "draw", "--workspace", "2", "--normalized", "--clear",
            "--color", "#89b4fa", "--width", "8", "--tool", "pen",
            "--points", "0.1,0.2;0.9,0.8",
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        req = self.server.requests[-1]
        self.assertEqual(req["path"], "/v1/pencil/draw")
        self.assertEqual(req["body"]["workspace"], 2)
        self.assertEqual(req["body"]["normalized"], True)
        self.assertEqual(req["body"]["clear"], True)
        self.assertEqual(req["body"]["strokes"][0]["color"], "#89b4fa")
        self.assertEqual(req["body"]["strokes"][0]["points"], [[0.1, 0.2], [0.9, 0.8]])

        r = self.run_cli(
            "pencil", "draw", "--workspace", "2", "--normalized",
            "--json", '{"strokes":[{"points":[[0,0],[1,1]]}]}',
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        req = self.server.requests[-1]
        self.assertEqual(req["path"], "/v1/pencil/draw")
        self.assertEqual(req["body"]["workspace"], 2)
        self.assertEqual(req["body"]["normalized"], True)
        self.assertEqual(req["body"]["strokes"][0]["points"], [[0, 0], [1, 1]])

if __name__ == "__main__":
    unittest.main(verbosity=2)
