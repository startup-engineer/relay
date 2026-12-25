"""Independent reference for the deterministic numeric fixture in sampler.cpp."""
from array import array
from subprocess import check_output

# Per 128-frame window, signed sum and energy. Recorded from the retired
# engine at 7710df4 before removal. Keep these independent of the Rust build.
expected = [
    (-6.50499913, 20.20475619),
    (-5.16666661, 14.58160876),
    (-5.74234526, 31.07668704),
    (-3.51534205, 71.29275862),
    (2.25646829, 112.20218616),
    (-1.43144630, 106.20472392),
    (-6.00974883, 53.22526831),
    (-4.23143993, 90.80246273),
    (-6.42304131, 19.19305594),
    (-4.27727824, 13.91080070),
    (-5.97550316, 32.28223298),
    (-5.17454123, 74.71945343),
    (1.40213826, 135.14292374),
    (1.69684906, 106.50256340),
    (-7.06352500, 49.71047910),
    (-4.94685094, 83.92735738),
]

samples = array("f", check_output(["build/live-sampler", "--fixture"]))
assert len(samples) == 2048
for index, (total, energy) in enumerate(expected):
    block = samples[index * 128:(index + 1) * 128]
    assert abs(sum(block) - total) < 0.0001, index
    assert abs(sum(x * x for x in block) - energy) < 0.0001, index
print("PASS: sampler reference levels across 1024 stereo frames")
