"""Picture sheets, so a person or Claude can see what every camera saw without playing the videos."""
from __future__ import annotations

import json
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

from .match import AFTER, BEFORE
from .media import colour, frames
from .render import clock, font

COLOURS = ["#ffd23f", "#4cc9f0", "#ff7ac6", "#80ed99", "#ff9f1c", "#b8a1ff", "#ff6b6b", "#e0fbfc"]


def still(video, t, size, work):
    f = frames(video.path, video.at(t), 0.2, 30, size, colour(video.info, work))
    return Image.fromarray(f[0]) if len(f) else Image.new("RGB", size)


def boxes(img, seen, t, scale):
    d = ImageDraw.Draw(img)
    i = round((t - seen["from"]) * seen["fps"])
    for n, track in seen["people"].items():
        for j, x0, y0, x1, y1 in track:
            if j == i:
                c = COLOURS[n % len(COLOURS)]
                d.rectangle([v * scale for v in (x0, y0, x1, y1)], outline=c, width=2)
                d.text((x0 * scale, y0 * scale - 1), str(n), font=font(15), fill=c, anchor="lb", stroke_width=2, stroke_fill="black")
    for j, x0, y0, x1, y1, _ in seen["ball"]:
        if j == i:
            d.ellipse([x0 * scale - 5, y0 * scale - 5, x1 * scale + 5, y1 * scale + 5], outline="#ff2d2d", width=3)


def strip(match, goal, seen, times, size, columns, out, work, cameras):
    """One block of pictures per camera, each labelled with its camera and time."""
    w, h = size
    rows = -(-len(times) // columns)
    sheet = Image.new("RGB", (w * columns, (h * rows) * len(cameras)), "#111")
    for r, c in enumerate(cameras):
        t0, t1 = goal.time + times[0], goal.time + times[-1]
        v = next((v for v in match.videos if v.camera == c and v.start < t1 and v.end > t0), None)
        if v is None:
            continue
        for k, t in enumerate(times):
            at = goal.time + t
            if not v.start - 0.5 <= at <= v.end + 0.5:
                continue
            at = min(max(at, v.start), v.end - 0.15)  # app clips end right at the last picture
            img = still(v, at, size, work)
            if c in seen:
                boxes(img, seen[c], at, w / seen[c]["size"][0])
            ImageDraw.Draw(img).text((6, 4), f"cam {c}   {t:+.1f}s", font=font(18), fill="white", stroke_width=3, stroke_fill="black")
            sheet.paste(img, ((k % columns) * w, (r * rows + k // columns) * h))
    out.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(out, quality=85)


def movement(match, goal, out):
    """Where everyone went, from above, using the app's tracking."""
    if not match.positions:
        return None
    paths, ball = {}, []
    size = (40.0, 20.0)
    for line in match.positions.read_text().splitlines():
        try:
            f = json.loads(line)
        except ValueError:
            continue
        t = f["time"] - match.app_start - goal.time
        if not -BEFORE <= t <= AFTER:
            continue
        size = (f.get("pitchLength", 40.0), f.get("pitchWidth", 20.0))
        for p in f.get("people", []):
            paths.setdefault(p["id"], []).append((t, p["x"], p["y"]))
        if f.get("ball"):
            ball.append((t, f["ball"]["x"], f["ball"]["y"]))
    paths = {i: p for i, p in paths.items() if len(p) > 5}
    if not paths:
        return None
    s, m = 28, 40
    img = Image.new("RGB", (int(size[0] * s) + 2 * m, int(size[1] * s) + 2 * m), "#14532d")
    d = ImageDraw.Draw(img)
    at = lambda x, y: (m + x * s, m + y * s)
    d.rectangle([*at(0, 0), *at(*size)], outline="white", width=3)
    d.line([at(size[0] / 2, 0), at(size[0] / 2, size[1])], fill="white", width=3)
    summary = {}
    for i, p in paths.items():
        c = COLOURS[i % len(COLOURS)]
        d.line([at(x, y) for _, x, y in p], fill=c, width=3)
        x, y = at(p[-1][1], p[-1][2])
        d.ellipse([x - 12, y - 12, x + 12, y + 12], fill=c)
        d.text((x, y), str(i), font=font(15), fill="black", anchor="mm")
        xy = np.array([q[1:] for q in p])
        summary[i] = {"from": [round(float(v), 1) for v in xy[0]], "to": [round(float(v), 1) for v in xy[-1]],
                      "metres": round(float(np.hypot(*np.diff(xy[::3], axis=0).T).sum()), 1) if len(xy) > 3 else 0}
    if len(ball) > 1:
        d.line([at(x, y) for _, x, y in ball], fill="#93c5fd", width=2)
    img.save(out)
    return summary


def goal_sheets(match, goal, seen, folder: Path, work: Path):
    cams = [c for c in match.cameras if any(a < goal.time + AFTER and b > goal.time - BEFORE for a, b in match.spans(c))]
    strip(match, goal, seen, np.arange(-30, 5.1, 5), (480, 270), 4, folder / "build-up.jpg", work, cams)
    for c in cams:
        strip(match, goal, seen, np.arange(-7.5, 2.1, 0.5), (480, 270), 4, folder / f"finish-camera-{c}.jpg", work, [c])
    moves = movement(match, goal, folder / "movement.png")
    notes = {"goal": goal.number, "match_time": clock(goal.time), "goal_end": goal.side, "note": goal.note, "cameras": {}}
    for c in cams:
        if c in seen:
            s = seen[c]
            notes["cameras"][c] = {
                "ball_seen_in_percent_of_frames": round(100 * len(s["ball"]) / max(1, s["frames"])),
                "players": {n: {"seen_from": round(t[0][0] / s["fps"] + s["from"] - goal.time, 1),
                                "seen_to": round(t[-1][0] / s["fps"] + s["from"] - goal.time, 1)}
                            for n, t in s["people"].items()}}
    if moves:
        notes["movement_in_metres"] = moves
    (folder / "notes.json").write_text(json.dumps(notes, indent=1))


def clap_sheet(match, clap, out: Path, work: Path):
    size, steps = (480, 270), (-0.2, -0.1, 0.0, 0.1)
    vids = [v for v in match.videos if v.start <= clap <= v.end]
    sheet = Image.new("RGB", (size[0] * len(steps), size[1] * len(vids)), "#111")
    for r, v in enumerate(vids):
        for k, s in enumerate(steps):
            img = still(v, clap + s, size, work)
            ImageDraw.Draw(img).text((6, 4), f"cam {v.camera}   clap {s:+.1f}s   video {clock(v.at(clap))}", font=font(18),
                                     fill="white", stroke_width=3, stroke_fill="black")
            sheet.paste(img, (k * size[0], r * size[1]))
    sheet.save(out, quality=85)
