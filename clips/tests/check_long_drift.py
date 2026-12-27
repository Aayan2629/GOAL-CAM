"""An hour of sound from two phones whose clocks drift apart, plus two recordings that have nothing in common."""
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from goalclips.sync import RATE, compare  # noqa: E402

rng = np.random.default_rng(1)
N = 3600 * RATE
x = rng.standard_normal(N).astype(np.float32) * .003
for i in rng.integers(0, N - 4000, 2500):
    x[i:i + 2000] += rng.standard_normal(2000).astype(np.float32) * np.exp(-np.arange(2000) / rng.uniform(40, 300)) * rng.uniform(.02, .2)
own = np.arange(3400 * RATE) / RATE
drift, start = 2.5e-5, 41.37
y = np.interp(start + own * (1 + drift), np.arange(N) / RATE, x) + rng.standard_normal(len(own)) * .01
to16 = lambda v: (np.clip(v, -1, 1) * 30000).astype(np.int16)
f = compare(to16(x), to16(y))
errors = [abs(f.offset + f.rate * t - (start + t * (1 + drift))) * 1000 for t in (0, 1700, 3390)]
print(f, "errors in ms:", [round(e, 1) for e in errors])
other = np.zeros(N // 4, np.float32) + rng.standard_normal(N // 4) * .003
for i in rng.integers(0, len(other) - 4000, 600):
    other[i:i + 2000] += rng.standard_normal(2000) * np.exp(-np.arange(2000) / 100) * rng.uniform(.02, .2)
g = compare(to16(x), to16(other))
print("unrelated:", g)
ok = f.good and max(errors) < 25 and not g.good
print("OK" if ok else "FAILED")
sys.exit(not ok)
