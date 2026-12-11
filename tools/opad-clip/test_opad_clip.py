#!/usr/bin/env python3
"""Unit tests for tools/opad-clip/opad-clip (MIT)."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import stat
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from pathlib import Path

DAEMON_PATH = Path(__file__).resolve().parent / "opad-clip"
_LOADER = importlib.machinery.SourceFileLoader("opad_clip_module", str(DAEMON_PATH))
_SPEC = importlib.util.spec_from_loader("opad_clip_module", _LOADER)
assert _SPEC is not None
opad_clip = importlib.util.module_from_spec(_SPEC)
import sys
sys.modules["opad_clip_module"] = opad_clip
_LOADER.exec_module(opad_clip)

# Minimal valid 1x1 transparent PNG
SAMPLE_PNG = bytes.fromhex(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c489"
    "0000000d49444154789c6360000000020001e221bc330000000049454e44ae426082"
)


class MockClipboardBackend(opad_clip.ClipboardBackend):
    name = "mock"

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.current = None
        self.writes = []

    def read(self):
        with self._lock:
            return self.current

    def write(self, kind: str, data: bytes) -> None:
        with self._lock:
            self.current = (kind, bytes(data))
            self.writes.append((kind, bytes(data)))

    def simulate_local_copy(self, kind: str, data: bytes) -> None:
        with self._lock:
            self.current = (kind, bytes(data))


class OPadClipServerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.token = "test-secret-bearer-token-123"
        self.backend = MockClipboardBackend()
        self.store = opad_clip.ClipStore(backend=self.backend, device_name="test-workstation")
        self.server = opad_clip.OPadClipServer(
            ("127.0.0.1", 0),
            store=self.store,
            token=self.token,
            device_name="test-workstation",
            advertised_host="127.0.0.1",
            peers=["192.168.1.42:8480"],
            quiet=True,
        )
        self.port = self.server.server_address[1]
        self.base = f"http://127.0.0.1:{self.port}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=3)

    def _request(self, method: str, path: str, body: bytes | None = None, headers: dict | None = None):
        req = urllib.request.Request(self.base + path, data=body, method=method)
        for k, v in (headers or {}).items():
            req.add_header(k, v)
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, dict(resp.headers.items()), resp.read()
        except urllib.error.HTTPError as err:
            return err.code, dict(err.headers.items()), err.read()

    def _auth_headers(self, extra: dict | None = None) -> dict:
        hdrs = {
            "Authorization": f"Bearer {self.token}",
            "X-Tailclip": "1",
        }
        if extra:
            hdrs.update(extra)
        return hdrs

    def test_bearer_token_rejection_and_health(self) -> None:
        # /v1/health needs no auth and never exposes token
        code, _, raw = self._request("GET", "/v1/health")
        self.assertEqual(code, 200)
        self.assertNotIn(self.token.encode(), raw)
        self.assertEqual(json.loads(raw), {"ok": True, "service": "opad-clip"})

        # Missing auth -> 401
        for method, path in [("GET", "/v1/clip/latest"), ("GET", "/v1/devices"), ("POST", "/v1/clip?kind=text&at=1")]:
            body = b"hi" if method == "POST" else None
            code, _, _ = self._request(method, path, body=body)
            self.assertEqual(code, 401, f"{method} {path} must reject missing token")

        # Wrong bearer token -> 401
        code, _, _ = self._request("GET", "/v1/clip/latest", headers={"Authorization": "Bearer wrong-token"})
        self.assertEqual(code, 401)

        # Non-Bearer auth header -> 401
        code, _, _ = self._request("GET", "/v1/clip/latest", headers={"Authorization": f"Basic {self.token}"})
        self.assertEqual(code, 401)

    def test_empty_clipboard_returns_204(self) -> None:
        code, _, body = self._request("GET", "/v1/clip/latest", headers=self._auth_headers())
        self.assertEqual(code, 204)
        self.assertEqual(body, b"")

    def test_text_round_trip(self) -> None:
        payload = "Hello from OPad Universal Clipboard — 日本語 & emoji 🚀".encode("utf-8")
        code, _, resp_body = self._request(
            "POST",
            "/v1/clip?kind=text&at=1700000000123",
            body=payload,
            headers=self._auth_headers({"X-Tailclip-Source": "copy", "X-Clip-From": "ipad-pro"}),
        )
        self.assertEqual(code, 200)
        parsed = json.loads(resp_body)
        self.assertTrue(parsed["ok"])
        self.assertEqual(parsed["kind"], "text")
        self.assertEqual(parsed["bytes"], len(payload))
        self.assertEqual(self.backend.writes, [("text", payload)])

        code, headers, body = self._request("GET", "/v1/clip/latest", headers=self._auth_headers())
        self.assertEqual(code, 200)
        self.assertEqual(body, payload)
        self.assertEqual(headers.get("X-Clip-Kind"), "text")
        self.assertEqual(headers.get("X-Clip-At"), "1700000000123")
        self.assertEqual(headers.get("X-Clip-From"), "ipad-pro")

    def test_png_image_round_trip(self) -> None:
        code, _, resp_body = self._request(
            "POST",
            "/v1/clip?kind=image&at=1700000005000",
            body=SAMPLE_PNG,
            headers=self._auth_headers({"X-Tailclip-Source": "watcher", "X-Clip-From": "ipad-pro"}),
        )
        self.assertEqual(code, 200)
        parsed = json.loads(resp_body)
        self.assertEqual(parsed["kind"], "image")
        self.assertEqual(parsed["bytes"], len(SAMPLE_PNG))
        self.assertEqual(self.backend.writes, [("image", SAMPLE_PNG)])

        code, headers, body = self._request("GET", "/v1/clip/latest", headers=self._auth_headers())
        self.assertEqual(code, 200)
        self.assertEqual(body, SAMPLE_PNG)
        self.assertEqual(headers.get("X-Clip-Kind"), "image")
        self.assertEqual(headers.get("Content-Type"), "image/png")
        self.assertEqual(headers.get("X-Clip-At"), "1700000005000")

    def test_local_clipboard_change_and_loop_prevention(self) -> None:
        self.backend.simulate_local_copy("text", b"copied on desktop")
        code, headers, body = self._request("GET", "/v1/clip/latest", headers=self._auth_headers())
        self.assertEqual(code, 200)
        self.assertEqual(body, b"copied on desktop")
        self.assertEqual(headers.get("X-Clip-Kind"), "text")
        self.assertEqual(headers.get("X-Clip-From"), "test-workstation")
        first_at = headers.get("X-Clip-At")

        # Duplicate POST of identical content does not trigger redundant OS write
        writes_before = len(self.backend.writes)
        code, _, _ = self._request(
            "POST",
            "/v1/clip?kind=text&at=9999999999999",
            body=b"copied on desktop",
            headers=self._auth_headers(),
        )
        self.assertEqual(code, 200)
        self.assertEqual(len(self.backend.writes), writes_before)

        # Repeated GET without local change preserves timestamp
        code, headers2, _ = self._request("GET", "/v1/clip/latest", headers=self._auth_headers())
        self.assertEqual(code, 200)
        self.assertEqual(headers2.get("X-Clip-At"), first_at)

        # Local image copy replaces previous text
        self.backend.simulate_local_copy("image", SAMPLE_PNG)
        code, headers3, body3 = self._request("GET", "/v1/clip/latest", headers=self._auth_headers())
        self.assertEqual(code, 200)
        self.assertEqual(headers3.get("X-Clip-Kind"), "image")
        self.assertEqual(body3, SAMPLE_PNG)

    def test_devices_endpoint(self) -> None:
        code, _, raw = self._request("GET", "/v1/devices", headers=self._auth_headers())
        self.assertEqual(code, 200)
        data = json.loads(raw)
        devices = data["devices"]
        self.assertEqual(len(devices), 2)
        self.assertEqual(devices[0]["name"], "test-workstation")
        self.assertTrue(devices[0]["self"])
        self.assertEqual(devices[0]["port"], self.port)
        self.assertEqual(devices[1]["address"], "192.168.1.42")
        self.assertFalse(devices[1]["self"])

    def test_validation_errors(self) -> None:
        code, _, _ = self._request("POST", "/v1/clip?kind=video&at=1", body=b"abc", headers=self._auth_headers())
        self.assertEqual(code, 400)

        code, _, _ = self._request("POST", "/v1/clip?kind=text&at=1", body=b"", headers=self._auth_headers())
        self.assertEqual(code, 400)

        code, _, _ = self._request("GET", "/v1/nonexistent", headers=self._auth_headers())
        self.assertEqual(code, 404)

    def test_auto_generated_token_file_permissions_and_reload(self) -> None:
        with tempfile.TemporaryDirectory(prefix="opad-clip-tok-") as tmp:
            tok_path = Path(tmp) / "opad-clip" / "token"
            tok1, created1 = opad_clip.load_or_create_token(None, tok_path, no_auth=False)
            self.assertTrue(created1)
            self.assertIsNotNone(tok1)
            assert tok1 is not None
            self.assertGreaterEqual(len(tok1), 24)
            if os.name == "posix":
                mode = stat.S_IMODE(tok_path.stat().st_mode)
                self.assertEqual(mode, 0o600)

            tok2, created2 = opad_clip.load_or_create_token(None, tok_path, no_auth=False)
            self.assertFalse(created2)
            self.assertEqual(tok2, tok1)

    def test_digest_matches_swift_contract(self) -> None:
        # Matches ClipSyncState.digest(.text, Data("hello".utf8)) = sha256(b"text\x00hello")
        import hashlib
        expected = hashlib.sha256(b"text\x00hello").hexdigest()
        self.assertEqual(opad_clip.clip_digest("text", b"hello"), expected)


    def test_file_clipboard_backend_round_trip_without_os_pasteboard(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            clip_file = Path(tmp) / "sandbox-clip.json"
            backend = opad_clip.detect_backend(backend="file", file_path=clip_file)
            self.assertEqual(backend.name, "file")
            self.assertIsNone(backend.read())
            backend.write("text", b"isolated-e2e-text")
            self.assertEqual(backend.read(), ("text", b"isolated-e2e-text"))
            png = b"\x89PNG\r\n\x1a\n" + b"\x00" * 12
            backend.write("image", png)
            self.assertEqual(backend.read(), ("image", png))
            with self.assertRaises(ValueError):
                opad_clip.detect_backend(backend="file", file_path=None)


    def test_zero_form_pair_cli_posts_clipboard_payload_without_leaking_token(self) -> None:
        import contextlib
        import io
        import http.server

        received = {}

        class MockPairHandler(http.server.BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args: object) -> None:
                return

            def do_POST(self) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length)
                data = json.loads(raw.decode("utf-8"))
                received["path"] = self.path
                received["body"] = data
                if data.get("code") != "654321":
                    body = b'{"ok":false,"error":"invalid pairing code"}'
                    self.send_response(403)
                else:
                    body = b'{"ok":true,"status":"confirm_on_ipad"}'
                    self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        srv = http.server.HTTPServer(("127.0.0.1", 0), MockPairHandler)
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            pair_port = srv.server_address[1]
            with tempfile.TemporaryDirectory(prefix="opad-clip-pair-") as tmp:
                tok_path = Path(tmp) / "token"
                out_buf = io.StringIO()
                err_buf = io.StringIO()
                with contextlib.redirect_stdout(out_buf), contextlib.redirect_stderr(err_buf):
                    rc = opad_clip.main([
                        "--pair", f"127.0.0.1:{pair_port}",
                        "--code", "654321",
                        "--pair-only",
                        "--advertise", "192.168.1.99",
                        "--port", "8480",
                        "--name", "lab-desktop",
                        "--token-file", str(tok_path),
                    ])
                self.assertEqual(rc, 0, err_buf.getvalue())
                tok_val = tok_path.read_text(encoding="utf-8").strip()
                self.assertGreaterEqual(len(tok_val), 24)
                self.assertEqual(received["path"], "/pair")
                self.assertEqual(received["body"]["code"], "654321")
                self.assertEqual(received["body"]["name"], "lab-desktop")
                self.assertEqual(received["body"]["clipboard"]["url"], "http://192.168.1.99:8480")
                self.assertEqual(received["body"]["clipboard"]["token"], tok_val)
                # Bearer token must NEVER appear in stdout or stderr during --pair!
                self.assertNotIn(tok_val, out_buf.getvalue())
                self.assertNotIn(tok_val, err_buf.getvalue())
                self.assertIn("Sent Universal Clipboard pairing request", out_buf.getvalue())

                # Wrong code -> 403 -> non-zero exit, token never leaked
                out_bad = io.StringIO()
                err_bad = io.StringIO()
                with contextlib.redirect_stdout(out_bad), contextlib.redirect_stderr(err_bad):
                    rc_bad = opad_clip.main([
                        "--pair", f"127.0.0.1:{pair_port}",
                        "--code", "000000",
                        "--pair-only",
                        "--advertise", "192.168.1.99",
                        "--token-file", str(tok_path),
                    ])
                self.assertNotEqual(rc_bad, 0)
                self.assertNotIn(tok_val, out_bad.getvalue())
                self.assertNotIn(tok_val, err_bad.getvalue())

                # Non-6-digit code -> rejected before network
                with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                    rc_fmt = opad_clip.main([
                        "--pair", f"127.0.0.1:{pair_port}",
                        "--code", "1234",
                        "--pair-only",
                        "--token-file", str(tok_path),
                    ])
                self.assertNotEqual(rc_fmt, 0)
        finally:
            srv.shutdown()
            srv.server_close()

if __name__ == "__main__":
    unittest.main()
