"""Exercise the actual client against an isolated file-channel fixture, no audio host."""
import fcntl
import json
import os
import runpy
import shutil
from unittest.mock import patch
from pathlib import Path
import subprocess
import tempfile
import time

client = Path(__file__).resolve().parents[1] / "relay"


def check(args, requests=(), *, stdin="", error=None, identity=None):
    env = dict(os.environ, RELAY_HOME=str(home))
    env.pop("RELAY_CLIENT", None)
    env.pop("RELAY_SESSION", None)
    if identity is not None:
        env["RELAY_CLIENT"] = identity
    with subprocess.Popen([client, *args], cwd=home, env=env,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
        proc.stdin.write(stdin)
        proc.stdin.close()
        proc.stdin = None
        path = home / "request.json"
        keys = set()
        for expected, response in requests:
            deadline = time.monotonic() + 3
            while not path.exists():
                assert time.monotonic() < deadline and proc.poll() is None, args
                time.sleep(.005)
            wire = json.loads(path.read_text())
            path.unlink()
            key = wire.pop("key")
            assert key and key not in keys
            keys.add(key)
            assert wire == expected, (args, wire, expected)
            reply = home / "reply"
            reply.write_text(json.dumps({"key": key, "result": response}))
            reply.replace(home / "response.json")
        output = json.loads(proc.communicate(timeout=3)[0])
        assert not path.exists(), args
        assert bool(proc.returncode) == bool(error), (args, output)
        if error:
            assert output["code"] == error and output["error"], output
        return output


with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp).resolve()
    # Intercept both process calls before exercising any host-launch path.
    with patch.dict(os.environ, RELAY_HOME=str(home)), patch("os.chdir"):
        old_mask = os.umask(0o077)
        try:
            run = runpy.run_path(str(client))["run"]
            for op in ("open", "probe", "offline"):
                with patch("subprocess.run") as build, patch("os.execv", side_effect=SystemExit) as launch:
                    try:
                        run(op, ["Fixture"])
                    except SystemExit:
                        pass
                    build.assert_called_once_with(["make", "-s", "build/live-relay"], check=True)
                    launch.assert_called_once_with("build/live-relay", ["relay", op, "Fixture", str(home)])
        finally:
            os.umask(old_mask)
    check(["status"], error="no_host")
    check(["--session", "other", "status"], error="invalid_arguments")  # RELAY_HOME is explicit
    host = (home / "host.lock").open("a")
    fcntl.flock(host, fcntl.LOCK_EX)
    check(["control-state"], [({"op": "control-state", "client": "writer.1"}, {"last": None})], identity="writer.1")
    check(["--client", "observer", "wait", "id"],
          [({"op": "operation", "operation": "id", "client": "observer"}, {"status": "succeeded"})], identity="writer.1")
    check(["--client", "bad name", "status"], error="invalid_arguments")
    check(["--client", "x"], error="invalid_arguments")
    check(["request", '{"op":"status","client":null}'], error="invalid_arguments")
    check(["request", '{"op":"status","client":"other"}'], identity="writer.1", error="invalid_arguments")
    check(["track-mix", "abc", "0001", '{"client":"spoof","gain":0.2}'], error="invalid_arguments")
    rev = {"revision": "0001"}
    track = {"track": "abc", **rev}
    project = {**rev, "path": str(home / "One.relayproject")}
    check(["ui", "automation", "on", "--track", "abc", "--parameter", '{"kind":"pan"}'],
          [({"op": "ui", "action": "automation", "mode": "on", "track": "abc", "target": {"kind": "pan"}}, rev)])
    check(["midi-add", "0001"], [({"op":"midi-add", **rev}, project)])
    check(["audio-add", "0001"], [({"op":"audio-add", **rev}, project)])
    check(["audio-input", "0001", '{"enabled":false}'], [({"op":"audio-input", **rev, "enabled":False}, project)])
    check(["audio-route", "abc", "0001", '{"source":"resample","monitor":"off"}'],
          [({"op":"audio-route", **track, "source":"resample", "monitor":"off"}, project)])
    check(["record-mode", "0001", "overdub"], [({"op":"record-mode", **rev, "mode":"overdub"}, project)])
    check(["record-take"], [({"op":"record-take"}, rev)])
    check(["record-start", "0001", '{"mode":"replace","loopId":"xyz"}'],
          [({"op":"record-start", **rev, "mode":"replace", "loopId":"xyz"}, project)])
    check(["record-state"], [({"op":"record-state"}, rev)])
    for op in ("record-start", "record-stop", "record-commit", "record-cancel"):
        check([op, "0001"], [({"op":op, **rev}, project)])
    check(["record-commit", "0001", '{"startTick":3840}'],
          [({"op":"record-commit", **rev, "startTick":3840}, project)])
    check(["track-arm", "abc", "0001", '{"armed":true,"additive":true}'],
          [({"op":"track-arm", **track, "armed":True, "additive":True}, project)])
    check(["automation-targets", "abc"], [({"op": "automation-targets", "track": "abc"}, rev)])
    lane = {"action": "replace", "target": {"kind": "gain"}, "points": [{"tick": 0, "shape": "linear", "value": .5}]}
    check(["automation-edit", "abc", "0001", json.dumps(lane)], [({"op": "automation-edit", **track, **lane}, project)])
    check(["automation-reset", "abc", "0001"], [({"op": "automation-reset", **track}, project)])
    send = {"target": "room", "gain": .375}
    check(["send-set", "abc", "0001", json.dumps(send)], [({"op": "send-set", **track, **send}, project)])
    selection = {"tracks": ["a", "b"], "startTick": 0, "endTick": 3840}
    check(["return-add", "0001", "Echo"], [({"op": "return-add", **rev, "name": "Echo"}, rev)])
    check(["effects"], [({"op": "effects"}, rev)])
    device = {"op": "device", "track": "t", "device": "fx"}
    for status in (0, -10863):
        state = {**rev, "id": "fx", "error": status}
        assert check(["device", "t", "fx"], [(device, state)]) == state
    check(["device", "t", "fx"], [(device, {"error": "Unknown device"})], error="host_error")
    check(["device-edit", "t", "0001", '{"action":"remove","device":"fx"}'],
          [({"op": "device-edit", "track": "t", **rev, "action": "remove", "device": "fx"}, rev)])
    check(["range-state"], [({"op": "range-state"}, rev)])
    check(["range-select", "0001", json.dumps(selection)], [({"op": "range-select", **rev, **selection}, rev)])
    brace = {"loopId": "L", "enabled": False, "startTick": 20, "endTick": 1920}
    check(["loop-set", "0001", json.dumps(brace)], [({"op": "loop-set", **rev, **brace}, rev)])
    token = {"selectionId": "S"}
    point = dict(token, track="t", tick=960)
    check(["selection-set", "0001", json.dumps(point)], [({"op": "selection-set", **rev, **point}, rev)])
    transfer = dict(point, action="move")
    check(["arrangement-edit", "0001", json.dumps(transfer)], [({"op": "arrangement-edit", **rev, **transfer}, rev)])
    check(["range-loop", "0001", json.dumps(dict(token, enabled=True))], [({"op": "range-loop", **rev, **token, "enabled": True}, rev)])
    check(["range-duplicate", "0001", json.dumps(token)], [({"op": "range-duplicate", **rev, **token}, rev)])
    check(["range-preview", "0001", json.dumps(token)], [({"op": "range-preview", **rev, **token}, rev)])
    check(["range-clear", "0001", "S"], [({"op": "range-clear", **rev, **token}, rev)])
    move = {"action":"move", "id":"part", "startTick":960}
    check(["midi-edit", "abc", "0001", json.dumps(move)], [({"op":"midi-edit", **track, **move}, project)])
    changes = {"edits": [{"track": "abc", "color": "#AABBCC"}]}
    check(["colors-set", "0001", json.dumps(changes)], [({"op": "colors-set", **rev, **changes}, project)])
    clip = {"notes": []}
    (home / "patch.json").write_text('{"gain":0.6}')
    for args, fields in [
        (["ui", "pan", "--tick", "960", "--duration", "400", "--ease", "linear"],
         {"action": "pan", "tick": 960, "duration": 400, "ease": "linear"}),
        (["ui", "fit", "--beats", "2"], {"action": "fit", "beats": 2}),
        (["ui", "region", "--track", "abc", "--region", "r"], {"action": "region", "track": "abc", "region": "r"}),
        (["ui", "grid", "--step", "240", "--snap", "off", "--triplet", "on", "--adaptive", "off"],
         {"action": "grid", "step": 240, "snap": False, "triplet": True, "adaptive": False}),
        (["ui", "state"], {"action": "state"}),
        (["ui", "reveal", "Two Step", "--align", "top"], {"action": "reveal", "track": "Two Step", "align": "top"}),
        (["ui", "zoom", "--bars", "5:9"], {"action": "zoom", "tick": 15360, "span": 15360}),
        (["seek", "15360"], {"tick": 15360}),
        (["render-check"], {}), (["render-check", "0", "3840"], {"startTick": 0, "endTick": 3840}),
        (["render", "mix.wav", "0001"], {**rev, "path": str(home / "mix.wav")}),
        (["render", "mix.wav", "0", "3840", "0001"],
         {**rev, "path": str(home / "mix.wav"), "startTick": 0, "endTick": 3840}),
        (["commands"], {}), (["resources"], {}), (["project"], {}), (["track", "abc"], {"track": "abc"}),
        (["operation", "id"], {"operation": "id"}),
        (["project-new", "0001"], rev),
        (["project-new", "0001", "--discard"], {**rev, "discard": True}),
        (["project-open", "0001", "One.relayproject"], project),
        (["project-open", "--discard", "0001", "One.relayproject"], {**project, "discard": True}),
        (["region-warp", "abc", "0001", '{"region":"r","bars":4}'], {**track, "region":"r", "bars":4}),
        (["regions-place-new", "0001", "second.wav", '{"startFrame":123}'],
         {**rev, "path": str(home / "second.wav"), "startFrame": 123}),
        (["regions-place", "abc", "0001", "second.wav", '{"startFrame":123}'],
         {**track, "path": str(home / "second.wav"), "startFrame": 123}),
        (["regions-import", "0001", "arrangement.json"], {**rev, "path": str(home / "arrangement.json")}),
        (["regions-edit", "0001", '{"loopFrames":2048}'], {**rev, "loopFrames": 2048}),
        (["project-undo", "0001"], rev),
        (["project-redo", "0001"], rev),
        (["regions-undo", "0001"], rev),
        (["project-save", "0001"], rev),
        (["project-save-as", "0001", "One.relayproject"], project),
        (["track-add", "0001", "sample", "input.wav"],
         {**rev, "source": str(home / "input.wav"), "kind": "sample"}),
        (["track-add", "0001", "instrument", "Serum2"], {**rev, "source": "Serum2", "kind": "instrument"}),
        (["track-remove", "abc", "0001"], track),
        (["track-rename", "abc", "0001", "Glass & Sub"], {**track, "name": "Glass & Sub"}),
        (["track-move", "abc", "0001", "2"], {**track, "index": 2}),
        (["track-mix", "abc", "0001", "patch.json"], {**track, "gain": .6}),
        (["sampler-set", "abc", "0001", '{"choke":true}'], {**track, "choke": True}),
        (["sampler-preview", "abc", "0001", "0"], {**track, "slice": 0}),
        (["clip-set", "abc", "0001", "-"], {**track, "clip": clip}),
        (["set", "11", ".5"], {"id": 11, "value": .5}),
    ]:
        check(args, [({"op": args[0], **fields}, {"ok": True})], stdin=json.dumps(clip))
    for args in [
        ["ui", "zoom", "--bars", "5:4"],
        ["project-save-as", "0001", "foo", "--replace"],
        ["sampler-set", "abc", "0001", '{"track":"xyz"}'],
        ["track-mix", "abc", "0001", '{"op":"quit"}'],
        ["track-move", "abc", "0001", "1.5"], ["request", '{"op":"status","key":"test"}'],
    ]:
        check(args, error="invalid_arguments")
    stale = {"code": "stale_revision", "error": "stale"}
    check(["request", "-"], [({"op": "test"}, stale)], stdin='{"op":"test"}', error="stale_revision")
    query = {"op": "operation", "operation": "job"}
    pending = {"operation": "job", "status": "pending"}
    success = {"operation": "job", "status": "succeeded"}
    assert check(["wait", "job"], [(query, pending), (query, success)]) == success
    check(["wait", "job"], [(query, {**stale, "status": "failed"})], error="stale_revision")
    check(["wait", "job"], [(query, {"status": "cancelled"})], error="cancelled")
    host.close()
    print("PASS: isolated CLI protocol, revisions, paths, patches, waits and structured errors")


# Copy the client into an empty checkout so no named command can reach the user's host.
with tempfile.TemporaryDirectory() as tmp:
    checkout = Path(tmp).resolve()
    script = shutil.copy(client, checkout)
    env = {k: v for k, v in os.environ.items() if not k.startswith("RELAY_")}

    def invoke(*args, session=None, error=None):
        config = dict(env, RELAY_SESSION=session) if session is not None else env
        result = subprocess.run([script, *args], env=config, cwd=checkout, timeout=5,
                                capture_output=True, text=True)
        assert result.returncode == int(bool(error)), (args, result)
        data = json.loads(result.stdout)
        if error:
            assert data["code"] == error, data
        return data

    # Minimal detached protocol peer, deliberately leaving stale manifests and responses.
    peer = checkout / "build/live-relay"
    peer.parent.mkdir()
    peer.write_text('''#!/usr/bin/env python3
import fcntl, json, os, sys, time
from pathlib import Path
mode, flag, name = sys.argv[1:]
assert flag == "--session"
root = Path(".local/sessions") / name
host = (root / "host.lock").open("a")
fcntl.flock(host, fcntl.LOCK_EX | fcntl.LOCK_NB)
data = dict(name=name, mode=mode[2:], pid=os.getpid())
(root / "instance.json").write_text(json.dumps(data))
request = root / "request.json"
deadline = time.monotonic() + 10
while time.monotonic() < deadline:
    if not request.exists():
        time.sleep(.005)
        continue
    q = json.loads(request.read_text())
    request.unlink()
    reply = root / "reply"
    reply.write_text(json.dumps(dict(key=q["key"], result=dict(name=name, op=q["op"], client=q.get("client")))))
    reply.replace(root / "response.json")
    if q["op"] == "quit":
        break
''')
    peer.chmod(0o700)
    for bad in ("", "..", "C", "7a", "x" * 49, "../session"):
        invoke("--session", bad, "status", error="invalid_arguments")
    invoke("session-create", "default", error="invalid_arguments")
    invoke("session-close", error="invalid_arguments")
    invoke("--session", "new", "status", error="no_host")
    for op in ("open", "offline", "probe"):
        invoke("--session", "new", op, "Fixture", error="invalid_arguments")
    a = invoke("session-create", "a")
    invoke("session-create", "b-2", "--desktop", error="build_required")
    app = checkout / "build/Relay.app/Contents/MacOS/Relay"
    app.parent.mkdir(parents=True)
    shutil.copy(peer, app)
    b = invoke("session-create", "b-2", "--desktop")
    assert a["mode"] == "headless" and b["mode"] == "desktop" and a["pid"] != b["pid"]
    invoke("session-create", "a", error="busy")
    assert invoke("sessions", session="a") == [a, b]
    assert invoke("status", session="a")["name"] == "a"
    assert invoke("--client", "editor", "--session", "b-2", "project", session="a") == {
        "name": "b-2", "client": "editor", "op": "project"}
    invoke("--session", "default", "status", session="a", error="no_host")
    alias = checkout / ".local/sessions/alias"
    alias.symlink_to(alias.parent / "a")
    invoke("--session", "alias", "status", error="invalid_arguments")
    for session in ("a", "b-2"):
        assert invoke("--session", session, "session-close")["op"] == "quit"
    assert invoke("sessions") == []
    invoke("--session", "a", "status", error="no_host")
    print("PASS: named session isolation, lifecycle, inventory and stale manifests")
