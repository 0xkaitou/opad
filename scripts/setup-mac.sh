#!/usr/bin/env bash
set -euo pipefail
umask 077

usage() {
  cat <<'HELP'
Usage:
  setup-mac.sh --device ID [--seed CONFIG | --seed-host USER@HOST[:PORT] [--seed-name LABEL]]
               [--ssh-key KEY] [--wifi PROFILE] [--kiosk]
  setup-mac.sh --device ECID --unlock
  setup-mac.sh --ipa-only

Builds the device app using Local.xcconfig, validates its signature and packages
local/OPad.ipa. --ipa-only stops there. ID is a devicectl device identifier;
use its hexadecimal ECID for operations with Apple Configurator. --unlock removes
only the OPad Single App Mode profile, without rebuilding. --seed-host writes a
one-host omarchy-pad.json (named LABEL, else the host) and installs it pre-paired:
use a LAN name (box.local), a LAN address or a Tailscale 100.x address. --ssh-key
imports an unencrypted OpenSSH Ed25519 private key for the first seeded host.
HELP
}
die() { echo "$*" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
device='' seed='' seed_host='' seed_name='' key='' wifi='' mode=install kiosk=false
while (($#)); do
  case "$1" in
    --device|--seed|--seed-host|--seed-name|--ssh-key|--wifi)
      (($# >= 2)) && [[ -n $2 && $2 != --* ]] || die "Missing value for $1"
      case "$1" in
        --device) device=$2 ;;
        --seed) seed=$2 ;;
        --seed-host) seed_host=$2 ;;
        --seed-name) seed_name=$2 ;;
        --ssh-key) key=$2 ;;
        --wifi) wifi=$2 ;;
      esac
      shift 2 ;;
    --kiosk) kiosk=true; shift ;;
    --unlock|--ipa-only) [[ $mode == install ]] || die "Select one operation"; mode=${1#--}; shift ;;
    -h|--help) usage; exit ;;
    *) die "Unknown option: $1" ;;
  esac
done
if [[ $mode == ipa-only ]]; then
  [[ -z $device$seed$seed_host$seed_name$key$wifi && $kiosk == false ]] || die "--ipa-only takes no device options"
else
  [[ -n $device ]] || die "Specify --device ID from xcrun devicectl list devices"
fi

profile_id=org.omarchypad.setup.singleapp
if [[ -n $wifi || $kiosk == true || $mode == unlock ]]; then
  [[ $device =~ ^0[xX][0-9a-fA-F]+$ ]] || die "Use --device 0xECID from cfgutil list for profile operations"
  command -v cfgutil >/dev/null || die "Install Automation Tools from Apple Configurator's menu"
fi
if [[ $mode == unlock ]]; then
  [[ -z $seed$seed_host$seed_name$key$wifi && $kiosk == false ]] || die "--unlock only takes --device"
  exec cfgutil -e "$device" remove-profile "$profile_id"
fi
[[ -z $seed || -z $seed_host ]] || die "Use --seed or --seed-host, not both"
[[ -z $seed_name || -n $seed_host ]] || die "--seed-name requires --seed-host"
if [[ -n $seed_host ]]; then
  [[ $seed_host =~ ^([A-Za-z0-9._-]+)@([A-Za-z0-9.-]+)(:([0-9]{1,5}))?$ ]] ||
    die "--seed-host takes user@host or user@host:port (a LAN name, LAN address or Tailscale 100.x address)"
  seed_port=${BASH_REMATCH[4]:-22}
  ((10#$seed_port >= 1 && 10#$seed_port <= 65535)) || die "--seed-host port must be 1-65535"
fi
for file in "$seed" "$key" "$wifi"; do
  [[ -z $file || ( -f $file && -r $file ) ]] || die "Cannot read input file: $file"
done
if [[ -n $seed ]]; then
  python3 - "$seed" "$key" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as source:
    config = json.load(source)
if not isinstance(config, dict):
    sys.exit("The seed must be a JSON object")
if sys.argv[2]:
    hosts = config.get("hosts", [])
    if not hosts or not all(isinstance(hosts[0].get(k), str) and hosts[0][k] for k in ["name", "hostname", "username"]):
        sys.exit("--ssh-key requires a first host with name, hostname and username")
PY
elif [[ -n $key && -z $seed_host ]]; then
  die "--ssh-key requires --seed or --seed-host"
fi
if [[ -n $key ]]; then
  pub=$(ssh-keygen -y -P '' -f "$key") || die "Provide a readable unencrypted OpenSSH private key"
  [[ $pub == ssh-ed25519\ * ]] || die "Provide an Ed25519 key"
fi

[[ -f $root/Local.xcconfig ]] || die "Create Local.xcconfig with DEVELOPMENT_TEAM (see README)"
command -v xcodegen >/dev/null || die "Install XcodeGen with brew install xcodegen"
mkdir -p "$root/local"
stage=$(mktemp -d "$root/local/setup.XXXXXX")
trap 'rm -rf "$stage"' EXIT
if [[ -n $seed_host ]]; then
  seed="$stage/omarchy-pad.json"
  python3 - "$seed" "$seed_host" "$seed_name" <<'PY'
import json, re, sys
path, target, label = sys.argv[1:]
user, rest = target.split("@", 1)
match = re.fullmatch(r"(.+?)(?::(\d+))?", rest)
host, port = match.group(1), int(match.group(2) or 22)
entry = {"name": label or host, "hostname": host, "username": user}
if port != 22:
    entry["port"] = port
with open(path, "w", encoding="utf-8") as output:
    json.dump({"hosts": [entry]}, output, indent=2)
    output.write("\n")
PY
fi
lock="$root/OPad.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
[[ -s $lock ]] || die "The checkout must include OPad's SwiftPM lockfile"
cp "$lock" "$stage/Package.resolved"
xcodegen generate --spec "$root/project.yml"
if ! cmp -s "$stage/Package.resolved" "$lock"; then
  mkdir -p "$(dirname "$lock")"
  cp "$stage/Package.resolved" "$lock"
fi
xcodebuild -project "$root/OPad.xcodeproj" -scheme OPad -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$root/DerivedData/device" \
  -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation \
  -allowProvisioningUpdates ENABLE_DEBUG_DYLIB=NO build
app="$root/DerivedData/device/Build/Products/Release-iphoneos/OPad.app"
[[ -f $app/embedded.mobileprovision ]] || die "Device build lacks an embedded provisioning profile"
codesign --verify --deep --strict "$app"
bundle=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")
mkdir "$stage/Payload"
ditto "$app" "$stage/Payload/OPad.app"
(cd "$stage" && /usr/bin/zip -qry -y OPad.ipa Payload)
mv "$stage/OPad.ipa" "$root/local/OPad.ipa"
echo "Signed package: $root/local/OPad.ipa"
[[ $mode != ipa-only ]] || exit 0

xcrun devicectl device install app --device "$device" "$app"
copy_document() {
  xcrun devicectl device copy to --device "$device" --domain-type appDataContainer \
    --domain-identifier "$bundle" --source "$1" --destination "Documents/$2"
}
[[ -z $seed ]] || copy_document "$seed" omarchy-pad.json
[[ -z $key ]] || copy_document "$key" ssh-key.import
[[ -z $wifi ]] || cfgutil -e "$device" install-profile "$wifi"
if [[ $kiosk == true ]]; then
  python3 - "$stage/kiosk.mobileconfig" "$profile_id" "$bundle" <<'PY'
import plistlib, sys, uuid
path, identifier, bundle = sys.argv[1:]
def payload(kind, name):
    return dict(PayloadType=kind, PayloadVersion=1, PayloadIdentifier=name,
                PayloadUUID=str(uuid.uuid5(uuid.NAMESPACE_DNS, name)).upper())
profile = payload("Configuration", identifier)
lock = payload("com.apple.app.lock", identifier + ".lock")
lock["App"] = {"Identifier": bundle}
profile.update(PayloadDisplayName="OPad Single App Mode", PayloadContent=[lock])
with open(path, "wb") as output:
    plistlib.dump(profile, output)
PY
  cfgutil -e "$device" install-profile "$stage/kiosk.mobileconfig"
fi
echo "Installed $bundle. Open the app on the iPad."
