# GOAL-CAM tracking

Follows people and the ball, and spots goals, on the camera phones. No internet and no paid service.

- **People** come from Apple's Vision framework, which is built into iOS. Strictly, that is a small on-device AI model.
- **The ball and goals** use no AI model. The code remembers the empty scene, looks for small round things that moved, and works out distance from how big the ball looks.

## In the app

The code is in `GoalCam/Tracking`, and the app uses it from `CameraNode.swift`. `Tracking` here and `bench/Positions.swift` are links to the app's own files, so the tests always run the code the app ships.

`LiveMatchTracker.problem` holds a sentence to show when marks are missing or don't fit. `PitchSurvey(cornersInOrder:)` turns four scanned corners into a pitch size and a scan error.

If the 0.5x camera corrects its own bending, `fieldOfView` must be the corrected one: `format.geometricDistortionCorrectedVideoFieldOfView` when `device.isGeometricDistortionCorrectionEnabled`.

## Where the phones go

For automatic goals, spots 1 and 2 must see the whole goal frame **and the floor inside the net**. From 2.2 to 3.5 m behind the line and 2.4 to 3 m up, that needs the **0.5x lens**, tilted down about 30 degrees. The normal lens is too narrow: the ball leaves the bottom of the picture as it goes in.

The phone must not move after its points are marked.

## Measured so far

All of this is from made-up shots and players, drawn and moved by `bench/`. **None of it has been measured on a real match yet.**

| Test | Result |
|---|---|
| Goals caught, 60 frames a second | 185 of 200 |
| Hard shots alone | 29 of 40. The rest are mostly hidden by the keeper or bounce straight back out |
| Goal time more than half a second off | 5 of those 185, at worst 0.74 s early |
| Goals caught, 30 frames a second | 93 of 100 |
| Other plays wrongly called goals | 0 of 420 (wide, over, saved, post, side netting, passes across goal, a player in the net) |
| Player count exactly right, 2 cameras | 75% of the time, within one 97% |
| Player count exactly right, 4 cameras | 94% of the time, within one 99% |

The goal rows use fresh shots that weren't used for tuning (`goals --from 500`). An earlier set of 120 plays still gives one false goal, so expect a rare one.

The count includes anyone inside the lines, so a referee on the pitch is counted too.

## Testing on a real video

`swift build -c release` in this folder, then `.build/release/trackbench goals`, `people` or `camera` for the made-up tests.

For a video filmed from behind a goal, write a `setup.json` with the six marked points (`u`, `v` from 0 to 1 across the picture, and pitch metres), and a text file with one real goal time in seconds on each line:

```json
{"side":"A","length":40,"width":20,"points":[{"u":0.31,"v":0.82,"x":0,"y":8.5,"z":0}]}
```

```
ffmpeg -i match.mov -vf fps=60,scale=1920:1080 -f rawvideo -pix_fmt gray - | .build/release/trackbench video --setup setup.json --goals goals.txt
```

It prints the goals it found, then how many it caught, missed and made up.
