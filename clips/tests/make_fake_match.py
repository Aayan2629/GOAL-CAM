"""Makes a pretend match with known timing: python tests/make_fake_match.py FOLDER
Every frame carries its true time as black and white blocks, so finished clips can be measured."""
import subprocess
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from goalclips.media import ffmpeg  # noqa: E402

R, LENGTH, CLAP = 16000, 300, 20.0
GOALS = [(95.0, "A", "Sam"), (170.0, "B", ""), (240.0, "A", "Long one from Aayan")]
# camera: first moment filmed, seconds filmed, clock speed error, metres from the clap, noise
CAMERAS = {1: (3.2, 290, 0, 22, .02), 2: (7.9, 285, 2e-5, 20, .02), 3: (0.0, 296, -2e-5, 6, .04), 4: (11.4, 230, 0, 12, .03)}


def world_sound(rng):
    x = np.zeros(LENGTH * R, np.float32)
    def bang(t, loud, ms, low):
        n = int(ms * R / 1000 * 6)
        i = int(t * R)
        b = rng.standard_normal(n) * np.exp(-np.arange(n) / (ms * R / 1000))
        if low:
            b = np.convolve(b, np.ones(12) / 12, "same") * 2
        x[i:i + n] += (b * loud)[: len(x[i:i + n])]
    for t in np.sort(rng.uniform(CLAP + 6, LENGTH - 1, 260)):
        bang(t, rng.uniform(.03, .2), rng.uniform(4, 20), True)
    for t in rng.uniform(0, LENGTH - 2, 60):   # shouts
        n = int(rng.uniform(.3, .9) * R)
        i, f = int(t * R), rng.uniform(300, 900)
        x[i:i + n] += .05 * np.sin(2 * np.pi * f * np.arange(n) / R) * np.hanning(n)
    bang(CLAP, .8, 6, False)
    return x


def make(folder):
    folder.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(4)
    sound = world_sound(rng)
    for cam, (begin, length, drift, metres, noise) in CAMERAS.items():
        own = np.arange(int(length * R)) / R
        true = begin + own * (1 + drift)
        heard = np.interp(true - metres / 343, np.arange(len(sound)) / R, sound)
        echo = np.roll(heard, int(.031 * R)) * .4 + np.roll(heard, int(.067 * R)) * .25
        x = (heard + echo) / (1 + metres / 15) + rng.standard_normal(len(own)) * noise * .1
        for t in rng.uniform(5, length - 1, 25):  # knocks only this phone hears
            i = int(t * R)
            x[i:i + 800] += rng.standard_normal(800) * np.exp(-np.arange(800) / 100) * .3
        wav = folder / f"{cam}.raw"
        (np.clip(x, -1, 1) * 30000).astype("<i2").tofile(wav)
        fps = 30
        hdr = cam == 4
        codec = (["-c:v", "libx265", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1", "-x265-params",
                  "log-level=error:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc", "-color_primaries", "bt2020",
                  "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc"] if hdr
                 else ["-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p"])
        p = subprocess.Popen([ffmpeg(), "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "gray", "-s", "320x180", "-r", str(fps),
                              "-i", "-", "-f", "s16le", "-ar", str(R), "-ac", "1", "-i", str(wav), "-vf", "scale=960:540:flags=neighbor",
                              *codec, "-g", "60", "-c:a", "aac", "-shortest", str(folder / f"{cam}.mov")], stdin=subprocess.PIPE)
        for i in range(int(length * fps)):
            ms = int(round((begin + i / fps * (1 + drift)) * 1000))
            f = np.full((180, 320), 70, np.uint8)
            for b in range(19):
                f[10:26, 8 + b * 16:24 + b * 16] = 235 if ms >> b & 1 else 16
            for b in range(3):
                f[40:56, 8 + b * 16:24 + b * 16] = 235 if cam >> b & 1 else 16
            x0 = int(160 + 120 * np.sin(i / 40 + cam))
            f[100:150, x0:x0 + 14] = 200
            p.stdin.write(f.tobytes())
        p.stdin.close()
        p.wait()
        wav.unlink()
    lines = ["# time on the stopwatch, goal end, name"]
    for t, side, who in GOALS:
        s = t - CLAP
        lines.append(f"{int(s // 60)}:{int(s % 60):02d} {side} {who}".strip())
    (folder / "goals.txt").write_text("\n".join(lines) + "\n")


if __name__ == "__main__":
    make(Path(sys.argv[1]))
