"""Chooses the angles. All times here are seconds from the goal, so -30 is thirty seconds before it."""
from __future__ import annotations

import json

import numpy as np

from .match import AFTER, BEFORE
from .media import ClipError

GOAL_CAMERA = {"A": 1, "B": 2}
NEAR = {"A": (3, 6), "B": (5, 4)}
SIDE = {3: 1, 5: 1, 4: 2, 6: 2}
STEP = 0.5
FINISH = -7.0      # the camera behind the goal takes over here. Whoever writes the time down is a little late.
SHORTEST = 4.0     # no shot is shorter than this
REPLAY = (-5.0, 1.0)


def covered(match, goal, camera, t0, t1):
    return match.find(camera, goal.time + t0, goal.time + t1) is not None


def interest(seen, times, goal_time):
    """How much each moment of one angle is worth watching: the ball, how big the players are, and movement."""
    w, h = seen["size"]
    fps, n = seen["fps"], max(1, seen["frames"])
    big, move, count, ball = (np.zeros(n) for _ in range(4))
    for track in seen["people"].values():
        prev = None
        for i, x0, y0, x1, y1 in track:
            size = (y1 - y0) / h
            count[i] += 1
            big[i] += min(size, 0.5)
            if prev and i > prev[0]:
                move[i] += min(1.0, np.hypot((x0 + x1) / 2 - prev[1], y1 - prev[2]) / (i - prev[0]) * fps / (y1 - y0 + 1) / 2)
            prev = (i, (x0 + x1) / 2, y1)
    for i, x0, y0, x1, y1, sure in seen["ball"]:
        ball[i] = sure * min(1.0, (x1 - x0) / 10)
    people = np.maximum(count, 1)
    score = 2.2 * ball + 1.5 * np.minimum(1, big / people / 0.25) + 0.8 * np.minimum(1, count / 6) + 0.8 * move / people
    soft = np.convolve(np.pad(score, fps, mode="edge"), np.ones(2 * fps + 1) / (2 * fps + 1), mode="valid")
    at = np.round((times + goal_time - seen["from"]) * fps).astype(int)
    return soft[np.clip(at, 0, n - 1)]


def switch_cost(a, b):
    if a == b:
        return 0.0
    # Cutting between opposite sidelines flips the direction of play, which is hard to follow.
    return 6.0 if SIDE.get(a) and SIDE.get(b) and SIDE[a] != SIDE[b] else 2.0


def choose(match, goal, seen):
    cams = match.cameras
    lo = -BEFORE
    while lo < 0 and not any(covered(match, goal, c, lo, lo + STEP) for c in cams):
        lo += STEP
    hi = AFTER
    while hi > 0 and not any(covered(match, goal, c, hi - STEP, hi) for c in cams):
        hi -= STEP
    if lo >= 0 or hi <= 0:
        raise ClipError(f"Goal {goal.number}: no camera was filming at that time. Check its time in goals.txt.")

    times = np.arange(lo, hi - 1e-6, STEP)
    value = np.full((len(cams), len(times)), -1e6)
    for k, c in enumerate(cams):
        ok = np.array([covered(match, goal, c, t, t + STEP) for t in times])
        base = np.ones(len(times)) * 1.5
        if c in seen:
            base = interest(seen[c], times + STEP / 2, goal.time)
        if c in SIDE:
            base = base + 0.4            # the side view shows a move best
        if goal.side and c in NEAR[goal.side]:
            base = base + 0.4 * (times > -15)
        if goal.side and c == GOAL_CAMERA[goal.side]:
            base = base + np.where(times >= FINISH, 50.0, 0.0)
        value[k] = np.where(ok, base, -1e6)

    # Best route through the angles, holding each for at least SHORTEST.
    hold = int(SHORTEST / STEP)
    n = len(times)
    total = np.concatenate([np.zeros((len(cams), 1)), np.cumsum(value, 1)], 1)
    best = np.full((n + 1, len(cams)), -np.inf)
    back = {}
    for end in range(1, n + 1):
        for k in range(len(cams)):
            for begin in range(0, end):
                if end - begin < hold and not (begin == 0 and end == n):
                    continue
                gain = total[k, end] - total[k, begin]
                if begin == 0:
                    options = [(gain, None)]
                else:
                    options = [(best[begin, j] + gain - switch_cost(cams[j], cams[k]), j) for j in range(len(cams)) if j != k]
                for v, j in options:
                    if v > best[end, k]:
                        best[end, k], back[end, k] = v, (begin, j)
    k, end, shots = int(np.argmax(best[n])), n, []
    while True:
        begin, j = back[end, k]
        shots.append({"camera": cams[k], "from": float(times[begin]), "to": float(times[end - 1] + STEP)})
        if j is None:
            break
        end, k = begin, j
    shots.reverse()

    # Then the finish again, slowly, from the best other angle.
    r0, r1 = max(REPLAY[0], lo), min(REPLAY[1], hi)
    main = next(s["camera"] for s in shots if s["to"] > 0)
    spare = [k for k, c in enumerate(cams) if c != main and covered(match, goal, c, r0, r1)]
    if spare and r1 - r0 > 2:
        near = (times >= r0) & (times < r1)
        k = max(spare, key=lambda k: value[k][near].mean())
        shots.append({"camera": cams[k], "from": r0, "to": r1, "speed": 0.5, "replay": True})
    return {"goal": goal.number, "title": goal.note, "shots": shots}


def check(match, goal, edit):
    """Reads an edit written by hand or by Claude, and says plainly what's wrong with it."""
    where = f"The edit for goal {goal.number}"
    shots = edit.get("shots")
    if not isinstance(shots, list) or not shots:
        raise ClipError(f"{where} has no shots.")
    for i, s in enumerate(shots, 1):
        try:
            cam, a, b, speed = int(s["camera"]), float(s["from"]), float(s["to"]), float(s.get("speed", 1))
        except (KeyError, TypeError, ValueError):
            raise ClipError(f'{where}, shot {i}, needs "camera", "from" and "to".') from None
        if b - a < 0.5 or not 0.2 <= speed <= 1:
            raise ClipError(f"{where}, shot {i}, must last at least half a second, with a speed from 0.2 to 1.")
        if not covered(match, goal, cam, a, b):
            raise ClipError(f"{where}, shot {i}: camera {cam} wasn't filming from {a:g} to {b:g} seconds.")
        s.update({"camera": cam, "from": a, "to": b, "speed": speed})
    return edit


def plan(match, goal, seen, chosen):
    if chosen.exists():
        try:
            return check(match, goal, json.loads(chosen.read_text())), "chosen by Claude or by hand"
        except json.JSONDecodeError as e:
            raise ClipError(f"{chosen.name} isn't valid JSON: {e}") from None
    return check(match, goal, choose(match, goal, seen)), "chosen automatically"
