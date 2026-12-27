"""Everything that talks to ffmpeg."""
from __future__ import annotations

import datetime as dt
import functools
import re
import shutil
import subprocess
from dataclasses import dataclass
from pathlib import Path

import numpy as np

VIDEO_TYPES = {".mov", ".mp4", ".m4v"}


class ClipError(Exception):
    """A problem the person can fix. The message is shown as it is."""


@functools.lru_cache(None)
def ffmpeg() -> str:
    try:
        import imageio_ffmpeg
        return imageio_ffmpeg.get_ffmpeg_exe()
    except Exception:
        found = shutil.which("ffmpeg")
        if not found:
            raise ClipError("ffmpeg is missing. Delete the .venv folder and run Make Clips again.")
        return found


def run(args, stdin=None) -> bytes:
    p = subprocess.run([ffmpeg(), "-hide_banner", "-nostdin", "-loglevel", "error", "-y", *map(str, args)],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if p.returncode:
        tail = p.stderr.decode(errors="replace").strip().splitlines()[-4:]
        raise ClipError("ffmpeg failed: " + " | ".join(tail))
    return p.stdout


@dataclass
class Info:
    duration: float
    fps: float
    hdr: bool
    has_audio: bool
    created: float | None  # seconds since 1970


def probe(path: Path) -> Info:
    text = subprocess.run([ffmpeg(), "-hide_banner", "-nostdin", "-i", str(path)],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE).stderr.decode(errors="replace")
    d = re.search(r"Duration: (\d+):(\d+):([\d.]+)", text)
    video = re.search(r"Stream #.*Video:.*", text)
    if not d or not video:
        raise ClipError(f"{path.name} isn't a video this can read. It may not have finished copying.")
    line = video.group(0)
    fps = re.search(r"([\d.]+) fps", line)
    made = re.search(r"creation_time\s*:\s*(\S+)", text)
    created = None
    if made:
        try:
            created = dt.datetime.fromisoformat(made.group(1).replace("Z", "+00:00")).timestamp()
        except ValueError:
            pass
    return Info(int(d[1]) * 3600 + int(d[2]) * 60 + float(d[3]), float(fps[1]) if fps else 30.0,
                "arib-std-b67" in line, "Audio:" in text, created)


def audio(path: Path, rate: int) -> np.ndarray:
    # first_pts=0 keeps sample 0 at the start of the file, even if the sound begins a little late.
    raw = run(["-i", path, "-map", "0:a:0", "-vn", "-ac", "1", "-af", "aresample=async=1:first_pts=0",
               "-ar", rate, "-f", "s16le", "-"])
    return np.frombuffer(raw, np.int16)


def frames(path: Path, start: float, length: float, fps: float, size, pre="") -> np.ndarray:
    """RGB frames, shape (n, height, width, 3). Sideways or tall video is padded to fit."""
    w, h = size
    chain = f"{pre}fps={fps},{fit(w, h)},format=rgb24"
    raw = run(["-ss", f"{max(0, start):.3f}", "-t", f"{length:.3f}", "-i", path, "-map", "0:v:0", "-an",
               "-vf", chain, "-f", "rawvideo", "-"])
    n = len(raw) // (w * h * 3)
    return np.frombuffer(raw, np.uint8)[: n * w * h * 3].reshape(n, h, w, 3)


def fit(w, h) -> str:
    return (f"scale={w}:{h}:force_original_aspect_ratio=decrease,"
            f"pad={w}:{h}:(ow-iw)/2:(oh-ih)/2,setsar=1")


def hdr_lut(folder: Path) -> Path:
    """iPhones film in HLG HDR by default. This table turns it into normal colour without washing it out."""
    path = folder / "hlg-to-sdr.cube"
    if path.exists():
        return path
    n = 33
    b, g, r = np.meshgrid(*[np.linspace(0, 1, n)] * 3, indexing="ij")
    e = np.stack([r, g, b], -1).reshape(-1, 3)
    a, bb, c = 0.17883277, 0.28466892, 0.55991073
    scene = np.where(e <= 0.5, e ** 2 / 3, (np.exp((e - c) / a) + bb) / 12)
    y = scene @ np.array([0.2627, 0.6780, 0.0593])
    light = scene * (np.maximum(y, 1e-6) ** 0.2)[:, None] * 1000 / 203  # 1.0 is ordinary white
    peak = np.maximum(light.max(1), 1e-6)
    knee, top = 0.6, 1000 / 203
    x = np.clip((peak - knee) / (top - knee), 0, 1)
    s = (top - knee) / (1 - knee)
    rolled = knee + (1 - knee) * (s * x) / (1 + (s - 1) * x)
    light = light * (np.where(peak > knee, rolled, peak) / peak)[:, None]
    m = np.array([[1.6605, -0.5876, -0.0728], [-0.1246, 1.1329, -0.0083], [-0.0182, -0.1006, 1.1187]])
    out = np.clip(light @ m.T, 0, 1) ** (1 / 2.2)
    folder.mkdir(parents=True, exist_ok=True)
    path.write_text(f"LUT_3D_SIZE {n}\n" + "\n".join("%.6f %.6f %.6f" % tuple(v) for v in out) + "\n")
    return path


def colour(info: Info, work: Path) -> str:
    """Filters, ending in a comma, that bring a video to ordinary BT.709 colour."""
    if not info.hdr:
        return ""
    lut = str(hdr_lut(work)).replace("\\", "/").replace("'", r"'\\\''").replace(":", r"\:")
    return (f"scale=in_color_matrix=bt2020:in_range=tv,format=gbrp10le,lut3d='{lut}',"
            f"scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,")


@functools.lru_cache(None)
def encoder() -> tuple:
    """The Mac's hardware encoder if it works here, otherwise the ordinary one."""
    try:
        run(["-f", "lavfi", "-i", "color=s=640x360:d=0.2", "-c:v", "h264_videotoolbox", "-b:v", "4M", "-f", "null", "-"])
        return ("-c:v", "h264_videotoolbox", "-b:v", "16M", "-maxrate", "20M", "-bufsize", "32M", "-profile:v", "high")
    except ClipError:
        return ("-c:v", "libx264", "-preset", "veryfast", "-crf", "19")
