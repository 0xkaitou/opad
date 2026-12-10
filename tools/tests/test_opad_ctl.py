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


if __name__ == "__main__":
    unittest.main()
