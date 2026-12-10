#!/bin/bash
# Run the production terminal's SSH tests in a fresh iPad simulator.
# Usage: ./scripts/ssh-probe/run.sh [iOS-runtime-identifier] [device-type-identifier]
set -euo pipefail
umask 077

tools_dir=$(cd "$(dirname "$0")" && pwd)
project_dir=$(cd "$tools_dir/../.." && pwd)
runtime=${1:-$(xcrun simctl list runtimes available --json | python3 -c '
import json,sys
r = [x for x in json.load(sys.stdin)["runtimes"] if ".iOS-" in x["identifier"]]
if not r: sys.exit("Install an iOS Simulator runtime in Xcode.")
print(max(r, key=lambda x: tuple(map(int,x["version"].split("."))))["identifier"])')}
device_type=${2:-$(xcrun simctl list devices available --json | python3 -c '
import json,sys
devices = [d for d in json.load(sys.stdin)["devices"].get(sys.argv[1], []) if d["name"].startswith("iPad")]
if not devices: sys.exit("Specify a compatible iPad device-type identifier as the second argument.")
print(next((d for d in devices if "Pro 11-inch" in d["name"]), devices[0])["deviceTypeIdentifier"])' "$runtime")}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/opad-ssh.XXXXXXXX")
simulator=''
service_pid=''
cleanup() {
  if [[ -n "$service_pid" ]]; then kill "$service_pid" 2>/dev/null || true; fi
  if [[ -n "$simulator" ]]; then xcrun simctl delete "$simulator" || true; fi
  rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

cd "$scratch"
mkdir App Tests Fixtures
cp "$project_dir"/Core/*.swift App/
cp "$project_dir"/App/*.swift "$tools_dir/Probe.swift" App/
# Keep the probe's empty window for responder tests while compiling the real shell model.
sed -i '' 's/^@main enum Entry {/enum Entry {/' App/ShellModel.swift
cp -R "$project_dir/Resources/Themes" Themes
python3 - "$project_dir/App/Info.plist" <<'PYPLIST'
import plistlib, sys
with open(sys.argv[1], "rb") as source, open("ProbeInfo.plist", "wb") as out:
    plistlib.dump({"NSAppTransportSecurity": plistlib.load(source)["NSAppTransportSecurity"]}, out)
PYPLIST
cp "$tools_dir/SSHTests.swift" Tests/
cp "$tools_dir/project.yml" .
if command -v uv >/dev/null; then
  uv venv --python 3.11 .venv
  uv pip install --python .venv/bin/python asyncssh==2.24.2
else
  python3 -m venv .venv
  .venv/bin/python -m pip --disable-pip-version-check install --quiet asyncssh==2.24.2
fi
ssh-keygen -q -t ed25519 -N '' -C fixture -f Fixtures/client
cp Fixtures/client Fixtures/client.encrypted
ssh-keygen -q -p -P '' -N fixture-passphrase -f Fixtures/client.encrypted
cp "$project_dir/Resources/Themes/tokyo-night/colors.toml" Fixtures/good.toml
openssl rand -hex 24 > Fixtures/password
.venv/bin/python "$tools_dir/server.py" &
service_pid=$!
for ((attempt=0; attempt<100; attempt++)); do
  [[ ! -s Fixtures/port ]] || break
  kill -0 "$service_pid"
  sleep 0.1
done
[[ -s Fixtures/port ]] || { echo "Loopback SSH fixture failed to start" >&2; exit 1; }

simulator=$(xcrun simctl create 'OPad SSH Tests' "$device_type" "$runtime")
xcrun simctl boot "$simulator"
if command -v axe >/dev/null; then
  # The driver can target only this disposable simulator.
  printf '%s' "$simulator" > Fixtures/hid-device
fi
xcodegen generate
lockdir=SSHProbe.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$lockdir"
cp "$project_dir/OPad.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" "$lockdir/"
mkdir -p "$project_dir/local"
result="$project_dir/local/ssh-test-$(date +%Y%m%d-%H%M%S)-$$.xcresult"
xcodebuild -project SSHProbe.xcodeproj -scheme SSHProbe -destination "id=$simulator" \
  -derivedDataPath "${OPAD_PROBE_BUILD_DIR:-$scratch/build}" -resultBundlePath "$result" \
  -disableAutomaticPackageResolution -skipPackagePluginValidation -jobs 6 -parallel-testing-enabled NO test
