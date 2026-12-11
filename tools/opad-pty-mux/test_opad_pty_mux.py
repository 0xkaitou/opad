#!/usr/bin/env python3
"""End-to-end wire protocol tests for opad-pty-mux (native host or qemu-riscv64-static).
Usage:
  OPAD_MUX_BIN=/path/to/opad-pty-mux-host python3 test_opad_pty_mux.py
  OPAD_MUX_BIN=/path/to/opad-pty-mux-riscv64 OPAD_MUX_RUNNER=qemu-riscv64-static python3 test_opad_pty_mux.py
"""
import os
import shlex
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import time
import unittest

HDR = struct.Struct(">BII")
T_AUTH, T_OPEN, T_DATA, T_RESIZE, T_CLOSE, T_EXIT = 1, 2, 3, 4, 5, 6
T_SYNC_FILE, T_SYNC_SSH, T_SYNC_MANAGED, T_EXEC_PIPE, T_STDERR = 7, 8, 9, 10, 11


def send_frame(conn, typ, sid, payload=b""):
    conn.sendall(HDR.pack(typ, sid, len(payload)) + payload)


def recv_exact(conn, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = conn.recv(n - len(buf))
        if not chunk:
            raise EOFError("unexpected EOF")
        buf.extend(chunk)
    return bytes(buf)


def recv_frame(conn, timeout=5.0):
    conn.settimeout(timeout)
    raw = recv_exact(conn, 9)
    typ, sid, plen = HDR.unpack(raw)
    payload = recv_exact(conn, plen) if plen else b""
    return typ, sid, payload


class OpadPtyMuxTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = self.tmp.name
        self.bin = os.environ.get("OPAD_MUX_BIN") or os.path.join(
            os.path.dirname(os.path.abspath(__file__)), "build", "opad-pty-mux-host"
        )
        self.runner = os.environ.get("OPAD_MUX_RUNNER", "").strip()
        self.srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.srv.bind(("127.0.0.1", 0))
        self.srv.listen(4)
        self.port = self.srv.getsockname()[1]
        self.token = "tok-mux-test-1234"

        cmd = (shlex.split(self.runner) if self.runner else []) + [
            self.bin, "127.0.0.1", str(self.port), self.token
        ]
        env = dict(os.environ)
        env["OPAD_MUX_HOME"] = self.home
        env["OPAD_MUX_SHELL"] = "/bin/sh"
        env["OPAD_MUX_SSH_CONFIG"] = os.path.join(self.home, ".ssh", "config")
        env["OPAD_MUX_KEEP_PATH"] = "1"
        self.proc = subprocess.Popen(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.srv.settimeout(5.0)
        self.conn, _ = self.srv.accept()

        # First frame MUST be T_AUTH with exact token
        typ, sid, payload = recv_frame(self.conn)
        self.assertEqual(typ, T_AUTH)
        self.assertEqual(sid, 0)
        self.assertEqual(payload.decode(), self.token)

    def tearDown(self):
        try:
            self.conn.close()
        except OSError:
            pass
        try:
            self.srv.close()
        except OSError:
            pass
        try:
            self.proc.wait(timeout=3.0)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()
        for f in (self.proc.stdout, self.proc.stderr):
            if f: f.close()
        self.tmp.cleanup()

    def test_pty_open_data_resize_and_exit(self):
        send_frame(self.conn, T_OPEN, 1, struct.pack(">HH", 100, 30))
        send_frame(self.conn, T_DATA, 1, b"echo MUX_PTY_OK; stty size\n")
        collected = bytearray()
        deadline = time.time() + 5.0
        while time.time() < deadline and b"30 100" not in collected:
            typ, sid, payload = recv_frame(self.conn, timeout=2.0)
            if typ == T_DATA and sid == 1:
                collected.extend(payload)
        self.assertIn(b"MUX_PTY_OK", collected)

        # Resize PTY and verify new dimensions via stty size
        send_frame(self.conn, T_RESIZE, 1, struct.pack(">HH", 132, 42))
        time.sleep(0.05)
        send_frame(self.conn, T_DATA, 1, b"stty size; exit 7\n")
        got_exit = None
        out2 = bytearray()
        deadline = time.time() + 5.0
        while time.time() < deadline and got_exit is None:
            typ, sid, payload = recv_frame(self.conn, timeout=2.0)
            if sid != 1:
                continue
            if typ == T_DATA:
                out2.extend(payload)
            elif typ == T_EXIT:
                got_exit = struct.unpack(">i", payload)[0]
        self.assertIn(b"42 132", out2)
        self.assertEqual(got_exit, 7)

    def test_sync_file_ssh_and_managed_blocks(self):
        # 1. T_SYNC_FILE
        fpath = os.path.join(self.home, "sub", "hello.txt")
        fb = fpath.encode()
        send_frame(self.conn, T_SYNC_FILE, 0, struct.pack(">HH", len(fb), 0o640) + fb + b"hello-world")

        # 2. T_SYNC_SSH (preserves existing user block + updates managed block with mode 0600)
        ssh_dir = os.path.join(self.home, ".ssh")
        os.makedirs(ssh_dir, exist_ok=True)
        ssh_cfg = os.path.join(ssh_dir, "config")
        with open(ssh_cfg, "w") as f:
            f.write("Host custom\n  HostName 1.2.3.4\n")
        block1 = "# BEGIN OPAD MANAGED HOSTS\nHost box1\n  HostName 10.0.0.1\n# END OPAD MANAGED HOSTS"
        send_frame(self.conn, T_SYNC_SSH, 0, block1.encode())
        block2 = "# BEGIN OPAD MANAGED HOSTS\nHost box2\n  HostName 10.0.0.2\n# END OPAD MANAGED HOSTS"
        send_frame(self.conn, T_SYNC_SSH, 0, block2.encode())

        # 3. T_SYNC_MANAGED
        mpath = os.path.join(self.home, "AGENTS.md")
        with open(mpath, "w") as f:
            f.write("User Header\n")
        mb = mpath.encode()
        bm = b"<!-- OPAD-BEGIN -->"
        em = b"<!-- OPAD-END -->"
        blk = b"<!-- OPAD-BEGIN -->\nManaged v2\n<!-- OPAD-END -->"
        send_frame(
            self.conn, T_SYNC_MANAGED, 0,
            struct.pack(">HHHH", len(mb), 0o644, len(bm), len(em)) + mb + bm + em + blk
        )

        # Synchronize via a quick exec_pipe roundtrip
        cwd = self.home.encode()
        send_frame(self.conn, T_EXEC_PIPE, 99, struct.pack(">H", len(cwd)) + cwd + b"true")
        while True:
            typ, sid, _ = recv_frame(self.conn)
            if typ == T_EXIT and sid == 99:
                break

        with open(fpath, "rb") as f:
            self.assertEqual(f.read(), b"hello-world")
        self.assertEqual(stat.S_IMODE(os.stat(fpath).st_mode), 0o640)

        with open(ssh_cfg, "r") as f:
            ssh_text = f.read()
        self.assertIn("Host custom", ssh_text)
        self.assertNotIn("box1", ssh_text)
        self.assertIn("box2", ssh_text)
        self.assertEqual(stat.S_IMODE(os.stat(ssh_cfg).st_mode), 0o600)

        with open(mpath, "r") as f:
            mtext = f.read()
        self.assertIn("User Header", mtext)
        self.assertIn("Managed v2", mtext)

    def test_exec_pipe_stdout_stderr_cwd_exit_and_cancel(self):
        subdir = os.path.join(self.home, "work")
        os.makedirs(subdir, exist_ok=True)
        cwd = subdir.encode()
        cmd = b"pwd; echo OUT_LINE; echo ERR_LINE >&2; exit 42"
        send_frame(self.conn, T_EXEC_PIPE, 10, struct.pack(">H", len(cwd)) + cwd + cmd)

        stdout = bytearray()
        stderr = bytearray()
        exit_code = None
        while exit_code is None:
            typ, sid, payload = recv_frame(self.conn)
            if sid != 10:
                continue
            if typ == T_DATA:
                stdout.extend(payload)
            elif typ == T_STDERR:
                stderr.extend(payload)
            elif typ == T_EXIT:
                exit_code = struct.unpack(">i", payload)[0]

        self.assertIn(subdir.encode(), stdout)
        self.assertIn(b"OUT_LINE", stdout)
        self.assertIn(b"ERR_LINE", stderr)
        self.assertEqual(exit_code, 42)

        # Cancel a long-running exec_pipe via T_CLOSE (must terminate process group cleanly without T_EXIT)
        send_frame(self.conn, T_EXEC_PIPE, 11, struct.pack(">H", len(cwd)) + cwd + b"echo STARTED; sleep 30")
        got_started = False
        while not got_started:
            typ, sid, payload = recv_frame(self.conn)
            if sid == 11 and typ == T_DATA and b"STARTED" in payload:
                got_started = True
        send_frame(self.conn, T_CLOSE, 11, b"")
        # Run another quick pipe to confirm event loop stayed healthy & no T_EXIT leaked for sid 11
        send_frame(self.conn, T_EXEC_PIPE, 12, struct.pack(">H", len(cwd)) + cwd + b"echo ALIVE")
        got_12 = False
        while not got_12:
            typ, sid, payload = recv_frame(self.conn)
            self.assertNotEqual(sid, 11, "closed pipe must not emit T_EXIT")
            if sid == 12 and typ == T_EXIT:
                self.assertEqual(struct.unpack(">i", payload)[0], 0)
                got_12 = True


if __name__ == "__main__":
    unittest.main()
