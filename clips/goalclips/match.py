"""Reads a match folder: which video is which camera, and when the goals were."""
from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from pathlib import Path

from .media import VIDEO_TYPES, ClipError, Info, probe

BEFORE, AFTER = 30.0, 5.0


@dataclass
class Video:
    camera: int
    path: Path
    info: Info
    # Match time = offset + rate * seconds into this video. None until it has been lined up.
    offset: float | None = None
    rate: float = 1.0
    how: str = ""

    def at(self, t: float) -> float:
        return (t - self.offset) / self.rate

    @property
    def start(self):
        return self.offset

    @property
    def end(self):
        return self.offset + self.rate * self.info.duration


@dataclass
class Goal:
    number: int
    time: float
    side: str = ""
    note: str = ""


@dataclass
class Match:
    folder: Path
    videos: list
    goals: list
    claps: dict = field(default_factory=dict)  # camera -> seconds into its video
    times_from: int | None = None              # goal times are read off this camera's video
    positions: Path | None = None
    from_app: bool = False
    warnings: list = field(default_factory=list)

    @property
    def cameras(self):
        return sorted({v.camera for v in self.videos})

    def find(self, camera, t0, t1, slack=0.25):
        """The video from this camera that covers t0 to t1."""
        for v in self.videos:
            if v.camera == camera and v.offset is not None and v.start <= t0 + slack and v.end >= t1 - slack:
                return v
        return None

    def spans(self, camera):
        return [(v.start, v.end) for v in self.videos if v.camera == camera and v.offset is not None]


def seconds(text: str) -> float:
    parts = [float(p) for p in text.split(":")]
    if len(parts) not in (2, 3) or any(p >= 60 for p in parts[1:]):
        raise ValueError(text)
    total = 0.0
    for p in parts:
        total = total * 60 + p
    return total


TIME = r"\d+(?::\d+){1,2}(?:\.\d+)?"


def read_goals(path: Path):
    goals, claps, times_from = [], {}, None
    text = path.read_text(encoding="utf-8-sig")
    if text.lstrip().startswith("{\\rtf"):
        raise ClipError("goals.txt was saved as rich text. In TextEdit choose Format > Make Plain Text and save it again.")
    for n, raw in enumerate(text.splitlines(), 1):
        line = raw.split("#")[0].strip()
        if not line:
            continue
        low = line.lower()
        try:
            m = re.fullmatch(rf"clap\s+(?:camera\s+)?(\d)\s+({TIME})", low)
            if m:
                claps[int(m[1])] = seconds(m[2])
                continue
            m = re.fullmatch(r"times\s+(?:from\s+)?(?:video|camera)\s+(\d)", low)
            if m:
                times_from = int(m[1])
                continue
            m = re.fullmatch(rf"({TIME})(?:[\s,]+(?:goal\s+)?([abAB])\b)?[\s,-]*(.*)", line)
            if not m:
                raise ValueError
            goals.append(Goal(0, seconds(m[1]), (m[2] or "").upper(), m[3].strip()))
        except ValueError:
            raise ClipError(f'I can\'t read line {n} of goals.txt: "{raw.strip()}". '
                            'Write each goal like this: 3:42 A Sam') from None
    if not goals:
        raise ClipError("goals.txt has no goals in it. Add one line per goal, like this: 3:42 A Sam")
    goals.sort(key=lambda g: g.time)
    for i, g in enumerate(goals, 1):
        g.number = i
    return goals, claps, times_from


def camera_number(path: Path, root: Path):
    """From a name like '1.mov' or 'Camera 3 second half.mov', or a folder called '1'."""
    names = [path.stem] + ([path.parent.name] if path.parent != root else [])
    for name in names:
        m = re.match(r"(?:camera|cam|spot|phone)?[\s_-]*([1-6])(?!\d)", name, re.I)
        if m:
            return int(m[1])
    return None


def load(folder: Path) -> Match:
    app = folder / "match.json"
    if app.exists():
        return load_app(folder, app)
    files = sorted(p for p in folder.rglob("*")
                   if p.suffix.lower() in VIDEO_TYPES and not p.name.startswith(".")
                   and not {"finished", ".work"} & set(p.relative_to(folder).parts))
    if not files:
        raise ClipError(f"There are no videos in {folder}. Copy the videos from the phones into it.")
    goals_file = folder / "goals.txt"
    if not goals_file.exists():
        raise ClipError(f"There is no goals.txt in {folder}. Copy goals-example.txt there, rename it and fill it in.")
    goals, claps, times_from = read_goals(goals_file)
    match = Match(folder, [], goals, claps, times_from)
    numbers = [camera_number(p, folder) for p in files]
    if None in numbers:
        if any(numbers):
            bad = ", ".join(p.name for p, n in zip(files, numbers) if n is None)
            raise ClipError(f"Some videos have no camera number: {bad}. Rename each to start with its spot, like 1.mov.")
        if len(files) > 6:
            raise ClipError("Rename each video to start with its camera spot, like 1.mov and 2.mov.")
        numbers = list(range(1, len(files) + 1))
        match.warnings.append("The videos aren't numbered, so I guessed: " +
                              ", ".join(f"{p.name} is camera {n}" for p, n in zip(files, numbers)) +
                              ". Rename them 1.mov, 2.mov and so on if that's wrong.")
    match.videos = [Video(n, p, probe(p)) for p, n in zip(files, numbers)]
    return match


def load_app(folder: Path, path: Path) -> Match:
    """A match saved by the GOAL-CAM app. See GOAL-CAM/docs/match-format.md."""
    data = json.loads(path.read_text())
    raw = sorted(data.get("goals", []), key=lambda g: g["time"])
    if not raw:
        raise ClipError("The app saved this match without any goals.")
    began = data.get("startedAt") or raw[0]["time"]
    match = Match(folder, [], [], from_app=True)
    for i, g in enumerate(raw, 1):
        match.goals.append(Goal(i, g["time"], g.get("side", "")))
        for c in g.get("clips", []):
            file = folder / Path(c["file"]).name
            if not file.exists():
                match.warnings.append(f"Goal {i}: camera {c['spot']}'s clip is missing.")
                continue
            match.videos.append(Video(c["spot"], file, probe(file), offset=c["start"], how="timed by the app"))
        for reason in g.get("failures", {}).values() if isinstance(g.get("failures"), dict) else []:
            match.warnings.append(f"Goal {i}: one phone sent no clip ({reason}).")
    if not match.videos:
        raise ClipError("None of the app's clips are in this folder. Copy the whole match folder from the phone.")
    # Work in seconds since kick-off, so captions can show the match time.
    for g in match.goals:
        g.time -= began
    for v in match.videos:
        v.offset -= began
    pos = folder / "positions.jsonl"
    if pos.exists():
        match.positions = pos
        match.app_start = began
    return match
