# Goal clips

Turns the videos from your phones into one clip per goal, with the 30 seconds before it from different angles, and a reel of them all. It runs on your Mac, costs nothing, and doesn't upload anything.

## At the match

1. Start every phone, in landscape.
2. Do one loud clap that every phone can hear, away from other noise. Start a stopwatch on the clap.
3. For each goal, write down the stopwatch time and which goal the ball went into. **A** is the goal beside camera 1, and **B** is the goal beside camera 2.
4. Don't stop or move the phones until the end. Leave the stopwatch running at half time.

## After the match

1. Make a folder for the match inside `matches`, such as `matches/monday`.
2. AirDrop the videos into it. Name each one after its camera spot: `1.mov`, `2.mov`, `3.mov`. If a phone made two videos, use `1 first half.mov` and `1 second half.mov`.
3. Copy `goals-example.txt` into the same folder, rename it `goals.txt`, and put in your goals.
4. Double-click `Make Clips.command`. The first time, it spends a few minutes setting up.

If your Mac won't open it, open Terminal, type `bash ` with a space after it, drag `Make Clips.command` into the window and press Return.

## What you get

In a folder called `finished`, inside your match folder:

| File | What it is |
|---|---|
| `reel.mp4` | Every goal, one after another |
| `goal-01.mp4` and so on | One goal: the build-up, the finish from behind the goal, then a slow replay from another angle |
| `every-angle` | The same 35 seconds from each camera, uncut |
| `check-the-clap.jpg` | The moment it thinks was the clap. Check this first |
| `details` | Pictures and notes about each goal, for choosing better angles |

## If something is off

**Every goal is wrong by the same amount.** It picked the wrong clap. Find the clap in camera 1's video and add this line to `goals.txt`, with your time: `clap 1 0:12.4`

**One camera is out of step.** Add a `clap` line for every camera, each with the time in its own video.

**You forgot the clap or the stopwatch.** Watch camera 1's video, write down the goal times you see there, and add this line: `times from video 1`

**It's slow.** Expect very roughly 20 minutes for 10 goals from 4 cameras. Finding the players and the ball takes most of the time. To skip that, run `bash "Make Clips.command" matches/monday --no-detector` in Terminal.

**One goal needs redoing.** Run `bash "Make Clips.command" matches/monday --goal 3`.

## Matches filmed with the GOAL-CAM app

Plug the main phone into the Mac, open it in Finder, choose Files, and drag the match's folder out of GOAL-CAM into `matches`. It needs no `goals.txt`, clap or renaming. Then double-click `Make Clips.command`.

## Having Claude choose the angles

The first version of each clip picks angles by where the ball and players are easiest to see. For a better cut, ask Claude to edit the goals. Claude looks at the pictures in `finished/details`, then writes its choices to `edits/goal-01.json` in the match folder. Run `Make Clips.command` again to use them. This sends still pictures of the players to Claude, so make sure they're fine with that.

```json
{
  "title": "Sam finishes a quick break",
  "shots": [
    {"camera": 3, "from": -30, "to": -8},
    {"camera": 1, "from": -8, "to": 5},
    {"camera": 4, "from": -4, "to": 1, "speed": 0.5, "replay": true}
  ]
}
```

Times are seconds from the goal time, so `-8` is 8 seconds before it. Delete the file to go back to the automatic cut.

## What's inside

Players and the ball are found by [RF-DETR Small](https://github.com/roboflow/rf-detr), which is free for commercial use under Apache 2.0. The numbers it gives players last only for that goal and that camera. They don't say who anyone is.

The model file (120 MB) isn't in this repository. Without it, the tool still makes clips, but picks angles by simple rules. It is RF-DETR Small exported to ONNX, split in order into `models/rfdetr-small.onnx.part0` and so on.

Keep match videos out of GitHub, because they're large and show people's faces.
