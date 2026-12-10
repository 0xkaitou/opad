#!/usr/bin/env bash
set -euo pipefail
usage() {
  cat <<'HELP'
Usage: setup-linux.sh --device UDID --ipa FILE [--seed CONFIG] [--wifi PROFILE]
Installs an existing signed iPad device IPA over USB. If requested, writes
CONFIG to Documents/omarchy-pad.json and installs a Wi-Fi configuration profile.
Find the UDID with pymobiledevice3 usbmux list.
HELP
}
die() { echo "$*" >&2; exit 2; }
device='' ipa='' seed='' wifi=''
while (($#)); do
  case "$1" in
    --device|--ipa|--seed|--wifi)
      (($# >= 2)) && [[ -n $2 && $2 != --* ]] || die "Missing value for $1"
      case "$1" in
        --device) device=$2 ;;
        --ipa) ipa=$2 ;;
        --seed) seed=$2 ;;
        --wifi) wifi=$2 ;;
      esac
      shift 2 ;;
    --help|-h) usage; exit ;;
    *) die "Unknown option: $1" ;;
  esac
done
[[ -n $device && -n $ipa ]] || die "Supply both --device and --ipa. See --help."
for file in "$ipa" "$seed" "$wifi"; do
  [[ -z $file || ( -f $file && -r $file ) ]] || die "Cannot read input file: $file"
done
command -v pymobiledevice3 >/dev/null || die "Install pymobiledevice3 as described in README.md"
bundle=$(python3 - "$ipa" "$seed" <<'PY'
import json, plistlib, re, sys, zipfile
if sys.argv[2]:
    with open(sys.argv[2], encoding="utf-8") as source:
        if not isinstance(json.load(source), dict):
            sys.exit("The seed must be a JSON object")
with zipfile.ZipFile(sys.argv[1]) as package:
    infos = [n for n in package.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
    if len(infos) != 1:
        sys.exit("Expected one device app in the IPA")
    prefix = infos[0].removesuffix("Info.plist")
    for name in ["embedded.mobileprovision", "_CodeSignature/CodeResources"]:
        if prefix + name not in package.namelist():
            sys.exit("IPA lacks a device provisioning profile or code signature")
    bundle = plistlib.loads(package.read(infos[0])).get("CFBundleIdentifier")
    if not isinstance(bundle, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]+", bundle):
        sys.exit("App is missing its bundle identifier")
    print(bundle)
PY
)
pymobiledevice3 apps install --udid "$device" --developer "$ipa"
if [[ -n $seed ]]; then
  pymobiledevice3 apps push --udid "$device" --documents "$bundle" "$seed" Documents/omarchy-pad.json
fi
if [[ -n $wifi ]]; then
  pymobiledevice3 profile install --udid "$device" "$wifi"
  echo "Complete the profile approval on the iPad if prompted."
fi
echo "Installed $bundle. Open the app on the iPad."
