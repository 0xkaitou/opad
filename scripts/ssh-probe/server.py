"""Local SSH test fixture. All credentials are generated for a single run."""

import asyncio
import base64
import os
import tempfile
from pathlib import Path

import asyncssh


class Server(asyncssh.SSHServer):
    def __init__(self, password, public_key, root):
        self.root = root
        self.password = password
        self.public_key = public_key

    def connection_requested(self, dest_host, dest_port, orig_host, orig_port):
        return dest_host == "127.0.0.1" and dest_port == self.web_port

    def begin_auth(self, username):
        return True

    def password_auth_supported(self):
        return True

    def public_key_auth_supported(self):
        return True

    def validate_password(self, username, password):
        return username == "fixture-pass" and password == self.password

    def validate_public_key(self, username, key):
        if username == "fixture-generated":
            try:
                return key == asyncssh.read_public_key(self.root / "generated.pub")
            except (OSError, ValueError):
                return False
        return username == "fixture-key" and key == self.public_key


async def inject_hardware_chords():
    device = Path("Fixtures/hid-device").read_text()
    # US keyboard HID usages, sent by the host to the dedicated simulator.
    for modifier, key in [(226, 11), (224, 44), (225, 43), (224, 6)]:
        driver = await asyncio.create_subprocess_exec(
            "axe", "key-combo", "--modifiers", str(modifier),
            "--key", str(key), "--udid", device,
        )
        if await driver.wait() != 0:
            raise RuntimeError("Simulator key injection failed")


async def process_terminal(process):
    if process.term_type != "xterm-256color":
        process.exit(1)
        return
    resize_count = 0
    while True:
        try:
            line = await process.stdin.readline()
        except asyncssh.TerminalSizeChanged as size:
            resize_count += 1
            process.stdout.write(f"\x1b]0;resize:{resize_count}:{size.width}x{size.height}\x07")
            continue
        if not line:
            return
        marker = line.strip()
        if marker == "upload-wire":
            process.channel.set_line_mode(False)
            process.stdout.write("\x1b]0;upload-ready\x07")
            path = (await process.stdin.readuntil(" ")).strip()
            try:
                await asyncio.wait_for(process.stdin.read(1), timeout=0.2)
                result = "unexpected-input"
            except asyncio.TimeoutError:
                result = "upload-received:" + path
            process.stdout.write(f"\x1b]0;{result}\x07")
            continue
        if marker == "size-report":
            width, height, _, _ = process.get_terminal_size()
            process.stdout.write(f"\x1b]0;report:{resize_count}:{width}x{height}\x07")
            continue
        if marker in {"raw-fixture", "raw-hid-fixture"}:
            process.channel.set_line_mode(False)
            process.stdout.write("\x1b]0;raw-ready\x07")
            if marker == "raw-hid-fixture":
                await inject_hardware_chords()
            # Read the exact control sequence before the server's line editor.
            keys = await process.stdin.readexactly(5)
            process.stdout.write(f"\x1b]0;wire:{keys.encode('utf-8').hex()}\x07")
            continue
        if marker == "late-drop-fixture":
            process.stdout.write("\x1b]0;drop-armed\x07")
            await asyncio.sleep(0.5)
            process.channel.get_connection().abort()
            return
        if marker == "close-fixture":
            process.exit(0)
            return
        if marker in {"attach-fixture", "input-fixture", "again-fixture"}:
            # SwiftTerm reports this OSC title change only after receiving the bytes.
            process.stdout.write(f"\x1b]0;{marker}\x07")


async def main():
    files = Path("Fixtures")
    private_key = asyncssh.generate_private_key("ssh-ed25519")
    public_key = asyncssh.read_public_key(files / "client.pub")
    password = (files / "password").read_text().strip()
    (files / "host.pub").write_bytes(private_key.export_public_key())
    async def http(reader, writer):
        await reader.readuntil(b"\r\n\r\n")
        writer.write(b"HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\nforward")
        await writer.drain()
        writer.close()
    web = await asyncio.start_server(http, "127.0.0.1", 0)
    Server.web_port = web.sockets[0].getsockname()[1]
    (files / "web-port").write_text(str(Server.web_port))
    root = Path(tempfile.mkdtemp(prefix="sftp-", dir=".")).resolve()
    (root / "tmp").mkdir()
    (root / "colors.toml").write_bytes((files / "good.toml").read_bytes())
    (root / "broken.toml").write_text("invalid")
    (root / "paper.png").write_bytes(base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aQVEAAAAASUVORK5CYII="))
    os.symlink("paper.png", root / "background")
    server = await asyncssh.create_server(
        lambda: Server(password, public_key, root),
        "127.0.0.1",
        0,
        server_host_keys=[private_key],
        process_factory=process_terminal,
        sftp_factory=lambda channel: asyncssh.SFTPServer(channel, chroot=os.fsencode(root)),
    )
    (files / "port").write_text(str(server.get_port()))
    await server.wait_closed()


if __name__ == "__main__":
    asyncio.run(main())
