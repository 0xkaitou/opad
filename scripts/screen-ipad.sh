#!/usr/bin/env bash
set -euo pipefail
umask 077

usage() {
  echo "Usage: screen-ipad.sh [--device UDID] [OUT_PNG]"
  echo "Selects the only USB iPad by default. Saves under local/screens/ unless a path is given."
}
die() { echo "$*" >&2; exit 2; }
device='' out=''
while (($#)); do
  case "$1" in
    -h|--help) usage; exit ;;
    --device|--out)
      (($# >= 2)) && [[ -n $2 && $2 != -* ]] || die "Missing value for $1"
      if [[ $1 == --device ]]; then
        [[ -z $device ]] || die "Specify one device"
        device=$2
      else
        [[ -z $out ]] || die "Specify one output path"
        out=$2
      fi
      shift 2 ;;
    -*) die "Unknown option: $1" ;;
    *) [[ -z $out ]] || die "Specify one output path"; out=$1; shift ;;
  esac
done
command -v pymobiledevice3 >/dev/null || die "Install pymobiledevice3 as described in the setup guide"
if [[ -z $device ]]; then
  device=$(pymobiledevice3 usbmux list --usb | python3 -c '
import json, sys
devices = [d for d in json.load(sys.stdin) if d.get("DeviceClass") == "iPad"]
if len(devices) != 1:
    sys.exit("Connect one unlocked USB iPad or specify --device UDID")
identifier = devices[0].get("UniqueDeviceID") or devices[0].get("Identifier")
if not identifier:
    sys.exit("Unlock and pair the USB iPad to read its identifier")
print(identifier)
')
fi
root=$(cd "$(dirname "$0")/.." && pwd)
out=${out:-$root/local/screens/ipad-$(date +%Y%m%d-%H%M%S)-$$.png}
mkdir -p "$(dirname "$out")"
stage=$(mktemp -d "$(dirname "$out")/.opad-screen.XXXXXX")
trap 'rm -rf "$stage"' EXIT
pymobiledevice3 developer dvt screenshot --userspace --udid "$device" "$stage/screen.png" >&2
python3 - "$stage/screen.png" <<'PY'
from pathlib import Path
import sys

data = Path(sys.argv[1]).read_bytes()
if not (data.startswith(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR")
        and data.endswith(b"\x00\x00\x00\x00IEND\xaeB\x60\x82")):
    sys.exit("The device returned an incomplete PNG")
PY
[[ ! -d $out ]] || die "Output must be a PNG file path"
mv -f "$stage/screen.png" "$out"
echo "$out"
