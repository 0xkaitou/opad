#!/usr/bin/env bash
set -euo pipefail
umask 077
usage() {
  cat <<'HELP'
Usage: seed-ssh.sh --device ID --host HOST --user USER [--bundle ID]
                   [--tailscale-host ADDRESS] [--name LABEL] [--port N] [--attach COMMAND]

Authorizes a dedicated Ed25519 key using your existing SSH access to USER@HOST.
If provided, --tailscale-host is the address OPad uses to reach the same server.
The default bundle is the single installed app named OPad. The paired device
must be unlocked. Linux requires pymobiledevice3 with its developer tunnel
available for relaunch. Local key and configuration are stored under local/.
HELP
}
die() { echo "$*" >&2; exit 1; }
device='' bundle='' host='' user='' name='' port=22 attach='' endpoint=''
while (($#)); do
  case "$1" in
    --device|--bundle|--host|--user|--name|--port|--attach|--tailscale-host)
      (($# >= 2)) && [[ -n $2 && $2 != --* ]] || die "Missing value for $1"
      case "$1" in
        --device) device=$2 ;; --bundle) bundle=$2 ;; --host) host=$2 ;;
        --user) user=$2 ;; --name) name=$2 ;; --port) port=$2 ;; --attach) attach=$2 ;;
        --tailscale-host) endpoint=$2 ;;
      esac
      shift 2 ;;
    -h|--help) usage; exit ;;
    *) die "Unknown option: $1" ;;
  esac
done
[[ -n $device && -n $host && -n $user ]] || die "Need --device, --host and --user"
[[ $device != -* && $device != *[[:cntrl:]]* ]] || die "Invalid device identifier"
[[ $user =~ ^[a-zA-Z0-9_][a-zA-Z0-9._-]*$ ]] || die "Invalid SSH username"
[[ $port =~ ^[0-9]{1,5}$ ]] && ((10#$port >= 1 && 10#$port <= 65535)) || die "Port must be 1–65535"
port=$((10#$port))
endpoint=${endpoint:-$host}
python3 - "$host" "$endpoint" <<'PY'
import ipaddress, re, sys
for value in sys.argv[1:]:
    if not re.fullmatch(r"[a-zA-Z0-9_.:%-]+", value):
        sys.exit("Invalid host address")
    try:
        ipaddress.ip_address(value)
    except ValueError:
        labels = value.rstrip(".").split(".")
        if len(value) > 254 or not all(re.fullmatch(r"[A-Za-z0-9](?:[-A-Za-z0-9]{0,61}[A-Za-z0-9])?", label) for label in labels):
            sys.exit("Expected a hostname or IP address")
PY
dir=$(cd "$(dirname "$0")/.." && pwd)/local
mkdir -p "$dir"
[[ ! -L $dir && -O $dir ]] || die "Expected a local staging directory owned by the current user"
key="$dir/opad_ed25519"
config="$dir/omarchy-pad.json"
for item in "$key" "$key.pub" "$config"; do [[ ! -L $item ]] || die "Unexpected symbolic link: $item"; done
lock="$dir/.seed-ssh.lock"
mkdir "$lock" || die "Another seed is running. If it was interrupted, remove $lock and retry."
trap 'rm -rf "$lock"' EXIT
trap 'exit 130' INT TERM HUP
platform=$(uname)
case "$platform" in
  Darwin) xcrun devicectl device info apps --device "$device" --json-output "$lock/apps" >/dev/null ;;
  Linux) pymobiledevice3 apps list --udid "$device" --type User > "$lock/apps" ;;
  *) die "Supported platforms are macOS and Linux" ;;
esac
bundle=$(python3 - "$lock/apps" "$platform" "$bundle" <<'PY'
import json, re, sys
path, platform, requested = sys.argv[1:]
with open(path) as f:
    data = json.load(f)
if platform == "Darwin":
    apps = {a["bundleIdentifier"]: [a.get("name")] for a in data["result"]["apps"]}
else:
    apps = {bid: [a.get("CFBundleDisplayName"), a.get("CFBundleName")] for bid, a in data.items()}
matches = [bid for bid, names in apps.items() if "OPad" in names]
if requested:
    if requested not in matches:
        sys.exit("Requested bundle is not an installed app named OPad")
    bundle = requested
else:
    if len(matches) != 1:
        sys.exit("Expected one installed app named OPad. Specify its installed ID with --bundle.")
    bundle = matches[0]
if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle):
    sys.exit("Invalid bundle identifier")
print(bundle)
PY
)
file=Documents/omarchy-pad.json
if [[ $platform == Darwin ]]; then
  domain=(--device "$device" --domain-type appDataContainer --domain-identifier "$bundle")
  xcrun devicectl device info files "${domain[@]}" --subdirectory Documents --no-recurse --json-output "$lock/listing.json" >"$lock/listing"
  read_config() { xcrun devicectl device copy from "${domain[@]}" --source "$file" --destination "$lock/device.json"; }
  push() { xcrun devicectl device copy to "${domain[@]}" --source "$1" --destination "Documents/$2"; }
  launch() { xcrun devicectl device process launch --device "$device" --terminate-existing "$bundle"; }
else
  domain=(--udid "$device" --documents "$bundle")
  read_config() { pymobiledevice3 apps pull "${domain[@]}" "$file" "$lock/device.json"; }
  push() { pymobiledevice3 apps push "${domain[@]}" "$1" "Documents/$2"; }
  launch() { pymobiledevice3 developer dvt launch --udid "$device" --kill-existing "$bundle"; }
fi
# An empty or recognized Documents listing can establish absence without
# treating a transport, permission, or malformed JSON error as a missing file.
missing_from_listing() {
  python3 - "$lock/listing.json" <<'PYLIST'
import json, os, sys
if not os.path.isfile(sys.argv[1]):
    sys.exit(1)
with open(sys.argv[1]) as f:
    files = json.load(f).get("result", {}).get("files")
if not isinstance(files, list):
    sys.exit(1)
for item in files:
    if isinstance(item, str):
        paths = [item]
    elif isinstance(item, dict):
        paths = [item.get(k) for k in ("name", "fileName", "relativePath", "path")]
        paths = [p for p in paths if isinstance(p, str) and p]
    else:
        paths = []
    if not paths or any(os.path.basename(p) == "omarchy-pad.json" for p in paths):
        sys.exit(1)
PYLIST
}
if missing_from_listing; then
  : # Confirmed first seed.
elif ! read_config >"$lock/read-log" 2>&1; then
  if [[ -f $lock/listing ]] && grep -Fq omarchy-pad.json "$lock/listing"; then
    die "Existing device configuration could not be read. Check device access and retry."
  fi
  grep -Eiq 'AfcFileNotFoundError|OBJECT_NOT_FOUND|NSCocoaErrorDomain[^[:digit:]]+(260|4)([^[:digit:]]|$)|No such file( on the device| or directory)?' "$lock/read-log" &&
    grep -Fq 'omarchy-pad.json' "$lock/read-log" || die "Cannot read the device configuration. Unlock the iPad, check pairing and app file sharing, then retry."
  rm -f "$lock/device.json"
elif [[ ! -s $lock/device.json ]]; then
  die "The device configuration is empty or unreadable. Check it before retrying."
fi
python3 - "$config" "$lock/device.json" "$lock/config.json" "$name" "$endpoint" "$user" "$port" "$attach" <<'PY'
import json, os, sys
local, remote, output, name, host, user, port, attach = sys.argv[1:]
def load(path):
    if not os.path.exists(path):
        return {}
    with open(path) as f:
        data = json.load(f)
    if not isinstance(data, dict):
        sys.exit("Expected a JSON configuration object")
    return data
saved, live = load(local), load(remote)
def merge(saved, live):
    result = dict(saved)
    for key, value in live.items():
        result[key] = merge(result[key], value) if isinstance(result.get(key), dict) and isinstance(value, dict) else value
    return result
config = merge(saved, live)
hosts = {}
for source in (live, saved):
    for entry in source.get("hosts") or []:
        ident = (entry["hostname"].lower(), entry["username"], entry.get("port") or 22)
        hosts[ident] = merge(entry, hosts.get(ident, {}))
target = hosts.pop((host.lower(), user, int(port)), {})
target.update(name=name or target.get("name") or host, hostname=host, username=user, port=int(port))
if attach:
    target["attachCommand"] = attach
config["hosts"] = [target, *hosts.values()]
if "webApps" in saved or "webApps" in live:
    apps = {}
    for source in (live, saved):
        for item in source.get("webApps") or []:
            apps.setdefault(item["url"], item)
    config["webApps"] = list(apps.values())
with open(output, "w") as f:
    json.dump(config, f, indent=2)
    f.write("\n")
PY
if [[ ! -f $key ]]; then
  ssh-keygen -q -t ed25519 -N '' -C opad -f "$lock/new-key"
  mv "$lock/new-key" "$key"
fi
chmod 600 "$key"
ssh-keygen -y -P '' -f "$key" >"$lock/public"
grep -q '^ssh-ed25519 ' "$lock/public" || die "Dedicated key must be an unencrypted Ed25519 key"
mv "$lock/public" "$key.pub"
ssh-copy-id -i "$key.pub" -p "$port" "$user@$host"
ssh -F /dev/null -i "$key" -o IdentitiesOnly=yes -o BatchMode=yes -o PreferredAuthentications=publickey -p "$port" "$user@$host" true ||
  die "The server did not accept the dedicated OPad key"
push "$lock/config.json" omarchy-pad.json
push "$key" ssh-key.import
mv "$lock/config.json" "$config"
launch || die "Files staged. Open OPad on the iPad to import the key."
echo "Seeded $bundle. OPad imports the key into Keychain on launch and removes its staging file."
