#!/usr/bin/env python3
"""Verify.command reports whether Safari's WebKit GPU helper is active."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "package/Verify.command").read_text()
CHECK = SOURCE[SOURCE.index("WEBKIT_HELPER=$("):]
assert CHECK.count("/usr/sbin/sysctl") == 1


def report(stub):
    with tempfile.TemporaryDirectory(prefix="verify-safari-") as tmp:
        sysctl = Path(tmp) / "sysctl"
        sysctl.write_text("#!/bin/bash\n" + stub + "\n")
        sysctl.chmod(0o755)
        script = "set -euo pipefail\n" + CHECK.replace("/usr/sbin/sysctl", str(sysctl))
        return subprocess.run(["/bin/bash", "-c", script], check=True, capture_output=True, text=True).stdout


missing = report("echo 'unknown oid' >&2; exit 1")
assert missing.startswith("NOTE:") and "not loaded" in missing and "Optional/NVWebKitFixup/README.md" in missing
inactive = report("echo 'inactive: missing kernel symbols'")
assert inactive.startswith("NOTE:") and "inactive: missing kernel symbols" in inactive
ready = report("echo 'ready: scoped WebKit GPU compatibility; read=0 map=9'")
assert ready.startswith("Safari WebGL helper: ready") and "NOTE" not in ready
print("PASS: missing and inactive helpers are named with the setup guide; a ready helper is not a warning")
