"""Black-box control against disposable named workers. Never address the live checkout."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import wave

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
        schema = command("alpha", "commands")
        assert "render-check" in schema["commands"]
        assert schema["renderLimits"]["maxEndSeconds"] == 3600
        check = command("alpha", "render-check")
        assert not check["fits"] and check["reason"] == "empty_song"
        limit = check["maxEndTick"]
        assert command("alpha", "render-check", 0, limit)["fits"]
        over = command("alpha", "render-check", 0, limit + 1)
        assert not over["fits"] and over["reason"] == "render_horizon"
        command("alpha", "render", root / "long.wav", 0, limit + 1, check["revision"], error=over["reason"])
        assert not (root / "long.wav").exists()
        command("alpha", "render", root / "empty.wav", revision("alpha"), error="empty_song")
        # Put a short pulse on one lane. Render both projects independently.
        source = root / "source.wav"
        with wave.open(str(source), "wb") as out:
            out.setparams((1, 2, 48000, 0, "NONE", ""))
            out.writeframes(b"\x00\x40" * 2401)
        track = command("alpha", "status")["tracks"][0]["id"]
        placement = command("alpha", "regions-place", track, revision("alpha"), source, '{"startFrame":0}')
        command("alpha", "wait", placement["operation"])
        rev = revision("alpha")
        info = command("alpha", "project")
        end = info["songEnd"]
        preview = command("alpha", "render-check")
        assert preview == info["renderCheck"] and preview["fits"] and preview["endFrame"] == end["frame"]
        assert end["frame"] == 2401 and end["seconds"] == 2401 / 48000
        job = command("alpha", "render", root / "song.wav", rev)["operation"]
        song = command("alpha", "wait", job)["result"]
        assert song["frames"] == end["frame"] and song["endTick"] == end["tick"]

        dest = root / "mix.wav"
        def render(name, path):
            job = command(name, "render", path, 0, 3840, revision(name))["operation"]
            return command(name, "wait", job)["result"]

        with ThreadPoolExecutor(max_workers=2) as pool:
            mix, silent = pool.map(render, workers, [dest, root / "silent.wav"])
        assert mix["peak"] > 0 and silent["peak"] == 0 and mix["frames"] == silent["frames"]
        assert revision("alpha") == rev and dest.read_bytes()[:4] == b"RIFF"
        original = dest.read_bytes()
        token = command("alpha", "render", dest, 0, 100, rev)["operation"]
        command("alpha", "wait", token, error="invalid_request")
        assert dest.read_bytes() == original

        # Blank MIDI tracks carry editable material without an AU or PCM file.
        assert "midi-add" in schema["requiresRevision"]
        command("beta", "midi-add", revision("beta"))
        midi = command("beta", "project")["selected"]
        note = {"tick": 0, "duration": 480, "key": 60, "velocity": 92}
        command("beta", "midi-edit", midi, revision("beta"),
                json.dumps({"action": "add", "startTick": 0, "notes": [note]}))
        saved = root / "midi.relayproject"
        edit("beta", "project-save-as", saved)
        edit("beta", "project-new")
        edit("beta", "project-open", saved)
        lane = command("beta", "track", midi)
        assert lane["kind"] == "midi" and lane["clip"]["placements"][0]["notes"] == [note]
        assert render("beta", root / "midi.wav")["peak"] == 0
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
print("PASS isolated sessions, project ownership, concurrent rendering and close protection")
