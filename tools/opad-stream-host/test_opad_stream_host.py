#!/usr/bin/env python3
"""Unit tests for opad-stream-host (OPADSTREAM v1 wire protocol, Annex-B NALU framing, UDP PING/PONG, uinput)."""

import importlib.machinery
import importlib.util
import pathlib
import socket
import struct
import threading
import time
import unittest
from unittest import mock

SCRIPT_PATH = pathlib.Path(__file__).resolve().parent / "opad-stream-host"
loader = importlib.machinery.SourceFileLoader("opad_stream_host", str(SCRIPT_PATH))
spec = importlib.util.spec_from_loader(loader.name, loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)


class TestOPS1Protocol(unittest.TestCase):
    def test_header_sizes_and_video_chunking(self):
        self.assertEqual(mod.VIDEO_HEADER.size, 28)
        self.assertEqual(mod.AUDIO_HEADER.size, 24)
        self.assertEqual(mod.CTRL_HEADER.size, 16)

        payload = bytes(range(256)) * 12  # 3072 bytes -> 3 chunks (1200 + 1200 + 672)
        pkts = mod.pack_video_packets(
            au_bytes=payload,
            codec_kind=mod.KIND_VIDEO_HEVC,
            flags=mod.VIDEO_FLAG_KEYFRAME | mod.VIDEO_FLAG_CONFIG,
            session_id=0x11223344,
            frame_id=42,
            pts_us=987654321,
        )
        self.assertEqual(len(pkts), 3)
        reassembled = bytearray()
        for idx, pkt in enumerate(pkts):
            self.assertLessEqual(len(pkt), 28 + 1200)
            magic, kind, flags, p_idx, p_cnt, res, sid, fid, pts = mod.VIDEO_HEADER.unpack_from(pkt, 0)
            self.assertEqual(magic, b"OPS1")
            self.assertEqual(kind, 0x01)
            self.assertEqual(flags, 0x03)
            self.assertEqual(p_idx, idx)
            self.assertEqual(p_cnt, 3)
            self.assertEqual(res, 0)
            self.assertEqual(sid, 0x11223344)
            self.assertEqual(fid, 42)
            self.assertEqual(pts, 987654321)
            reassembled.extend(pkt[28:])
        self.assertEqual(bytes(reassembled), payload)

    def test_audio_packet_framing(self):
        pcm = b"\x01\x02" * 480  # 960 bytes
        pkt = mod.pack_audio_packet(pcm, session_id=77, seq=9, pts_us=123456)
        self.assertEqual(len(pkt), 24 + 960)
        magic, kind, flags, frames, sid, seq, pts = mod.AUDIO_HEADER.unpack_from(pkt, 0)
        self.assertEqual(magic, b"OPS1")
        self.assertEqual(kind, 0x10)
        self.assertEqual(flags, 0)
        self.assertEqual(frames, 240)
        self.assertEqual(sid, 77)
        self.assertEqual(seq, 9)
        self.assertEqual(pts, 123456)
        self.assertEqual(pkt[24:], pcm)

    def test_hevc_annexb_prepends_vps_sps_pps_before_every_idr(self):
        asm = mod.AnnexBAccessUnitAssembler("hevc")
        # HEVC nal_type = (b0 >> 1) & 0x3f
        vps = bytes([(32 << 1), 0x01, 0xAA])
        sps = bytes([(33 << 1), 0x01, 0xBB])
        pps = bytes([(34 << 1), 0x01, 0xCC])
        aud = bytes([(35 << 1), 0x01, 0x10])
        idr1 = bytes([(19 << 1), 0x01, 0x11, 0x22])
        pframe = bytes([(1 << 1), 0x01, 0x33, 0x44])
        idr2 = bytes([(20 << 1), 0x01, 0x55, 0x66])  # second IDR WITHOUT inline VPS/SPS/PPS!

        stream = (
            b"\x00\x00\x00\x01" + aud +
            b"\x00\x00\x00\x01" + vps +
            b"\x00\x00\x00\x01" + sps +
            b"\x00\x00\x00\x01" + pps +
            b"\x00\x00\x00\x01" + idr1 +
            b"\x00\x00\x00\x01" + aud +
            b"\x00\x00\x00\x01" + pframe +
            b"\x00\x00\x00\x01" + aud +
            b"\x00\x00\x00\x01" + idr2
        )
        frames = asm.feed(stream) + asm.finish()
        self.assertEqual(len(frames), 3)

        au1, f1 = frames[0]
        self.assertEqual(f1, mod.VIDEO_FLAG_KEYFRAME | mod.VIDEO_FLAG_CONFIG)
        self.assertIn(vps, au1)
        self.assertIn(sps, au1)
        self.assertIn(pps, au1)
        self.assertIn(idr1, au1)

        au2, f2 = frames[1]
        self.assertEqual(f2, 0)
        self.assertIn(pframe, au2)

        au3, f3 = frames[2]
        # Must prepend cached VPS+SPS+PPS before idr2 automatically!
        self.assertEqual(f3, mod.VIDEO_FLAG_KEYFRAME | mod.VIDEO_FLAG_CONFIG)
        self.assertTrue(au3.startswith(b"\x00\x00\x00\x01" + vps + b"\x00\x00\x00\x01" + sps + b"\x00\x00\x00\x01" + pps))
        self.assertTrue(au3.endswith(b"\x00\x00\x00\x01" + idr2))

    def test_h264_annexb_prepends_sps_pps_before_idr(self):
        asm = mod.AnnexBAccessUnitAssembler("h264")
        sps = bytes([0x67, 0x42, 0x00, 0x1E])
        pps = bytes([0x68, 0xCE, 0x38, 0x80])
        idr = bytes([0x65, 0x88, 0x84])
        pframe = bytes([0x41, 0x9A, 0x01])
        idr2 = bytes([0x65, 0x99, 0x77])

        stream = (
            b"\x00\x00\x01" + sps +
            b"\x00\x00\x01" + pps +
            b"\x00\x00\x01" + idr +
            b"\x00\x00\x01" + pframe +
            b"\x00\x00\x01" + idr2
        )
        frames = asm.feed(stream) + asm.finish()
        self.assertEqual(len(frames), 3)
        self.assertEqual(frames[0][1], mod.VIDEO_FLAG_KEYFRAME | mod.VIDEO_FLAG_CONFIG)
        self.assertEqual(frames[1][1], 0)
        self.assertEqual(frames[2][1], mod.VIDEO_FLAG_KEYFRAME | mod.VIDEO_FLAG_CONFIG)
        self.assertIn(sps, frames[2][0])
        self.assertIn(pps, frames[2][0])
        self.assertIn(idr2, frames[2][0])

    def test_udp_ping_pong_and_session_filtering_and_idr_resend(self):
        sid = 0xCAFEBABE
        host = mod.OPadStreamHost(
            width=1920,
            height=1200,
            fps=120,
            bitrate_mbps=25,
            codec="hevc",
            port=0,
            session_id=sid,
            app="test-pattern",
            enable_audio=False,
            enable_uinput=False,
            bind_host="127.0.0.1",
        )
        # Seed cached IDR so HELLO / REQUEST_IDR immediately replies with it
        sample_idr = b"\x00\x00\x00\x01" + bytes([(19 << 1), 0x01, 0xDE, 0xAD])
        host._last_idr = (sample_idr, mod.VIDEO_FLAG_KEYFRAME | mod.VIDEO_FLAG_CONFIG)

        t = threading.Thread(target=host._control_loop, daemon=True)
        t.start()
        client = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        client.settimeout(1.0)
        try:
            addr = ("127.0.0.1", host.bound_port)

            # 1. Wrong session_id PING must be ignored
            bad_ping = mod.CTRL_HEADER.pack(b"OPS1", mod.KIND_CTRL_PING, b"\x00\x00\x00", 0xDEAD0000, 1) + mod.PING_BODY.pack(555)
            client.sendto(bad_ping, addr)
            client.settimeout(0.15)
            with self.assertRaises(socket.timeout):
                client.recvfrom(2048)

            # 2. Valid PING -> immediate 24-byte PONG with identical timestamp
            client.settimeout(1.0)
            ts = mod.monotonic_us()
            good_ping = mod.CTRL_HEADER.pack(b"OPS1", mod.KIND_CTRL_PING, b"\x00\x00\x00", sid, 7) + mod.PING_BODY.pack(ts)
            client.sendto(good_ping, addr)
            pong, _ = client.recvfrom(2048)
            self.assertEqual(len(pong), 24)
            magic, kind, _res, r_sid, r_seq = mod.CTRL_HEADER.unpack_from(pong, 0)
            (r_ts,) = mod.PING_BODY.unpack_from(pong, 16)
            self.assertEqual((magic, kind, r_sid, r_seq, r_ts), (b"OPS1", mod.KIND_CTRL_PONG, sid, 7, ts))

            # 3. HELLO registers client and immediately bursts cached IDR
            hello = mod.CTRL_HEADER.pack(b"OPS1", mod.KIND_CTRL_HELLO, b"\x00\x00\x00", sid, 8)
            client.sendto(hello, addr)
            vid_pkt, _ = client.recvfrom(2048)
            self.assertEqual(vid_pkt[:4], b"OPS1")
            self.assertEqual(vid_pkt[28:], sample_idr)
        finally:
            client.close()
            host.shutdown()
            t.join(timeout=1.0)

    def test_uinput_event_and_gamepad_encoding(self):
        ev = mod.encode_input_event(mod.EV_KEY, 30, 1, now_us=1_500_250)
        self.assertEqual(len(ev), 24)
        sec, usec, etype, code, val = mod.INPUT_EVENT.unpack(ev)
        self.assertEqual((sec, usec, etype, code, val), (1, 500250, mod.EV_KEY, 30, 1))

        # A (bit 0) + Start (bit 7) + D-pad Up (bit 11) + D-pad Right (bit 14)
        buttons = (1 << 0) | (1 << 7) | (1 << 11) | (1 << 14)
        events = mod.encode_gamepad_events(buttons, lt=180, rt=255, lx=-12000, ly=12000, rx=500, ry=-500)
        ev_map = {(t, c): v for t, c, v in events}
        self.assertEqual(ev_map[(mod.EV_KEY, mod.BTN_SOUTH)], 1)
        self.assertEqual(ev_map[(mod.EV_KEY, mod.BTN_EAST)], 0)
        self.assertEqual(ev_map[(mod.EV_KEY, mod.BTN_START)], 1)
        self.assertEqual(ev_map[(mod.EV_ABS, mod.ABS_HAT0X)], 1)
        self.assertEqual(ev_map[(mod.EV_ABS, mod.ABS_HAT0Y)], -1)
        self.assertEqual(ev_map[(mod.EV_ABS, mod.ABS_Z)], 180)
        self.assertEqual(ev_map[(mod.EV_ABS, mod.ABS_RZ)], 255)
        self.assertEqual(ev_map[(mod.EV_ABS, mod.ABS_X)], -12000)
        self.assertEqual(events[-1], (mod.EV_SYN, mod.SYN_REPORT, 0))

    def test_build_video_command_prefers_gpu_screen_recorder(self):
        with mock.patch.object(mod, "detect_gsr_monitor", return_value="HDMI-A-1"):
            cmd = mod.build_video_command(
                app="desktop",
                width=1920,
                height=1200,
                fps=120,
                bitrate_mbps=25,
                encoder="hevc_nvenc",
                codec="hevc",
            )
        self.assertEqual(cmd[0], "gpu-screen-recorder")
        self.assertIn("HDMI-A-1", cmd)
        self.assertIn("1920x1200", cmd)
        self.assertIn("25000", cmd)
        self.assertIn("aud=1;flags=-global_header;zerolatency=1", cmd)
        self.assertIn("flush_packets=1", cmd)
        self.assertIn("/dev/stdout", cmd)

        with mock.patch.object(mod, "detect_gsr_monitor", return_value="HDMI-A-1"), \
             mock.patch.object(mod, "is_steam_game_running", return_value=False), \
             mock.patch.object(mod.shutil, "which", side_effect=lambda b: f"/usr/bin/{b}"):
            steam_live = mod.build_app_launcher_command("steam", 1920, 1200, 120, headless=False)
            steam_headless = mod.build_app_launcher_command("steam", 1920, 1200, 120, headless=True)
        self.assertEqual(steam_live, ["steam", "steam://open/bigpicture"])
        self.assertEqual(steam_headless[0], "/usr/bin/gamescope")
        self.assertIn("--headless" if False else "headless", steam_headless)


    def test_steam_game_running_detection_skips_big_picture(self):
        active_clients = '[{"class": "steam_app_2767030", "initialClass": "steam_app_2767030"}]'
        idle_clients = '[{"class": "steam", "initialClass": "steam"}, {"class": "Alacritty"}]'
        self.assertTrue(mod.is_steam_game_running(hyprctl_clients_json=active_clients, ps_output=""))
        self.assertFalse(mod.is_steam_game_running(hyprctl_clients_json=idle_clients, ps_output="bash\nsteam\n"))
        self.assertTrue(
            mod.is_steam_game_running(
                hyprctl_clients_json="[]",
                ps_output="reaper SteamLaunch AppId=2767030 -- proton run\n",
            )
        )

    def test_hyprland_app_isolator_selects_empty_ws_and_prefers_game_window(self):
        iso = mod.HyprlandAppIsolator("steam", 1920, 1200, 120)
        iso.hypr_available = True
        iso.prev_ws = 1
        with mock.patch.object(iso, "_hypr_json", return_value=[{"id": 1, "windows": 2}, {"id": 9, "windows": 1}]):
            self.assertEqual(iso._pick_empty_workspace(), 10)

        clients = [
            {"workspace": {"id": 1}, "class": "steam", "title": "Steam Big Picture Mode", "fullscreen": 0, "address": "0x1"},
            {"workspace": {"id": 9}, "class": "steam_app_2767030", "title": "Marvel Rivals", "fullscreen": 0, "address": "0x2"},
        ]
        target = iso._find_target_client(clients)
        self.assertIsNotNone(target)
        self.assertEqual(target["address"], "0x2")
        self.assertTrue(iso._has_active_steam_game(clients))

        # Without a game, prefers Steam Big Picture Mode
        bp_only = [
            {"workspace": {"id": 1}, "class": "steam", "title": "Steam", "fullscreen": 0, "address": "0x3"},
            {"workspace": {"id": 1}, "class": "steam", "title": "Steam Big Picture Mode", "fullscreen": 0, "address": "0x4"},
        ]
        self.assertEqual(iso._find_target_client(bp_only)["address"], "0x4")
        self.assertFalse(iso._has_active_steam_game(bp_only))

    def test_hyprland_isolator_dispatch_fallback_trap_and_teardown(self):
        iso = mod.HyprlandAppIsolator("steam", 1920, 1200, 120)
        iso.hypr_available = True
        iso.prev_ws = 1
        iso.isolated_ws = 9

        # 1. Lua dispatch succeeds -> no classic fallback needed
        calls = []
        def fake_run_lua(cmd, **kwargs):
            calls.append(cmd)
            return mock.Mock(returncode=0, stdout="ok\n")

        with mock.patch.object(mod.subprocess, "run", side_effect=fake_run_lua):
            self.assertTrue(iso._focus_workspace(9))
        self.assertEqual(calls, [["hyprctl", "dispatch", "hl.dsp.focus({ workspace = \"9\" })"]])

        # 2. Lua dispatch errors -> automatically falls back to classic hyprctl syntax
        calls.clear()
        def fake_run_fallback(cmd, **kwargs):
            calls.append(cmd)
            if len(calls) == 1:
                return mock.Mock(returncode=0, stdout="error: unknown lua dispatcher\n")
            return mock.Mock(returncode=0, stdout="ok\n")

        with mock.patch.object(mod.subprocess, "run", side_effect=fake_run_fallback):
            self.assertTrue(iso._focus_workspace(9))
        self.assertEqual(calls[1], ["hyprctl", "dispatch", "workspace", "9"])

        # 3. maintain_once traps newly spawned steam_app_* game onto isolated_ws and forces fullscreen
        trapped_calls = []
        game_client = {"workspace": {"id": 2}, "class": "steam_app_2767030", "title": "Game", "fullscreen": 0, "address": "0xabc"}
        with mock.patch.object(iso, "_hypr_json", return_value=[game_client]), \
             mock.patch.object(iso, "_move_window_to_ws", side_effect=lambda a, w: trapped_calls.append(("move", a, w)) or True), \
             mock.patch.object(iso, "_focus_workspace", side_effect=lambda w: trapped_calls.append(("ws", w)) or True), \
             mock.patch.object(iso, "_focus_window", side_effect=lambda a: trapped_calls.append(("focus", a)) or True), \
             mock.patch.object(iso, "_set_fullscreen_edge_to_edge", side_effect=lambda a: trapped_calls.append(("fs", a)) or True), \
             mock.patch.object(mod.time, "sleep"):
            iso.maintain_once()
        self.assertIn(("move", "0xabc", 9), trapped_calls)
        self.assertIn(("fs", "0xabc"), trapped_calls)

        # 4. teardown runs graceful steam -shutdown and restores prev_ws (1)
        teardown_cmds = []
        restored_ws = []
        with mock.patch.object(mod.shutil, "which", return_value="/usr/bin/steam"), \
             mock.patch.object(mod.subprocess, "run", side_effect=lambda cmd, **kw: teardown_cmds.append(cmd) or mock.Mock(returncode=0)), \
             mock.patch.object(iso, "_is_steam_running", return_value=False), \
             mock.patch.object(iso, "_focus_workspace", side_effect=lambda w: restored_ws.append(w) or True):
            iso.teardown()
        self.assertIn(["steam", "-shutdown"], teardown_cmds)
        self.assertEqual(restored_ws, [1])


if __name__ == "__main__":
    unittest.main(verbosity=2)
