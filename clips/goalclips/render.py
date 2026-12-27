"""Cuts and joins the video."""
from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

from .match import AFTER, BEFORE
from .media import colour, encoder, fit, run

W, H = 1920, 1080
FONTS = ["/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/HelveticaNeue.ttc", "/System/Library/Fonts/Helvetica.ttc",
         "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"]
TAGS = ("-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-movflags", "+faststart",
        "-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-ac", "2")


def font(size):
    for f in FONTS:
        if Path(f).exists():
            face = ImageFont.truetype(f, size)
            try:
                face.set_variation_by_name("Semibold")
            except Exception:
                pass
            return face
    return ImageFont.load_default(size)


def caption(path: Path, big: str, small: str = ""):
    img = Image.new("RGBA", (W, H))
    d = ImageDraw.Draw(img)
    f1, f2 = font(54), font(34)
    while small and d.textlength(small, f2) > 1100:
        small = small[:-2].rstrip() + "…"
    width = max(d.textlength(big, f1), d.textlength(small, f2) if small else 0)
    tall = 148 if small else 100
    x, y = 72, H - 72 - tall
    d.rounded_rectangle((x, y, x + width + 64, y + tall), 22, fill=(12, 16, 14, 205))
    d.text((x + 32, y + (50 if small else tall / 2)), big, font=f1, fill="white", anchor="lm")
    if small:
        d.text((x + 32, y + 108), small, font=f2, fill=(214, 220, 216), anchor="lm")
    img.save(path)


def clock(t):
    t = max(0, int(t))
    return f"{t // 60}:{t % 60:02d}"


def pick_fps(match):
    return 60 if max(v.info.fps for v in match.videos) > 45 else 30


def sound_camera(match, goal, a, b, prefer):
    """One microphone per stretch, so the sound doesn't jump at every cut."""
    for c in [prefer, *match.cameras]:
        v = match.find(c, goal.time + a, goal.time + b, slack=0.6)
        if v and v.info.has_audio:
            return v
    return None


def clip(match, goal, edit, out: Path, work: Path):
    fps = pick_fps(match)
    inputs, parts, labels = [], [], []
    done, runs = 0.0, []      # runs: stretches of continuous sound, as [from, to, length on screen]
    frames_so_far = 0
    for i, s in enumerate(edit["shots"]):
        a, b, speed = s["from"], s["to"], s["speed"]
        v = match.find(s["camera"], goal.time + a, goal.time + b)
        done += (b - a) / speed
        n = round(done * fps) - frames_so_far
        frames_so_far += n
        at = max(0, v.at(goal.time + a))
        inputs += ["-ss", f"{at:.4f}", "-t", f"{b - a + 0.5:.3f}", "-i", v.path]
        parts.append(f"[{i}:v:0]{colour(v.info, work)}setpts=PTS/{speed:g},fps={fps},{fit(W, H)},"
                     f"tpad=stop_mode=clone:stop_duration=2,trim=end_frame={n},setpts=PTS-STARTPTS,format=yuv420p[v{i}]")
        labels.append(f"[v{i}]")
        length = n / fps
        if s.get("replay") or speed != 1:
            # A replay plays over the sound that follows on, usually the celebration.
            if runs and not runs[-1][3]:
                runs.append([runs[-1][1], runs[-1][1] + length, length, True])
            else:
                runs.append([b, b + length, length, True])
        elif runs and not runs[-1][3] and abs(runs[-1][1] - a) < 0.02:
            runs[-1][1] = b
            runs[-1][2] += length
        else:
            runs.append([a, b, length, False])
    count = len(edit["shots"])

    # Caption at the start, and a tag on replays.
    big = f"Goal {goal.number}"
    small = "  ·  ".join(x for x in (clock(goal.time), edit.get("title") or goal.note) if x)
    caption(work / "caption.png", big, small)
    caption(work / "replay.png", "Replay")
    inputs += ["-i", work / "caption.png", "-i", work / "replay.png"]
    parts.append("".join(labels) + f"concat=n={count}:v=1:a=0[joined]")
    parts.append(f"[joined][{count}:v]overlay=enable='lt(t,4)'[named]")
    t, windows = 0.0, []
    for s in edit["shots"]:
        d = (s["to"] - s["from"]) / s["speed"]
        if s.get("replay"):
            windows.append(f"between(t,{t:.3f},{t + d - 0.001:.3f})")
        t += d
    parts.append(f"[named][{count + 1}:v]overlay=enable='{'+'.join(windows) or '0'}'[v]")

    prefer = {"A": 1, "B": 2}.get(goal.side, match.cameras[0])
    k, sounds = count + 2, []
    for j, (a, b, length, replay) in enumerate(runs):
        v = sound_camera(match, goal, a, b, prefer)
        shape = (f"aresample=48000,aformat=channel_layouts=stereo,apad,atrim=end={length:.4f},asetpts=PTS-STARTPTS,"
                 f"afade=t=in:d=0.03,afade=t=out:st={max(0, length - (1.5 if replay else 0.05)):.3f}:d={1.5 if replay else 0.05}")
        if v:
            inputs += ["-ss", f"{max(0, v.at(goal.time + a)):.4f}", "-t", f"{length + 0.2:.3f}", "-i", v.path]
            parts.append(f"[{k}:a:0]{'volume=0.6,' if replay else ''}{shape}[a{j}]")
        else:
            inputs += ["-f", "lavfi", "-t", f"{length:.3f}", "-i", "anullsrc=r=48000:cl=stereo"]
            parts.append(f"[{k}:a]{shape}[a{j}]")
        sounds.append(f"[a{j}]")
        k += 1
    parts.append("".join(sounds) + f"concat=n={len(sounds)}:v=0:a=1[a]")
    save(["-filter_complex", ";".join(parts), "-map", "[v]", "-map", "[a]", "-r", fps, "-t", f"{frames_so_far / fps:.4f}"],
         inputs, out)


def angle(match, goal, camera, out: Path, work: Path):
    """The whole build-up from one camera, uncut."""
    fps = pick_fps(match)
    a, b = -BEFORE, AFTER
    spans = [(x - goal.time, y - goal.time) for x, y in match.spans(camera) if x - goal.time < 0 < y - goal.time]
    if not spans:
        return False
    a, b = max(a, spans[0][0]), min(b, spans[0][1])
    v = match.find(camera, goal.time + a, goal.time + b)
    inputs = ["-ss", f"{max(0, v.at(goal.time + a)):.4f}", "-t", f"{b - a:.3f}", "-i", v.path]
    sound = ["-map", "0:a:0"] if v.info.has_audio else ["-an"]
    save(["-filter_complex", f"[0:v:0]{colour(v.info, work)}fps={fps},{fit(W, H)},format=yuv420p[v]",
          "-map", "[v]", *sound], inputs, out)
    return True


def save(args, inputs, out: Path):
    """Writes beside the target first, so a stopped run never leaves a broken clip behind."""
    out.parent.mkdir(parents=True, exist_ok=True)
    part = out.with_name(out.stem + ".part.mp4")
    try:
        run([*inputs, *args, *encoder(), *TAGS, part])
        part.replace(out)
    finally:
        if part.exists():
            part.unlink()


def reel(clips, out: Path, work: Path):
    listing = work / "reel.txt"
    listing.write_text("".join("file '%s'\n" % str(c.resolve()).replace("'", r"'\''") for c in clips))
    part = out.with_name("reel.part.mp4")
    run(["-f", "concat", "-safe", "0", "-i", listing, "-c", "copy", "-movflags", "+faststart", part])
    part.replace(out)
