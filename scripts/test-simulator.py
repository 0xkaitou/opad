#!/usr/bin/env python3
"""Run the Xcode suite with actual HID input and optional simulator screenshots."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import time
import uuid

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("udid", help="UDID of a booted iPad simulator")
    parser.add_argument("--screenshots", type=Path)
    parser.add_argument("--result", type=Path)
    args = parser.parse_args()
    axe = shutil.which("axe")
    if not axe:
        parser.error("Install the AXe simulator CLI and put axe on PATH.")
    # simctl rejects physical devices; this driver operates only on the selected simulator.
    subprocess.run(["xcrun", "simctl", "bootstatus", args.udid, "-b"], check=True)
    token = str(uuid.uuid4())
    env = dict(os.environ, TEST_RUNNER_OPAD_HID_SESSION=token)
    root = Path(__file__).resolve().parent.parent
    subprocess.run(["python3", str(root / "scripts/check-motion.py")], check=True)
    subprocess.run(["python3", str(root / "scripts/check-nerd-icons.py")], check=True)
    command = ["xcodebuild", "-project", "OPad.xcodeproj", "-scheme", "OPad",
               "-destination", "id="+args.udid, "-derivedDataPath", "DerivedData",
               "-onlyUsePackageVersionsFromResolvedFile", "-skipPackagePluginValidation",
               "-parallel-testing-enabled", "NO", "test"]
    if args.result:
        command += ["-resultBundlePath", str(args.result.resolve())]
    if args.screenshots:
        args.screenshots.mkdir(parents=True, exist_ok=True)
    run = subprocess.Popen(command, cwd=root, env=env)
    folder = None
    try:
        while run.poll() is None:
            if folder is None or not folder.exists():
                container = subprocess.run(["xcrun","simctl","get_app_container",args.udid,
                    "org.omarchypad.uitests.xctrunner","data"], capture_output=True,text=True)
                if container.returncode == 0:
                    folder = Path(container.stdout.strip())/"tmp"/("opad-hid-"+token)
                time.sleep(0.25)
                continue
            request = folder/"request.json"
            if request.exists():
                data = json.loads(request.read_text())
                request.unlink()
                if "frame" in data:
                    frame = data["frame"]
                    if frame not in {"tokyo-night","palette","rose-pine","scratchpad","devtools",
                                     "welcome","first-host","guided-access","ready","first-workspace","empty-workspace"}:
                        raise ValueError("Unknown capture")
                    if args.screenshots:
                        subprocess.run(["xcrun","simctl","io",args.udid,"screenshot",
                            str(args.screenshots/(frame+".png"))],check=True)
                else:
                    key = int(data["key"])
                    mods = data["modifiers"]
                    if not 4 <= key <= 82 or not all(m in (224,225,226,227,230) for m in mods):
                        raise ValueError("Unknown keyboard usage")
                    event = ["key-combo","--modifiers",",".join(map(str,mods)),"--key",str(key)] if mods else ["key",str(key)]
                    subprocess.run([axe,*event,"--udid",args.udid],check=True)
                (folder/"done").touch()
            time.sleep(0.04)
        return run.returncode
    finally:
        if run.poll() is None:
            run.terminate()
            run.wait()
        if folder and folder.exists():
            shutil.rmtree(folder)
if __name__ == "__main__":
    raise SystemExit(main())
