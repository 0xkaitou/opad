#!/usr/bin/env python3
"""Tests for tools/opad-ctl against a stand-in control API on loopback. Run: python3 tools/tests/test_opad_ctl.py"""
import http.server
import importlib.machinery
import importlib.util
import io
import json
import os
import sys
import tempfile
import threading
import unittest
from contextlib import redirect_stdout

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
CTL = os.path.join(HERE, "..", "opad-ctl")
PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 16


def load_ctl():
    loader = importlib.machinery.SourceFileLoader("opad_ctl", CTL)
    spec = importlib.util.spec_from_loader("opad_ctl", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


class Fake(http.server.BaseHTTPRequestHandler):
    seen = []

    def log_message(self, *a):
        pass

    def reply(self, status, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def record(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(n) or b"{}") if n else None
        Fake.seen.append({"method": self.command, "path": self.path, "auth": self.headers.get("Authorization"),
                          "origin": self.headers.get("Origin"), "body": body})
        return body

    def do_GET(self):
        self.record()
        if self.path.startswith("/v1/screenshot"):
            return self.reply(200, PNG, "image/png")
        if self.path.startswith("/v1/state"):
            return self.reply(200, {"ok": True, "active_workspace": 1})
        if self.path.startswith("/v1/tile/content"):
            return self.reply(403, {"ok": False, "error": "private window"})
        if self.path.startswith("/v1/what"):
            return self.reply(200, {"ok": True, "workspace": 1, "theme": "builtin:kanagawa"})
        if self.path.startswith("/v1/capabilities"):
            return self.reply(200, {"ok": True, "version": 2})
        if self.path.startswith("/v1/settings"):
            return self.reply(200, {"ok": True, "settings": {"stayAwake": False}})
        if self.path.startswith("/v1/themes"):
            return self.reply(200, {"ok": True, "active": "builtin:kanagawa", "themes": []})
        return self.reply(404, {"error": "not found"})

    def do_POST(self):
        body = self.record()
        return self.reply(200, {"ok": True, "echo": body})


class OpadCtlTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ctl = load_ctl()
        cls.server = http.server.HTTPServer(("127.0.0.1", 0), Fake)
        cls.url = "http://127.0.0.1:%d" % cls.server.server_port
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()

    def setUp(self):
        Fake.seen.clear()
        os.environ.pop("OPAD_TOKEN", None)
        os.environ["OPAD_URL"] = self.url
        self._cfg_tmp = tempfile.TemporaryDirectory()
        os.environ["OPAD_CTL_CONFIG_DIR"] = self._cfg_tmp.name

    def tearDown(self):
        os.environ.pop("OPAD_CTL_CONFIG_DIR", None)
        self._cfg_tmp.cleanup()

    def run_ctl(self, *argv):
        out = io.StringIO()
        with redirect_stdout(out):
            code = self.ctl.main(list(argv))
        return code, out.getvalue()

    def test_default_target_is_loopback_8491(self):
        os.environ.pop("OPAD_URL")
        self.assertEqual(self.ctl.base_url(None), "http://127.0.0.1:8491")
        self.assertEqual(self.ctl.base_url("box"), "http://box:8491")
        self.assertEqual(self.ctl.base_url("box:9000"), "http://box:9000")
        self.assertEqual(self.ctl.base_url("[::1]"), "http://[::1]:8491")

    def test_keyless_by_default_and_token_when_given(self):
        code, out = self.run_ctl("state")
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["active_workspace"], 1)
        self.assertIsNone(Fake.seen[-1]["auth"])
        self.assertIsNone(Fake.seen[-1]["origin"], "never looks like a browser")
        self.run_ctl("--token", "abc", "state")
        self.assertEqual(Fake.seen[-1]["auth"], "Bearer abc")
        os.environ["OPAD_TOKEN"] = "env"
        self.run_ctl("state")
        self.assertEqual(Fake.seen[-1]["auth"], "Bearer env")

    def test_bodies_for_each_action(self):
        self.run_ctl("workspace", "3")
        self.assertEqual(Fake.seen[-1]["path"], "/v1/workspace")
        self.assertEqual(Fake.seen[-1]["body"], {"workspace": 3})
        self.run_ctl("open", "webapp", "--name", "chat", "--workspace", "2")
        self.assertEqual(Fake.seen[-1]["body"], {"kind": "webapp", "name": "chat", "workspace": 2})
        self.run_ctl("open", "browser", "--url", "https://example.com", "--private")
        self.assertEqual(Fake.seen[-1]["body"], {"kind": "browser", "url": "https://example.com", "private": True})
        self.run_ctl("focus", "ID1")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/tile/focus", {"id": "ID1"}))
        self.run_ctl("close")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/tile/close", {}))
        self.run_ctl("float", "ID1", "--on")
        self.assertEqual(Fake.seen[-1]["body"], {"id": "ID1", "floating": True})
        self.run_ctl("float")
        self.assertEqual(Fake.seen[-1]["body"], {"toggleFloat": True})
        self.run_ctl("web", "fill", "--selector", "#q", "--value", "hello")
        self.assertEqual(Fake.seen[-1]["body"], {"action": "fill", "selector": "#q", "value": "hello"})
        self.run_ctl("reload-config")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/config/reload", {}))
        self.run_ctl("toast", "hi", "--duration", "2")
        self.assertEqual(Fake.seen[-1]["body"], {"text": "hi", "duration": 2.0})

    def test_screenshot_writes_the_png(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "shot.png")
            code, _ = self.run_ctl("screenshot", "-o", path, "--workspace", "2", "--format", "png")
            self.assertEqual(code, 0)
            with open(path, "rb") as f:
                self.assertTrue(f.read().startswith(b"\x89PNG"))
        self.assertEqual(Fake.seen[-1]["path"], "/v1/screenshot?workspace=2&format=png")

    def test_error_status_exits_1(self):
        code, out = self.run_ctl("content", "X")
        self.assertEqual(code, 1)
        self.assertEqual(json.loads(out)["error"], "private window")
        self.assertEqual(Fake.seen[-1]["path"], "/v1/tile/content?id=X")

    def test_bad_target_is_a_clean_error_not_a_traceback(self):
        from contextlib import redirect_stderr
        for bad in ("not a url", "box:abc", "ftp://box", "http://"):
            os.environ["OPAD_URL"] = bad
            err = io.StringIO()
            with redirect_stderr(err), self.assertRaises(SystemExit) as stop:
                self.run_ctl("state")
            self.assertEqual(stop.exception.code, 2, bad)
            self.assertIn("bad target", err.getvalue(), bad)
        os.environ["OPAD_URL"] = self.url
        self.assertEqual(self.run_ctl("state")[0], 0)


    def test_v2_read_and_settings_themes_wallpaper_action(self):
        code, out = self.run_ctl("what")
        self.assertEqual(code, 0)
        self.assertEqual(Fake.seen[-1]["path"], "/v1/what")
        self.assertEqual(json.loads(out)["workspace"], 1)

        code, out = self.run_ctl("capabilities")
        self.assertEqual(code, 0)
        self.assertEqual(Fake.seen[-1]["path"], "/v1/capabilities")
        self.assertEqual(json.loads(out)["version"], 2)

        code, _ = self.run_ctl("settings")
        self.assertEqual(code, 0)
        self.assertEqual((Fake.seen[-1]["method"], Fake.seen[-1]["path"]), ("GET", "/v1/settings"))

        code, _ = self.run_ctl(
            "settings", "screensaverIdleSeconds=0", "stayAwake=true",
            "theme=kanagawa", "gameStreamBitrateMbps=80", "doNotDisturb=false"
        )
        self.assertEqual(code, 0)
        self.assertEqual(Fake.seen[-1]["method"], "POST")
        self.assertEqual(Fake.seen[-1]["path"], "/v1/settings")
        self.assertEqual(Fake.seen[-1]["body"], {
            "screensaverIdleSeconds": 0,
            "stayAwake": True,
            "theme": "kanagawa",
            "gameStreamBitrateMbps": 80,
            "doNotDisturb": False,
        })

        # Bad typed setting fails cleanly with exit 2 without making an HTTP call
        from contextlib import redirect_stderr
        before = len(Fake.seen)
        err = io.StringIO()
        with redirect_stderr(err):
            code, _ = self.run_ctl("settings", "stayAwake=maybe")
        self.assertEqual(code, 2)
        self.assertEqual(len(Fake.seen), before)

        self.run_ctl("themes")
        self.assertEqual((Fake.seen[-1]["method"], Fake.seen[-1]["path"]), ("GET", "/v1/themes"))
        self.run_ctl("theme", "Kanagawa")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/settings", {"theme": "Kanagawa"}))

        self.run_ctl("wallpaper")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/action", {"action": "cycle-wallpaper"}))
        self.run_ctl("wallpaper", "2")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/settings", {"wallpaperIndex": 2}))

        self.run_ctl("action", "panel:Omarchy Menu")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/action", {"action": "panel:Omarchy Menu"}))

    def test_v2_extended_tiles_terminal_and_web(self):
        self.run_ctl("open", "gameStream", "--app", "steam", "--host-name", "gaming-pc", "--workspace", "5")
        self.assertEqual(Fake.seen[-1]["body"], {"kind": "gameStream", "app": "steam", "host": "gaming-pc", "workspace": 5})

        self.run_ctl("open", "gameVibes", "--slug", "snake")
        self.assertEqual(Fake.seen[-1]["body"], {"kind": "gameVibes", "slug": "snake"})

        for kind in ("localLinux", "sketch", "settings"):
            self.run_ctl("open", kind)
            self.assertEqual(Fake.seen[-1]["body"], {"kind": kind})

        self.run_ctl("move", "ID1", "--workspace", "4")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/tile/move", {"id": "ID1", "workspace": 4}))
        self.run_ctl("move", "--workspace", "2")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/tile/move", {"workspace": 2}))

        self.run_ctl("fullscreen", "--on")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/tile/fullscreen", {"fullscreen": True}))
        self.run_ctl("fullscreen", "ID2", "--off")
        self.assertEqual(Fake.seen[-1]["body"], {"id": "ID2", "fullscreen": False})
        self.run_ctl("fullscreen")
        self.assertEqual(Fake.seen[-1]["body"], {"toggle": True})

        self.run_ctl("resize", "0.15")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/tile/resize", {"delta": 0.15}))
        self.run_ctl("resize", "ID3", "-0.2")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/tile/resize", {"id": "ID3", "delta": -0.2}))

        self.run_ctl("term", "send", "git status")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]),
                         ("/v1/terminal/input", {"text": "git status", "newline": True}))
        self.run_ctl("term", "send", "raw", "--id", "T1", "--no-newline")
        self.assertEqual(Fake.seen[-1]["body"], {"id": "T1", "text": "raw", "newline": False})
        self.run_ctl("term", "key", "ctrl-c", "--id", "T1")
        self.assertEqual(Fake.seen[-1]["body"], {"id": "T1", "key": "ctrl-c"})
        self.run_ctl("term", "reconnect")
        self.assertEqual(Fake.seen[-1]["body"], {"reconnect": True})

        self.run_ctl("web", "elements")
        self.assertEqual((Fake.seen[-1]["path"], Fake.seen[-1]["body"]), ("/v1/web", {"action": "elements"}))
        self.run_ctl("web", "scroll", "--direction", "down", "--pixels", "600")
        self.assertEqual(Fake.seen[-1]["body"], {"action": "scroll", "direction": "down", "pixels": 600})
        self.run_ctl("web", "press", "--key", "Enter")
        self.assertEqual(Fake.seen[-1]["body"], {"action": "press", "key": "Enter"})

    def test_v2_batch_routes_go_and_config_fallback(self):
        steps = [{"route": "/v1/workspace", "body": {"workspace": 5}}, {"route": "/v1/settings", "body": {"stayAwake": True}}]
        code, _ = self.run_ctl("batch", json.dumps(steps), "--continue", "--delay", "250")
        self.assertEqual(code, 0)
        self.assertEqual(Fake.seen[-1]["path"], "/v1/batch")
        self.assertEqual(Fake.seen[-1]["body"], {"steps": steps, "stopOnError": False, "delayMs": 250})

        # Batch from file
        batch_file = os.path.join(self._cfg_tmp.name, "chain.json")
        with open(batch_file, "w", encoding="utf-8") as f:
            json.dump(steps, f)
        code, _ = self.run_ctl("batch", batch_file)
        self.assertEqual(code, 0)
        self.assertEqual(Fake.seen[-1]["body"], {"steps": steps, "stopOnError": True})

        # T3 route book: save -> list -> show -> go -> rm
        code, out = self.run_ctl("route", "save", "gaming", json.dumps(steps))
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["saved"], "gaming")

        code, out = self.run_ctl("route", "list")
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["routes"], ["gaming"])

        code, out = self.run_ctl("route", "show", "gaming")
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["steps"], steps)

        code, _ = self.run_ctl("go", "gaming", "--delay", "100")
        self.assertEqual(code, 0)
        self.assertEqual(Fake.seen[-1]["path"], "/v1/batch")
        self.assertEqual(Fake.seen[-1]["body"], {"steps": steps, "stopOnError": True, "delayMs": 100})

        code, _ = self.run_ctl("route", "rm", "gaming")
        self.assertEqual(code, 0)
        code, _ = self.run_ctl("go", "gaming")
        self.assertEqual(code, 1)

        # Config file fallback when --host and OPAD_URL are unset
        os.environ.pop("OPAD_URL", None)
        code, _ = self.run_ctl("config", "set", "--host", self.url, "--token", "cfg-tok")
        self.assertEqual(code, 0)
        code, out = self.run_ctl("config", "show")
        self.assertEqual(code, 0)
        self.assertTrue(json.loads(out)["config"]["hasToken"])
        code, _ = self.run_ctl("what")
        self.assertEqual(code, 0)
        self.assertEqual(Fake.seen[-1]["auth"], "Bearer cfg-tok")



class KeepAliveFake(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    connections = 0
    requests = []

    def setup(self):
        KeepAliveFake.connections += 1
        super().setup()

    def log_message(self, *a):
        pass

    def reply(self, status, body, ctype="application/json", extra_headers=None):
        data = b"" if status == 304 else (body if isinstance(body, bytes) else json.dumps(body).encode())
        self.send_response(status)
        if status != 304:
            self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "keep-alive")
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        if data:
            self.wfile.write(data)

    def record(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(n) or b"{}") if n else None
        KeepAliveFake.requests.append({
            "method": self.command,
            "path": self.path,
            "headers": {k.lower(): v for k, v in self.headers.items()},
            "body": body,
        })
        return body

    def do_GET(self):
        self.record()
        if self.path.startswith("/v1/what"):
            payload = {
                "ok": True, "workspace": 2, "focusedTileId": "T1",
                "theme": "builtin:kanagawa", "panel": None, "locked": False,
                "workspaceCounts": {"1": 0, "2": 2},
            }
            if "tiles=1" in self.path:
                payload["tiles"] = [
                    {"id": "T1", "kind": "browser", "title": "Docs", "rect": [0, 0, 640, 800], "focused": True, "floating": False},
                    {"id": "T2", "kind": "terminal", "title": "Shell", "rect": [640, 0, 640, 800], "focused": False, "floating": True},
                ]
            return self.reply(200, payload)
        if self.path.startswith("/v1/screenshot"):
            etag = "\"abc123\""
            if self.headers.get("If-None-Match") == etag:
                return self.reply(304, b"", extra_headers={"ETag": etag})
            hdrs = {"ETag": etag}
            if "som=1" in self.path:
                hdrs["X-OPad-Refs"] = json.dumps([
                    {"ref": 1, "role": "button", "label": "Submit", "cx": 120, "cy": 80},
                    {"ref": 2, "role": "tile", "label": "Shell", "cx": 900, "cy": 400},
                ])
            return self.reply(200, PNG, "image/png", extra_headers=hdrs)
        if self.path.startswith("/v1/fingerprint"):
            return self.reply(200, {
                "ok": True, "activeWorkspace": 1, "focusedTileID": "T1",
                "panel": None, "screensaverActive": False, "pasteboardChangeCount": 7,
                "firstResponderClass": None, "bgSessionCount": 1,
            })
        if self.path.startswith("/v1/bg/sessions"):
            return self.reply(200, {"ok": True, "sessions": [{"name": "qa1", "tileCount": 1, "titles": ["Docs"]}], "count": 1})
        if self.path.startswith("/v1/bg/tiles"):
            return self.reply(200, {"ok": True, "session": "qa1", "tiles": [{"id": "B1", "kind": "web", "title": "Docs", "focused": True}], "count": 1})
        if self.path.startswith("/v1/bg/content"):
            return self.reply(200, {"ok": True, "id": "B1", "text": "hello bg"})
        if self.path.startswith("/v1/bg/clip"):
            return self.reply(200, {"ok": True, "session": "qa1", "text": "copied"})
        if self.path.startswith("/v1/bg/screen"):
            etag = "\"bg123\""
            if self.headers.get("If-None-Match") == etag:
                return self.reply(304, b"", extra_headers={"ETag": etag})
            hdrs = {"ETag": etag}
            if "som=1" in self.path:
                hdrs["X-OPad-Refs"] = json.dumps([{"ref": 1, "role": "button", "label": "Run", "cx": 80, "cy": 40}])
            return self.reply(200, PNG, "image/png", extra_headers=hdrs)
        return self.reply(404, {"ok": False, "error": "not found"})

    def do_POST(self):
        body = self.record()
        if self.path == "/v1/web" and body.get("action") == "elements":
            return self.reply(200, {
                "ok": True,
                "elements": [
                    {"ref": 1, "role": "button", "label": "Submit", "cx": 120, "cy": 80},
                    {"ref": 2, "role": "textbox", "label": "Search", "cx": 240, "cy": 40},
                ],
            })
        if self.path == "/v1/terminal/input" and body.get("waitIdleMs"):
            return self.reply(200, {"ok": True, "lines": ["hello", "world"], "timedOut": False})
        if self.path == "/v1/batch":
            return self.reply(200, {
                "ok": True, "completed": len(body.get("steps", [])), "total": len(body.get("steps", [])),
                "atomic": body.get("atomic", True), "restoredFocus": bool(body.get("restoreFocus", True)),
                "what": {"workspace": 2, "focusedTileId": "T1", "theme": "builtin:kanagawa", "locked": False},
            })
        return self.reply(200, {"ok": True, "echo": body})


class OpadCtlV3Tests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ctl = load_ctl()
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), KeepAliveFake)
        cls.url = "http://127.0.0.1:%d" % cls.server.server_port
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        KeepAliveFake.connections = 0
        KeepAliveFake.requests.clear()
        os.environ.pop("OPAD_TOKEN", None)
        os.environ.pop("OPAD_COMPACT", None)
        os.environ["OPAD_URL"] = self.url
        self._cfg_tmp = tempfile.TemporaryDirectory()
        os.environ["OPAD_CTL_CONFIG_DIR"] = self._cfg_tmp.name

    def tearDown(self):
        os.environ.pop("OPAD_CTL_CONFIG_DIR", None)
        self._cfg_tmp.cleanup()

    def run_ctl(self, *argv):
        out = io.StringIO()
        with redirect_stdout(out):
            code = self.ctl.main(list(argv))
        return code, out.getvalue()

    def test_v3_what_tiles_compact_and_web_semantic_flags(self):
        code, out = self.run_ctl("--compact", "what", "--tiles")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/what?tiles=1")
        self.assertIn("ws=2 focus=T1 theme=builtin:kanagawa", out)
        self.assertIn("* T1 browser 'Docs' [0,0,640,800]", out)
        self.assertIn("- T2 terminal 'Shell' [640,0,640,800] [float]", out)

        code, out = self.run_ctl("--compact", "web", "elements")
        self.assertEqual(code, 0)
        self.assertIn("[1] button 'Submit' (120,80)", out)
        self.assertIn("[2] textbox 'Search' (240,40)", out)

        code, _ = self.run_ctl("web", "click", "--ref", "1", "--wait-ms", "200", "--return-elements")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {
            "action": "click", "ref": 1, "waitMs": 200, "returnElements": True
        })

        code, _ = self.run_ctl("web", "fill", "--name", "Search", "--role", "textbox",
                               "--value", "rust", "--clear", "--enter", "--return-read")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {
            "action": "fill", "name": "Search", "role": "textbox",
            "value": "rust", "clear": True, "enter": True, "returnRead": True
        })

        code, _ = self.run_ctl("web", "wait", "--selector", "#done", "--idle",
                               "--settle-ms", "250", "--wait-timeout", "4000", "--return-read")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {
            "action": "wait", "selector": "#done", "idle": True,
            "settleMs": 250, "timeoutMs": 4000, "returnRead": True
        })

        code, out = self.run_ctl("--compact", "term", "send", "echo hi", "--wait-idle", "200", "--wait-timeout", "3000")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {
            "text": "echo hi", "newline": True, "waitIdleMs": 200, "timeoutMs": 3000
        })
        self.assertEqual(out.strip(), "hello\nworld")

        code, _ = self.run_ctl("open", "browser", "--url", "https://example.com", "--wait-ready", "2500")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {
            "kind": "browser", "url": "https://example.com", "waitReadyMs": 2500
        })

        steps = [{"route": "/v1/workspace", "body": {"workspace": 3}}]
        code, _ = self.run_ctl("batch", json.dumps(steps), "--no-atomic", "--no-restore-focus")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {
            "steps": steps, "stopOnError": True, "atomic": False, "restoreFocus": False
        })

    def test_v3_screenshot_som_grid_and_etag_304(self):
        shot_path = os.path.join(self._cfg_tmp.name, "som.png")
        code, out = self.run_ctl("screenshot", "-o", shot_path, "--som", "--grid")
        self.assertEqual(code, 0)
        self.assertIn("som=1", KeepAliveFake.requests[-1]["path"])
        self.assertIn("grid=200", KeepAliveFake.requests[-1]["path"])
        self.assertIn("[1] button 'Submit' (120,80)", out)
        with open(shot_path, "rb") as f:
            self.assertEqual(f.read(), PNG)

        # JSON output returns etag + refs
        shot_json_path = os.path.join(self._cfg_tmp.name, "som2.png")
        code, out = self.run_ctl("--json", "screenshot", "-o", shot_json_path, "--som", "--grid", "150")
        self.assertEqual(code, 0)
        self.assertIn("grid=150", KeepAliveFake.requests[-1]["path"])
        meta = json.loads(out)
        self.assertEqual(meta["etag"], "\"abc123\"")
        self.assertEqual(len(meta["refs"]), 2)

        # 304 Not Modified does not overwrite file
        untouched = os.path.join(self._cfg_tmp.name, "untouched.png")
        code, out = self.run_ctl("--json", "screenshot", "-o", untouched, "--etag", "\"abc123\"")
        self.assertEqual(code, 0)
        self.assertFalse(os.path.exists(untouched))
        self.assertTrue(json.loads(out)["notModified"])
        self.assertEqual(KeepAliveFake.requests[-1]["headers"].get("if-none-match"), "\"abc123\"")

    def test_v3_pipe_reuses_single_keep_alive_connection(self):
        script = "\n".join([
            "# mixed CLI and JSONL commands over one keep-alive TCP socket",
            "what --tiles",
            "workspace 3",
            "web click --ref 1",
            "{\"route\": \"/v1/what\", \"query\": {\"tiles\": 1}}",
        ]) + "\n"
        pipe_file = os.path.join(self._cfg_tmp.name, "cmds.pipe")
        with open(pipe_file, "w", encoding="utf-8") as f:
            f.write(script)

        code, out = self.run_ctl("--compact", "pipe", pipe_file)
        self.assertEqual(code, 0)
        self.assertEqual(len(KeepAliveFake.requests), 4)
        self.assertEqual(KeepAliveFake.connections, 1, "pipe must reuse ONE persistent HTTP/1.1 Keep-Alive TCP socket")
        self.assertIn("ws=2 focus=T1", out)

    def test_v3_fingerprint_and_bg_subcommands(self):
        code, out = self.run_ctl("--compact", "fingerprint")
        self.assertEqual(code, 0)
        self.assertIn("ws=1 focus=T1", out)
        self.assertIn("pb=7", out)
        self.assertIn("bg=1", out)

        code, out = self.run_ctl("--compact", "bg", "sessions")
        self.assertEqual(code, 0)
        self.assertIn("qa1 (1): Docs", out)

        code, out = self.run_ctl("--compact", "bg", "--session", "qa1", "tiles")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/bg/tiles?session=qa1")
        self.assertIn("* B1 web 'Docs'", out)

        code, _ = self.run_ctl("bg", "--session", "qa1", "open", "browser", "--url", "https://example.com", "--wait-ready", "3000")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/bg/open")
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {"session": "qa1", "kind": "browser", "url": "https://example.com", "waitReadyMs": 3000})

        code, _ = self.run_ctl("bg", "--session", "qa1", "web", "click", "--ref", "1", "--return-read")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/bg/web")
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {"session": "qa1", "action": "click", "ref": 1, "returnRead": True})

        code, _ = self.run_ctl("bg", "--session", "qa1", "term", "send", "uname -a", "--wait-idle", "200")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/bg/terminal/input")
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {"session": "qa1", "text": "uname -a", "newline": True, "waitIdleMs": 200})

        code, _ = self.run_ctl("bg", "--session", "qa1", "read", "B1")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/bg/content?session=qa1&id=B1")

        code, _ = self.run_ctl("bg", "--session", "qa1", "clip", "hello world")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/bg/clip")
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {"session": "qa1", "text": "hello world"})

        code, _ = self.run_ctl("bg", "--session", "qa1", "clip")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/bg/clip?session=qa1")

        bg_shot = os.path.join(self._cfg_tmp.name, "bg.png")
        code, out = self.run_ctl("bg", "--session", "qa1", "screenshot", "-o", bg_shot, "--som", "--grid")
        self.assertEqual(code, 0)
        self.assertIn("session=qa1", KeepAliveFake.requests[-1]["path"])
        self.assertIn("som=1", KeepAliveFake.requests[-1]["path"])
        self.assertIn("[1] button 'Run' (80,40)", out)

        code, out = self.run_ctl("--json", "bg", "--session", "qa1", "screenshot", "-o", bg_shot, "--etag", "\"bg123\"")
        self.assertEqual(code, 0)
        self.assertTrue(json.loads(out)["notModified"])

        code, _ = self.run_ctl("bg", "--session", "qa1", "clean")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {"session": "qa1"})

        code, _ = self.run_ctl("bg", "clean", "--all")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {"all": True})


    def test_v3_qa_fixes_what_focus_som_coords_timeout_ms_and_bg_clip(self):
        opad_ctl = load_ctl()
        # Bug #3: --compact what formats real Swift `focused` object (never `focus=-`)
        compact_calc = opad_ctl.format_compact(200, {
            "ok": True, "workspace": 9,
            "focused": {"id": "285F4D04-1234", "kind": "calculator", "title": "Calculator"},
            "theme": "builtin:tokyo-night", "panel": None, "locked": False,
        }, kind="what")
        self.assertIn("ws=9 focus=calculator(285F4D04)", compact_calc)
        compact_browser = opad_ctl.format_compact(200, {
            "ok": True, "workspace": 9,
            "focused": {"id": "AABB1122-5678", "kind": "browser", "title": "Hacker News"},
            "theme": "builtin:tokyo-night", "panel": None, "locked": False,
        }, kind="what")
        self.assertIn("ws=9 focus=browser:Hacker News", compact_browser)

        # Bug #2: screenshot --som prints real (cx,cy) even when server sends only `box`
        self.assertEqual(
            opad_ctl.format_som_mark({"ref": 3, "role": "link", "label": "new", "box": [24, 23, 40, 20]}),
            "[3] link 'new' (44,33)",
        )
        self.assertEqual(
            opad_ctl.format_som_mark({"ref": 4, "role": "button", "label": "Go", "cx": 90, "cy": 50}),
            "[4] button 'Go' (90,50)",
        )

        # Bug #4: --timeout-ms and --timeout accepted on web wait, bg web wait, and term send
        code, _ = self.run_ctl("web", "wait", "--selector", ".done", "--timeout-ms", "4500")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"].get("timeoutMs"), 4500)

        code, _ = self.run_ctl("web", "wait", "--idle", "--timeout", "3200")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"].get("timeoutMs"), 3200)

        code, _ = self.run_ctl("bg", "--session", "qa1", "web", "wait", "--selector", "#ok", "--timeout-ms", "2500")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"].get("timeoutMs"), 2500)

        code, _ = self.run_ctl("term", "send", "echo hi", "--wait-idle", "200", "--timeout-ms", "3000")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["body"].get("timeoutMs"), 3000)

        # Bug #6: bg clip get (GET, never POSTs "get"), bg clip set TEXT (POST), bg clip --set TEXT (POST)
        code, _ = self.run_ctl("bg", "--session", "alpha", "clip", "set", "hello from qa")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["method"], "POST")
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {"session": "alpha", "text": "hello from qa"})

        code, _ = self.run_ctl("bg", "--session", "alpha", "clip", "get")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["method"], "GET")
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/bg/clip?session=alpha")

        code, _ = self.run_ctl("bg", "--session", "alpha", "clip", "--set", "via flag")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["method"], "POST")
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {"session": "alpha", "text": "via flag"})

        # notify --workspace N --tile UUID
        tid = "11111111-2222-3333-4444-555555555555"
        code, _ = self.run_ctl("notify", "Build done", "All green", "--app", "Codex", "--workspace", "2", "--tile", tid)
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/notify")
        self.assertEqual(KeepAliveFake.requests[-1]["body"]["summary"], "Build done")
        self.assertEqual(KeepAliveFake.requests[-1]["body"]["body"], "All green")
        self.assertEqual(KeepAliveFake.requests[-1]["body"]["app"], "Codex")
        self.assertEqual(KeepAliveFake.requests[-1]["body"]["workspace"], 2)
        self.assertEqual(KeepAliveFake.requests[-1]["body"]["tile"], tid)

    def test_pencil_draw_and_what_workspace_and_silent_open(self):
        # what --workspace 2 -> GET /v1/what?tiles=1&workspace=2
        code, _ = self.run_ctl("what", "--workspace", "2")
        self.assertEqual(code, 0)
        self.assertIn("/v1/what?", KeepAliveFake.requests[-1]["path"])
        self.assertIn("tiles=1", KeepAliveFake.requests[-1]["path"])
        self.assertIn("workspace=2", KeepAliveFake.requests[-1]["path"])

        # open pencil --workspace 2 -> POST /v1/tile/open with kind=sketch, workspace=2
        code, _ = self.run_ctl("open", "pencil", "--workspace", "2")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/tile/open")
        self.assertEqual(KeepAliveFake.requests[-1]["body"].get("kind"), "sketch")
        self.assertEqual(KeepAliveFake.requests[-1]["body"].get("workspace"), 2)

        # pencil draw --points
        code, _ = self.run_ctl(
            "pencil", "draw", "--workspace", "2", "--normalized", "--clear",
            "--color", "#89b4fa", "--width", "8", "--tool", "marker",
            "--points", "0.1,0.2;0.5,0.5;0.9,0.8",
        )
        self.assertEqual(code, 0)
        req = KeepAliveFake.requests[-1]
        self.assertEqual(req["path"], "/v1/pencil/draw")
        self.assertEqual(req["body"]["workspace"], 2)
        self.assertEqual(req["body"]["normalized"], True)
        self.assertEqual(req["body"]["clear"], True)
        self.assertEqual(req["body"]["strokes"][0]["color"], "#89b4fa")
        self.assertEqual(req["body"]["strokes"][0]["width"], 8.0)
        self.assertEqual(req["body"]["strokes"][0]["tool"], "marker")
        self.assertEqual(req["body"]["strokes"][0]["points"], [[0.1, 0.2], [0.5, 0.5], [0.9, 0.8]])

        # pencil draw --json (array shorthand) + --id
        code, _ = self.run_ctl(
            "pencil", "draw", "--id", "11111111-1111-1111-1111-111111111111",
            "--json", '[{"color":"#ffffff","width":4,"points":[[10,20],[30,40]]}]',
        )
        self.assertEqual(code, 0)
        req = KeepAliveFake.requests[-1]
        self.assertEqual(req["path"], "/v1/pencil/draw")
        self.assertEqual(req["body"]["id"], "11111111-1111-1111-1111-111111111111")
        self.assertEqual(req["body"]["strokes"][0]["points"], [[10, 20], [30, 40]])

        # pencil draw --file
        f_path = os.path.join(self._cfg_tmp.name, "logo.json")
        with open(f_path, "w", encoding="utf-8") as f:
            json.dump({"strokes": [{"points": [[0, 0], [1, 1]]}]}, f)
        code, _ = self.run_ctl("pencil", "draw", "--workspace", "2", "--normalized", "--file", f_path)
        self.assertEqual(code, 0)
        req = KeepAliveFake.requests[-1]
        self.assertEqual(req["path"], "/v1/pencil/draw")
        self.assertEqual(req["body"]["workspace"], 2)
        self.assertEqual(req["body"]["normalized"], True)

        # close --workspace 7 -> POST /v1/tile/close {"workspace": 7}
        code, _ = self.run_ctl("close", "--workspace", "7")
        self.assertEqual(code, 0)
        self.assertEqual(KeepAliveFake.requests[-1]["path"], "/v1/tile/close")
        self.assertEqual(KeepAliveFake.requests[-1]["body"], {"workspace": 7})

if __name__ == "__main__":
    unittest.main()
