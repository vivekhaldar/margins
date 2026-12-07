"""Exercise the updater's detached helper and AppKit quit path using disposable bundles."""

import plistlib
import shutil
import subprocess
import tempfile
import time
import uuid
from pathlib import Path


def make_bundle(path, binary, bundle_id, version):
    contents = path / "Contents"
    executable = contents / "MacOS" / binary.name
    executable.parent.mkdir(parents=True)
    shutil.copy2(binary, executable)
    with (contents / "Info.plist").open("wb") as plist:
        plistlib.dump({
            "CFBundleExecutable": binary.name,
            "CFBundleIdentifier": bundle_id,
            "CFBundlePackageType": "APPL",
            "CFBundleVersion": version,
            "LSBackgroundOnly": True,
        }, plist)
    return executable


def test_restart(directory):
    binary = directory / "RestartFixture"
    subprocess.run(["swiftc", "-parse-as-library", "Sources/Margins/UpdateRestart.swift",
                    "scripts/fixtures/update-restart.swift", "-o", binary], check=True)
    bundle_id = f"org.margins.restart-test.{uuid.uuid4().hex}"
    original = make_bundle(directory / "Installed.app", binary, bundle_id, "1")
    make_bundle(directory / "updates" / "New.app", binary, bundle_id, "2")

    # A synchronous terminate() inside the install task wedges the first process here.
    subprocess.run([original], check=True, timeout=30)
    reopened = directory / "reopened"
    error = directory / "error"
    deadline = time.monotonic() + 30
    while not reopened.exists():
        if error.exists():
            raise RuntimeError(error.read_text())
        if time.monotonic() >= deadline:
            raise RuntimeError("Updated fixture did not relaunch and reopen its saved document")
        time.sleep(0.1)
    assert reopened.read_text() == "final edit"


with tempfile.TemporaryDirectory(prefix="margins restart ") as temp_dir:
    test_restart(Path(temp_dir))
print("Update restart saved the final edit and relaunched the replacement app")
