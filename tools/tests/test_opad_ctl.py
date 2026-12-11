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

if __name__ == "__main__":
    unittest.main()
