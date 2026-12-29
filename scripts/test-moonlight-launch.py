#!/usr/bin/env python3
"""Exercise real LaunchServices ownership, cancellation and bounded recovery."""
import os
import pathlib
import plistlib
import signal
import subprocess
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
GUARD = ROOT / "build/moonlight-launch"

with tempfile.TemporaryDirectory(prefix="companion-launch-test-") as temporary:
    directory = pathlib.Path(temporary)
    app = directory / "Companion Launch Fixture.app"
    contents = app / "Contents"
    binary = contents / "MacOS/fixture"
    binary.parent.mkdir(parents=True)
    with (contents / "Info.plist").open("wb") as handle:
        plistlib.dump({"CFBundleIdentifier": "com.lunamana.launch-test." + str(os.getpid()),
                      "CFBundleExecutable": "fixture", "CFBundlePackageType": "APPL",
                      "LSUIElement": True}, handle)
    subprocess.run(["swiftc", str(ROOT / "mac/tests/MoonlightLaunchFixture.swift"),
                    "-parse-as-library", "-framework", "AppKit", "-o", str(binary)], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    for mode, expected, invocations in [("ready", 0, 1), ("close", 130, 1),
                                        ("cancel", 130, 1), ("cancel-stubborn", 130, 1), ("stall", 1, 2)]:
        ledger = directory / (mode + ".pids")
        process = subprocess.Popen([str(GUARD), str(app), "no", "--",
                                    "stubborn" if mode == "cancel-stubborn" else "stall" if mode == "cancel" else mode, str(ledger)])
        try:
            if mode.startswith("cancel"):
                deadline = time.monotonic() + 10
                while not ledger.exists() and time.monotonic() < deadline:
                    time.sleep(.1)
                assert ledger.exists(), "fixture never launched"
                process.terminate()
            code = process.wait(timeout=38)
            pids = [int(value) for value in ledger.read_text().splitlines()]
            assert code == expected, (mode, code)
            assert len(pids) == invocations, (mode, pids)
            if mode.startswith("cancel"):
                assert subprocess.run(["kill", "-0", str(pids[0])], stderr=subprocess.DEVNULL).returncode != 0, "cancelled child still alive"
            print("launch supervisor integration:", mode, "passed", flush=True)
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=8)
            if ledger.exists():
                for value in ledger.read_text().splitlines():
                    try:
                        os.kill(int(value), signal.SIGKILL)
                    except ProcessLookupError:
                        pass
