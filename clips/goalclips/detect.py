"""Finds the players and the ball in each angle, and follows them. Runs on this computer, free and offline."""
from __future__ import annotations

import json
import os
from pathlib import Path

import numpy as np

from .media import colour, frames

# The model is stored in pieces because it was too big to copy over as one file.
MODELS = Path(__file__).resolve().parent.parent / "models"
MODEL_BYTES = 120116548


def _pieces():
    return sorted(MODELS.glob("rfdetr-small.onnx.part*"))


FPS = 4
W, H, TILE = 910, 512, 512
PERSON, BALL = 1, 37
MEAN = np.array([0.485, 0.456, 0.406], np.float32)
STD = np.array([0.229, 0.224, 0.225], np.float32)
_session = None


def available() -> bool:
    if sum(p.stat().st_size for p in _pieces()) != MODEL_BYTES:
        return False
    try:
        import onnxruntime  # noqa: F401
        return True
    except Exception:
        return False


def _model():
    global _session
    if _session is None:
        import onnxruntime as ort
        opts = ort.SessionOptions()
        opts.intra_op_num_threads = max(1, (os.cpu_count() or 4) - 2)
        _session = ort.InferenceSession(b"".join(p.read_bytes() for p in _pieces()), opts, providers=["CPUExecutionProvider"])
    return _session


def _boxes(picture):
    """Two overlapping squares cover the wide picture at full detail."""
    found = []
    for x0 in (0, W - TILE):
        x = (picture[:, x0:x0 + TILE].astype(np.float32) / 255 - MEAN) / STD
        dets, logits = _model().run(None, {"input": x.transpose(2, 0, 1)[None]})
        p = 1 / (1 + np.exp(-logits[0]))
        for kind, least in ((PERSON, 0.4), (BALL, 0.3)):
            for i in np.flatnonzero(p[:, kind] > least):
                cx, cy, w, h = dets[0][i] * TILE
                found.append((kind, float(p[i, kind]), cx - w / 2 + x0, cy - h / 2, cx + w / 2 + x0, cy + h / 2))
    found.sort(key=lambda f: -f[1])
    kept = []
    for f in found:
        if all(k[0] != f[0] or _same(k[2:], f[2:]) < 0.55 for k in kept):
            kept.append(f)
    return kept


def _same(a, b):
    """Overlap as a share of the smaller box, so someone cut in half by a tile edge isn't counted twice."""
    w = min(a[2], b[2]) - max(a[0], b[0])
    h = min(a[3], b[3]) - max(a[1], b[1])
    if w <= 0 or h <= 0:
        return 0.0
    return w * h / max(1e-6, min((a[2] - a[0]) * (a[3] - a[1]), (b[2] - b[0]) * (b[3] - b[1])))


def follow(per_frame):
    """Gives each person a number that stays with them in this angle. It isn't who they are."""
    tracks, following, nxt = {}, {}, 1
    for i, people in enumerate(per_frame):
        pairs = []
        for tid, (last, x, y, h, vx, vy) in following.items():
            gap = i - last
            for j, b in enumerate(people):
                bx, by, bh = (b[0] + b[2]) / 2, b[3], b[3] - b[1]
                far = np.hypot(bx - x - vx * gap, by - y - vy * gap) / max(h, bh, 1)
                if far < 0.55 + 0.15 * gap and 0.6 < bh / max(h, 1) < 1.7:
                    pairs.append((far, tid, j))
        used_t, used_b = set(), set()
        for _, tid, j in sorted(pairs):
            if tid in used_t or j in used_b:
                continue
            used_t.add(tid)
            used_b.add(j)
            b, old = people[j], following[tid]
            bx, by, gap = (b[0] + b[2]) / 2, b[3], i - old[0]
            following[tid] = (i, bx, by, b[3] - b[1], 0.5 * old[4] + 0.5 * (bx - old[1]) / gap,
                              0.5 * old[5] + 0.5 * (by - old[2]) / gap)
            tracks[tid].append((i, *b))
        for j, b in enumerate(people):
            if j not in used_b:
                following[nxt] = (i, (b[0] + b[2]) / 2, b[3], b[3] - b[1], 0.0, 0.0)
                tracks[nxt] = [(i, *b)]
                nxt += 1
        following = {t: s for t, s in following.items() if i - s[0] <= FPS * 1.5}
    # Drop blips, then number people in order of how long they were seen.
    good = sorted((t for t in tracks.values() if len(t) >= FPS), key=lambda t: -len(t))
    return {n: t for n, t in enumerate(good, 1)}


def watch(video, t0, t1, cache: Path, work: Path) -> dict:
    """Players and ball in one angle from match time t0 to t1. Kept on disk, so a second run is instant."""
    key = [video.path.name, video.path.stat().st_size, round(video.at(t0), 2), round(t1 - t0, 2), FPS]
    if cache.exists():
        old = json.loads(cache.read_text())
        if old["key"] == key:
            old["people"] = {int(k): v for k, v in old["people"].items()}
            return old
    s0, s1 = max(0, video.at(t0)), min(video.info.duration, video.at(t1))
    pics = frames(video.path, s0, s1 - s0, FPS, (W, H), colour(video.info, work))
    people, balls = [], []
    for i, pic in enumerate(pics):
        found = _boxes(pic)
        people.append([[round(float(v), 1) for v in f[2:]] for f in found if f[0] == PERSON])
        ball = next((f for f in found if f[0] == BALL), None)
        if ball:
            balls.append([i, *(round(float(v), 1) for v in ball[2:]), round(ball[1], 2)])
    out = {"key": key, "from": video.offset + video.rate * s0, "fps": FPS, "size": [W, H],
           "frames": len(pics), "people": follow(people), "ball": balls}
    cache.parent.mkdir(parents=True, exist_ok=True)
    cache.write_text(json.dumps(out))
    return out
