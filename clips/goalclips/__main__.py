from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

from . import detect, direct, render, sheet, sync
from .match import AFTER, BEFORE, load
from .media import ClipError

HERE = Path(__file__).resolve().parent.parent


def say(text=""):
    print(text, flush=True)


def newest_match() -> Path:
    root = HERE / "matches"
    root.mkdir(exist_ok=True)
    found = [p for p in root.iterdir() if p.is_dir() and not p.name.startswith(".")]
    if not found:
        raise ClipError(f"Make a folder for the match inside {root}, then put the videos and goals.txt in it.")
    return max(found, key=lambda p: max([p.stat().st_mtime] + [q.stat().st_mtime for q in p.iterdir()
                                                               if q.name not in ("finished", ".work")]))


def line_up(match, work, finished):
    """Works out the timeline once and remembers it until a video or goals.txt changes."""
    if match.from_app:
        return
    saved = work / "timeline.json"
    key = [[v.path.name, v.path.stat().st_size, v.camera] for v in match.videos] + [sorted(match.claps.items()), match.times_from]
    key = json.loads(json.dumps(key))
    if saved.exists():
        old = json.loads(saved.read_text())
        if old["key"] == key:
            for v in match.videos:
                v.offset, v.rate, v.how = old["videos"][v.path.name]
            match.videos = [v for v in match.videos if v.offset is not None]
            match.warnings += old["warnings"]
            zero = old["zero"]
            say("Using the line-up from last time.")
            return shift(match, zero)
    say("Lining the videos up by their sound. This takes a minute or two for a full match.")
    everyone, before = list(match.videos), len(match.warnings)
    sound = sync.line_up(match, say)
    for v in everyone:
        say(f"  Camera {v.camera}: {v.how}")
    if match.times_from:
        v = min((v for v in match.videos if v.camera == match.times_from), key=lambda v: v.start, default=None)
        if not v:
            raise ClipError(f"goals.txt takes its times from camera {match.times_from}, but there's no video from it.")
        zero = v.start
    else:
        zero, clear = sync.find_clap(match, sound)
        sheet.clap_sheet(match, zero, finished / "check-the-clap.jpg", work)
        v = min((v for v in match.videos if v.start <= zero <= v.end), key=lambda v: v.camera)
        where = f"{render.clock(v.at(zero))} into camera {v.camera}'s video"
        say(f"  The clap is {where}.")
        if not clear:
            match.warnings.append(f"I'm not sure I found the right clap. I used the bang {where}. Look at check-the-clap.jpg, and if "
                                  f"it's wrong add a line to goals.txt with the right time in that video, like: clap {v.camera} 0:12")
    saved.write_text(json.dumps({"key": key, "zero": zero, "warnings": match.warnings[before:],
                                 "videos": {v.path.name: [v.offset, v.rate, v.how] for v in everyone}}))
    shift(match, zero)


def shift(match, zero):
    for v in match.videos:
        v.offset -= zero


def make(folder: Path, only, angles: bool, detector: bool):
    began = time.time()
    folder = folder.expanduser().resolve()
    if not folder.is_dir():
        raise ClipError(f"There's no folder at {folder}.")
    say(f"Match: {folder.name}")
    match = load(folder)
    finished, work = folder / "finished", folder / ".work"
    finished.mkdir(exist_ok=True)
    work.mkdir(exist_ok=True)
    line_up(match, work, finished)
    smart = detector and detect.available()
    if detector and not smart:
        match.warnings.append("The player and ball finder isn't available, so angles were chosen by simple rules.")

    clips, failed = [], []
    for goal in match.goals:
        name = f"goal-{goal.number:02d}"
        out = finished / f"{name}.mp4"
        if only and goal.number not in only:
            if out.exists():
                clips.append(out)
            continue
        try:
            say(f"\nGoal {goal.number} at {render.clock(goal.time)}" + (f", {goal.note}" if goal.note else ""))
            seen = {}
            for c in match.cameras:
                near = [v for v in match.videos if v.camera == c and v.start < goal.time and v.end > goal.time]
                cache = work / f"{name}-camera-{c}.json"
                if near and (smart or cache.exists()):
                    if not cache.exists():
                        say(f"  Finding the players and ball, camera {c}")
                    v = near[0]
                    t0, t1 = max(v.start, goal.time - BEFORE), min(v.end, goal.time + AFTER)
                    if smart:
                        seen[c] = detect.watch(v, t0, t1, cache, work)
                    else:
                        old = json.loads(cache.read_text())
                        if old["key"][:3] == [v.path.name, v.path.stat().st_size, round(v.at(t0), 2)]:
                            old["people"] = {int(k): p for k, p in old["people"].items()}
                            seen[c] = old
            edit, how = direct.plan(match, goal, seen, folder / "edits" / f"{name}.json")
            say(f"  Angles {how}: " + ", ".join(f"camera {s['camera']}{' replay' if s.get('replay') else ''}" for s in edit["shots"]))
            detail = finished / "details" / name
            detail.mkdir(parents=True, exist_ok=True)
            (detail / "edit.json").write_text(json.dumps(edit, indent=1))
            sheet.goal_sheets(match, goal, seen, detail, work)
            render.clip(match, goal, edit, out, work)
            if angles:
                for c in match.cameras:
                    render.angle(match, goal, c, finished / "every-angle" / f"{name}-camera-{c}.mp4", work)
            clips.append(out)
        except ClipError as e:
            failed.append(str(e))
            say(f"  Skipped. {e}")
    if clips:
        say("\nJoining the reel")
        render.reel(clips, finished / "reel.mp4", work)
    notes = match.warnings + failed
    if notes:
        say("\nThings to check:")
        for n in notes:
            say(f"  - {n}")
    say(f"\n{len(clips)} goal clip{'s' if len(clips) != 1 else ''} in {finished} ({time.time() - began:.0f} seconds)")
    return 0 if clips else 1


def main():
    p = argparse.ArgumentParser(prog="goalclips", description="Turns match videos into goal clips and a reel.")
    p.add_argument("folder", nargs="?", type=Path, help="the match folder. Left out, it uses the newest one in matches")
    p.add_argument("--goal", type=int, action="append", help="only remake this goal. Can be repeated")
    p.add_argument("--no-angles", action="store_true", help="skip the uncut clip from every camera")
    p.add_argument("--no-detector", action="store_true", help="skip finding players and the ball, which is faster")
    a = p.parse_args()
    try:
        return make(a.folder or newest_match(), a.goal, not a.no_angles, not a.no_detector)
    except ClipError as e:
        say(f"\nStopped. {e}")
        return 1
    except KeyboardInterrupt:
        say("\nStopped.")
        return 1


if __name__ == "__main__":
    sys.exit(main())
