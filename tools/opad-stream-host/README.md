# opad-stream-host (OPADSTREAM v1)

100% MIT-licensed, zero-dependency Python 3 low-latency NVENC direct-UDP streaming host for Arch/Omarchy Linux.

## Quick Start

```bash
install -m 755 tools/opad-stream-host/opad-stream-host ~/.local/bin/opad-stream-host
opad-stream-host --width 1920 --height 1200 --fps 120 --bitrate 25 --codec hevc --port 8495 --session-id 12345 --app test-pattern
```

## Modes (`--app`)
- `test-pattern`: Real-time paced 120fps NVENC HEVC `testsrc2` stream for zero-display benchmarking.
- `desktop`: Live PipeWire (`OPAD_PIPEWIRE_NODE` + GStreamer `pipewiresrc ! nvh265enc`) or X11/XWayland capture.
- `steam` / `heroic`: Launches inside `gamescope -W W -H H -r FPS --force-grab-cursor` (pass `--headless` for invisible off-screen Vulkan rendering).

## Wire Protocol (`OPS1`)
- Big-endian network byte order, magic `OPS1` (`0x4F 0x50 0x53 0x31`).
- Video (`0x01` HEVC / `0x02` H.264): 28-byte header + `<=1200B` Annex-B chunks; VPS/SPS/PPS automatically cached and prepended before every IDR keyframe.
- Audio (`0x10`): 24-byte header + 960B PCM16 LE 48kHz stereo (5ms frames via PipeWire `parec`/`pw-record`).
- Control & Input (`0x20` HELLO, `0x21` REQUEST_IDR, `0x22`/`0x23` PING/PONG, `0x30` KEY, `0x31` MOUSE_REL, `0x32` MOUSE_ABS, `0x33` GAMEPAD): 16-byte header + payload, strictly filtered by `session_id`, injected via user-space `/dev/uinput`.
