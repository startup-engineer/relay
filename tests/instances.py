"""Black-box control against disposable named workers. Never address the live checkout."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

env = {k: v for k, v in os.environ.items() if not k.startswith("RELAY_")}


def call(*args, error=None):
    p = subprocess.run([cli, *map(str, args)], env=env, text=True, stdout=subprocess.PIPE, timeout=30)
    r = json.loads(p.stdout)
    assert (p.returncode == 0 if not error else p.returncode and r.get("code") == error), (args, r)
    return r


def command(name, *args, **kwargs):
    return call("--session", name, *args, **kwargs)


def revision(name):
    return command(name, "project")["revision"]


def edit(name, op, *args, error=None):
    token = command(name, op, revision(name), *args)["operation"]
    return command(name, "wait", token, error=error)


with tempfile.TemporaryDirectory() as folder:
    root = Path(folder).resolve()
    cli = shutil.copy("relay", root)
    (root / "build").mkdir()
    (root / "build/live-relay").symlink_to(Path("build/live-relay").resolve())
    workers = []
    try:
        for name in ("alpha", "beta"):
            info = call("session-create", name)
            workers.append(name)
            status = command(name, "status")
            assert status["instance"] == info and not status["audio"] and not status["midiSources"]
            assert "play" not in command(name, "commands")["commands"]
            command(name, "play", error="requires_desktop")
        assert len({i["pid"] for i in call("sessions")}) == 2
        call("session-create", "alpha", error="busy")
        command("alpha", "audio-add", revision("beta"), error="conflict")
        command("alpha", "audio-add", revision("alpha"))
        assert not command("beta", "status")["tracks"]
        command("alpha", "session-close", error="unsaved")
        project = root / "test.relayproject"
        edit("alpha", "project-save-as", project)
        assert project.is_file()
        edit("beta", "project-open", project, error="project_in_use")
        edit("alpha", "project-save")
        edit("beta", "project-open", project, error="project_in_use")
        edit("alpha", "project-save-as", root / "copy.relayproject")
        edit("beta", "project-open", project)
        assert len(command("beta", "status")["tracks"]) == 1
        assert command("alpha", "status")["path"] != command("beta", "status")["path"]
    finally:
        for name in workers:
            if command(name, "status")["dirty"]:
                edit(name, "project-new", "--discard")
            command(name, "session-close")
        for _ in range(40):
            if not call("sessions"):
                break
            time.sleep(.05)
        assert not call("sessions")
        assert not (root / ".local/session").exists()
print("PASS isolated sessions, command routing, revision and close protection")
