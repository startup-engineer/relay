"""Compare identical synthetic stereo input across the two desktop sampler paths."""
from array import array
from subprocess import check_output


def render(name):
    values = array("f")
    values.frombytes(check_output(["build/" + name, "--fixture"]))
    assert len(values) == 2048
    return values


reference, live = render("sampler-test"), render("live-sampler")
errors = [abs(a - b) for a, b in zip(reference, live)]
assert all(e < 1e-5 for e in errors)
print(f"PASS: native vs Rust sampler, 1024 stereo frames, maximum error {max(errors):g}")
