"""Stage and verify both signatures before replacing the desktop app."""
import fcntl
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

pin = Path(".local/signing-identity")


def identity():
    if not pin.exists():
        print("Ad hoc signing. Use make local-signing for a persistent identity.")
        return "-"
    value = pin.read_text().strip()
    if not re.fullmatch("[0-9A-Fa-f]{40}", value):
        raise SystemExit(f"Invalid signing identity in {pin}")
    return value


def bundle(app, host, signer):
    shutil.copytree(Path("Resources/Fonts"), app / "Contents/Resources/Fonts")
    helper = app / "Contents/Helpers/RelayChooser.app"
    for target, binary, name, info in [
        (helper, "build/RelayChooser", "RelayChooser", "Sources/Chooser/Info.plist"),
        (app, host, "Relay", "Sources/Relay/Info.plist"),
    ]:
        macos = target / "Contents/MacOS"
        macos.mkdir(parents=True)
        shutil.copyfile(info, target / "Contents/Info.plist")
        shutil.copy(binary, macos / name)
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", signer, target], check=True)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--deep", app], check=True)


def install(host, instances=False):
    app = Path("build/Relay.app" if instances else "Relay.app")
    lock = Path("build/instances.lock" if instances else ".local/session/host.lock")
    lock.parent.mkdir(parents=True, exist_ok=True)
    with lock.open("a") as guard, tempfile.TemporaryDirectory(dir="build") as folder:
        try:
            fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("Close Relay before replacing Relay.app")
        staged = Path(folder) / app.name
        bundle(staged, host, identity())
        old = Path(folder) / "previous.app"
        if app.exists():
            app.rename(old)
        try:
            staged.rename(app)
        except OSError:
            if old.exists():
                old.rename(app)
            raise


if __name__ == "__main__":
    install(sys.argv[1], sys.argv[2:] == ["--instances"])
