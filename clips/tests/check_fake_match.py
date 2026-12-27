"""Measures the finished clips of the pretend match against the truth: python tests/check_fake_match.py FOLDER"""
import json
import subprocess
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from goalclips.media import ffmpeg  # noqa: E402
from make_fake_match import CAMERAS, GOALS

folder = Path(sys.argv[1])
bad = 0
for n, (true_goal, _, _) in enumerate(GOALS, 1):
    clip = folder / f"finished/goal-{n:02d}.mp4"
    edit = json.loads((folder / f"finished/details/goal-{n:02d}/edit.json").read_text())
    raw = subprocess.run([ffmpeg(), "-loglevel", "error", "-i", str(clip), "-vf", "fps=30,scale=320:180:flags=area,format=gray",
                          "-f", "rawvideo", "-"], capture_output=True).stdout
    f = np.frombuffer(raw, np.uint8).reshape(-1, 180, 320)
    blocks = lambda k, y, count: [f[k, y:y + 8, 12 + b * 16:20 + b * 16].mean() > 120 for b in range(count)]
    t, worst = 0.0, 0
    for s in edit["shots"]:
        length = (s["to"] - s["from"]) / s["speed"]
        errors = []
        for q in np.linspace(.1, .9, 9):
            k = int((t + q * length) * 30)
            ms = sum(v << b for b, v in enumerate(blocks(k, 14, 19)))
            cam = sum(v << b for b, v in enumerate(blocks(k, 44, 3)))
            errors.append(ms / 1000 - (true_goal + s["from"] + (k / 30 - t) * s["speed"]))
            if cam != s["camera"]:
                bad += 1
                print(f"goal {n}: expected camera {s['camera']}, saw {cam}")
        e = float(np.median(errors))
        worst = max(worst, abs(e), key=abs)
        print(f"goal {n} camera {s['camera']} {s['from']:+.1f} to {s['to']:+.1f}: {e * 1000:+.0f} ms from the truth")
        t += length
    if worst > .15 or abs(len(f) / 30 - t) > .1:
        bad += 1
        print(f"goal {n}: too far out ({worst:.3f} s), length {len(f) / 30:.2f} s, expected {t:.2f} s")
print("FAILED" if bad else "All clips line up")
sys.exit(bool(bad))
