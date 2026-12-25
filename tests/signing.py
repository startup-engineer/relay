"""Check two different signed binaries without launching either host."""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, "tools")
from package import bundle, identity

signer = identity()
if signer == "-":
    raise SystemExit("Configure a signing identity before running this test")
with tempfile.TemporaryDirectory(dir="build") as folder:
    builds = []
    for host in ("build/live-relay", "build/live-engine"):
        app = Path(folder) / Path(host).name / "Relay.app"
        bundle(app, host, signer)
        builds.append(app)
    for suffix in ("", "Contents/Helpers/RelayChooser.app"):
        first, second = [app / suffix for app in builds]
        result = subprocess.run(["codesign", "-d", "-r-", first], capture_output=True,
                                text=True, check=True)
        rule = (result.stdout + result.stderr).split("designated => ")[1].splitlines()[0]
        assert "cdhash" not in rule and "identifier" in rule and signer.lower() in rule.lower(), rule
        subprocess.run(["codesign", "-v", "-R", "="+rule, second], check=True)
        print("PASS", first.name, rule)
