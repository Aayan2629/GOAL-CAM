"""Lines the videos up by their sound, then finds the clap."""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np

from .media import ClipError, audio

RATE = 8000


def onsets(x: np.ndarray, rate: int) -> np.ndarray:
    """How suddenly the sound gets louder, `rate` times a second. Bangs, kicks and claps stand out."""
    hop = RATE // rate
    n = len(x) // hop
    if n < 3:
        return np.zeros(max(n, 1), np.float32)
    # Differencing keeps the crisp part of the sound and drops wind and rumble. In pieces, to save memory.
    energy = np.empty(n, np.float32)
    step = 60 * rate
    for i in range(0, n, step):
        k = min(step, n - i)
        d = np.diff(x[i * hop:(i + k) * hop].astype(np.float32), prepend=np.float32(x[max(0, i * hop - 1)]))
        energy[i:i + k] = np.square(d).reshape(k, hop).mean(1)
    level = np.log(energy + 25.0)
    rise = np.maximum(0, np.diff(level, prepend=level[0]))
    return np.minimum(rise, np.quantile(rise, 0.998) + 1e-6)


def _score(a, b, min_overlap):
    """Match score for every shift of b against a, in standard deviations. Returns shifts and scores."""
    a, b = a - a.mean(), b - b.mean()
    a, b = a / (a.std() + 1e-9), b / (b.std() + 1e-9)
    size = 1 << int(np.ceil(np.log2(len(a) + len(b))))
    c = np.fft.irfft(np.fft.rfft(a, size) * np.conj(np.fft.rfft(b, size)), size)
    shifts = np.arange(-len(b) + 1, len(a))
    c = c[shifts % size]
    overlap = np.minimum(len(a), shifts + len(b)) - np.maximum(0, shifts)
    return shifts, np.where(overlap >= min_overlap, c / np.sqrt(np.maximum(overlap, 1)), 0)


@dataclass
class Fit:
    offset: float
    rate: float
    good: bool
    windows: int
    spread: float


def compare(a: np.ndarray, b: np.ndarray) -> Fit:
    """Where b sits in a: time in a = offset + rate * time in b."""
    ca, cb = onsets(a, 100), onsets(b, 100)
    shortest = min(len(ca), len(cb))
    shifts, s = _score(ca, cb, min(3000, shortest // 2))
    k = int(np.argmax(s))
    rough = shifts[k] / 100
    away = np.abs(shifts - shifts[k]) > 100
    clear = s[k] > 7 and s[k] > 1.25 * (s[away].max() if away.any() else 0)
    # Check it in up to 16 separate places. Agreement between them is the real proof.
    fa, fb = onsets(a, 500), onsets(b, 500)
    lo, hi = max(0, -rough), min(len(b) / RATE, len(a) / RATE - rough)
    width = min(30.0, (hi - lo) / 3)
    if width < 2:
        return Fit(rough, 1.0, bool(clear), 0, 0.0)
    points = []
    for t in np.linspace(lo, hi - width, 16 if hi - lo > 240 else 6):
        w = fb[int(t * 500):int((t + width) * 500)]
        i0 = int((t + rough - 0.4) * 500)
        z = fa[max(0, i0):i0 + len(w) + 400]
        if len(z) < len(w) or w.std() == 0 or z.std() == 0:
            continue
        sh, sc = _score(z, w, len(w) * 0.9)
        j = int(np.argmax(sc))
        if sc[j] > 6:
            points.append((t + width / 2, (max(0, i0) + sh[j]) / 500 - t))
    if len(points) < 3:
        return Fit(rough, 1.0, bool(clear), len(points), 0.0)
    p = np.array(points)
    mid = np.median(p[:, 1])
    keep = p[np.abs(p[:, 1] - mid) < 0.12]
    if len(keep) < max(3, 0.6 * len(p)):
        return Fit(rough, 1.0, bool(clear), len(points), float(np.ptp(p[:, 1])))
    slope = 0.0
    if np.ptp(keep[:, 0]) > 600:  # phone clocks drift apart slowly, which only shows over many minutes
        d = [(q[1] - r[1]) / (q[0] - r[0]) for i, r in enumerate(keep) for q in keep[i + 1:] if q[0] - r[0] > 200]
        slope = float(np.clip(np.median(d), -1e-4, 1e-4)) if d else 0.0
    base = float(np.median(keep[:, 1] - slope * keep[:, 0]))
    left = keep[:, 1] - slope * keep[:, 0] - base
    return Fit(base, 1.0 + slope, True, len(keep), float(np.median(np.abs(left))))


def line_up(match, say):
    """Places every video on one timeline. The longest video sets the clock."""
    videos = match.videos
    sound = {}
    for v in videos:
        if v.info.has_audio:
            say(f"  Listening to camera {v.camera} ({v.path.name})")
            sound[id(v)] = audio(v.path, RATE)
    first = max(videos, key=lambda v: (id(v) in sound, v.info.duration))
    first.offset, first.how = 0.0, "sets the clock"
    left = [v for v in videos if v is not first]

    # Claps typed into goals.txt win over listening.
    if first.camera in match.claps:
        for v in list(left):
            if v.camera in match.claps and sum(o.camera == v.camera for o in videos) == 1:
                v.offset, v.how = match.claps[first.camera] - match.claps[v.camera], "lined up by the claps in goals.txt"
                left.remove(v)

    while left:
        progress = False
        for v in list(left):
            if id(v) not in sound:
                continue
            for p in [p for p in videos if p.offset is not None and id(p) in sound and p.camera != v.camera]:
                f = compare(sound[id(p)], sound[id(v)])
                if f.good:
                    v.offset, v.rate = p.offset + p.rate * f.offset, p.rate * f.rate
                    v.how = f"lined up by sound, {f.windows} places agree to about {max(f.spread, 0.002) * 1000:.0f} ms"
                    left.remove(v)
                    progress = True
                    break
        if left and not progress:
            v = max(left, key=lambda v: v.info.duration)
            left.remove(v)
            if v.info.created and first.info.created:
                v.offset, v.how = v.info.created - first.info.created, "placed by the phone's clock only"
                match.warnings.append(f"{v.path.name} couldn't be matched by sound, so it's placed by the phone's clock and "
                                      f"may be a second or two out. To fix it, add a line for each camera to goals.txt "
                                      f"saying when the clap is in that video, like: clap {v.camera} 0:12.4")
            else:
                v.how = "not used"
                match.warnings.append(f"{v.path.name} couldn't be lined up, so it's left out. To use it, add a line for each "
                                      f"camera to goals.txt saying when the clap is, like: clap {v.camera} 0:12.4")
    match.videos = [v for v in videos if v.offset is not None]
    return sound


def find_clap(match, sound):
    """The sharpest bang that every camera heard near the start. Returns match time and whether it's clear."""
    for v in match.videos:
        if v.camera in match.claps:
            return v.offset + v.rate * match.claps[v.camera], True
    heard = [v for v in match.videos if id(v) in sound]
    if not heard:
        raise ClipError("The videos have no sound, so I can't find the clap. Add a line to goals.txt like: clap 1 0:12")
    begin = min(v.start for v in heard)
    starters = {}
    for v in heard:  # the first video from each camera
        if v.start < begin + 600 and (v.camera not in starters or v.start < starters[v.camera].start):
            starters[v.camera] = v
    group = list(starters.values())
    t0 = max(v.start for v in group)
    t1 = min(t0 + 180, min(v.end for v in group))
    if t1 - t0 < 1:
        raise ClipError("The cameras never filmed at the same time at the start. Add a line to goals.txt like: clap 1 0:12")
    grid = np.arange(t0, t1, 0.01)
    total = np.full(len(grid), np.inf)
    for v in group:
        x = sound[id(v)].astype(np.float32)
        i0 = max(0, int(v.at(t0) * RATE))
        x = np.diff(x[i0:int(v.at(t1) * RATE) + 1])
        n = len(x) // 80
        e = np.sqrt(np.square(x[: n * 80]).reshape(n, 80).mean(1))
        # Loud, and quiet just before it.
        pad = np.pad(e, (20, 0), mode="edge")
        before = np.lib.stride_tricks.sliding_window_view(pad, 18)[: n].mean(1)
        jump = np.maximum(0, e - 2 * before)
        jump /= np.quantile(jump, 0.999) + 1e-6
        jump = np.lib.stride_tricks.sliding_window_view(np.pad(jump, 12), 25).max(1)  # sound takes time to cross a pitch
        m = min(n, len(grid))
        cur = np.zeros(len(grid))
        cur[:m] = jump[:m]
        total = np.minimum(total, cur)
    k = int(np.argmax(total))
    others = total[np.abs(grid - grid[k]) > 1.0]
    clear = bool(total[k] > 0 and (not len(others) or total[k] > 1.5 * others.max()))
    window = np.flatnonzero(total >= total[k] * 0.999)
    window = window[np.abs(window - k) < 30]
    return float(grid[int(window.mean())]), clear
