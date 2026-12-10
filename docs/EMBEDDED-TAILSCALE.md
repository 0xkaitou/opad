# Optional Embedded Userspace Tailscale (`OPAD_TSNET`)

OPad can optionally embed userspace Tailscale (`tsnet` via `tailscale/libtailscale`) inside the app process so SSH tiles reach tailnet hosts without a separate VPN app, NetworkExtension entitlement, or system VPN profile.

Default open-source builds compile and pass tests without Go or `libtailscale.xcframework`. When `OPAD_TSNET` is unset, no Go code is linked, normal hosts route directly, and enabling embedded Tailscale in Settings displays:

> `Embedded mesh not built into this binary — run scripts/build-tsnet-xcframework.sh`

## Build the XCFramework

Requires Xcode command-line tools and Go (`CGO_ENABLED=1`):

```bash
scripts/build-tsnet-xcframework.sh
```

The script downloads the pinned `tailscale/libtailscale` source archive, verifies its SHA-256 digest (`THIRD_PARTY.md`), builds `ios-arm64` and `ios-arm64-simulator` static archives, and writes `Vendor/libtailscale.xcframework` (gitignored).

Enable linking in `Local.xcconfig` (also gitignored):

```xcconfig
OPAD_TSNET = YES
```

Then regenerate or build with Xcode as usual.

## Configuration (`omarchy-pad.json`)

```json
{
  "tailscale": {
    "enabled": true,
    "hostname": "opad",
    "controlURL": "https://headscale.example.org",
    "ephemeral": false,
    "hosts": ["*.ts.net", "workstation"]
  },
  "hosts": [
    {
      "name": "workstation",
      "hostname": "workstation.example.ts.net",
      "username": "dev",
      "viaTailscale": true
    }
  ]
}
```

- `controlURL` is optional; omit it for standard Tailscale or set an `https://` URL for a self-hosted Headscale coordination server.
- Per-host `viaTailscale: true` (or `tailnet: true`) routes that host through the in-process `127.0.0.1` loopback bridge.
- SSH host-key verification and Ed25519 / password authentication remain end-to-end inside Citadel.

## Zero-UI Auth-Key Setup (Guided-Access-Safe)

1. Write a single Tailscale auth key (`tskey-auth-...`) or Headscale pre-auth key to `Documents/tailscale-authkey.import` (for example via Files or USB-C file sharing).
2. On launch, OPad imports the key into Keychain (`tailscale/authkey`) and deletes the plaintext file from `Documents/`.

If no auth key is stored, interactive sign-in opens inside an **in-app OPad Web tile** (never Safari, never leaving Guided Access) and automatically closes the tile once authentication completes.

## Userspace Constraints & Privacy

- **Userspace-only:** Only OPad sees the tailnet; Safari and other iPad apps are unaffected.
- **No telemetry:** OPad sets `TS_NO_LOGS_NO_SUPPORT=true` and discards `tsnet` logs (`tailscale_set_logfd(sd, -1)`).
- **Backup exclusion:** `tsnet` node state lives inside Application Support and is marked excluded from iCloud/iTunes backup.
- **Background lifecycle:** When backgrounded with no active tailnet connections, the userspace node stops after 60 seconds and reconnects on foreground.
