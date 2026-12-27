# Positions, scan and goal events

The Swift types are in [Positions.swift](../GoalCam/Positions.swift). Use them as they are, so nothing has to be translated.

## Pitch coordinates

Metres, seen from above, the same way round as the main screen.

- `x` runs from 0 at goal A (left) to `length` at goal B (right).
- `y` runs from 0 at sideline 1 (top) to `width` at sideline 2 (bottom).
- Camera spots: 1 behind goal A, 2 behind goal B, 3 and 5 on sideline 1, 6 and 4 on sideline 2. Spots 3 and 6 are nearer goal A.

## What the scan gives you: `PitchMap`

The main phone is walked round the pitch and measures it with ARKit.

| Field | Meaning |
|---|---|
| `length`, `width` | Measured size. 40 by 20 if nobody scanned |
| `goalWidth`, `goalHeight` | 3 m, 2 m |
| `scanned` | False when the size is only the default |
| `cameras[spot]` | Measured `x`, `y` and `height` of each camera, when marked |

The scan can't tell which way a camera points. So on each camera phone someone also drags markers onto known points. Each gives a `PitchPoint`, pairing a place in the picture (`u`, `v`, 0 to 1 from the top left, upright) with a place on the pitch (`x`, `y`, and height `z`). Spots 1 and 2 mark six: both post bases, both crossbar ends and both ends of the halfway line. The sideline spots mark four floor points. `PitchMap.landmarks(_:)` lists them in order.

## What a tracker does: `MatchTracker`

One runs on each camera phone.

```swift
init(spot: Int, pitch: PitchMap, points: [PitchPoint], fieldOfView: Double?)   // points is empty if nobody set them
func process(_ picture: CVPixelBuffer, upsideDown: Bool, time: Double) -> TrackerOutput
```

- Pictures are 1920 by 1080, 420v, landscape, every frame filmed, 60 a second where the phone can. Frames that arrive while it is busy are skipped, so return quickly. `fieldOfView` is in degrees across the picture. Stabilisation is off, and focus and white balance are locked while filming. Exposure is not, because daylight changes over a match.
- `time` is seconds on that phone's own clock. Put the same clock in what you return. The app converts it to the main phone's clock.
- `positions` is a `PositionFrame` with `source` set to the spot. Person ids need to stay the same only within one camera.
- `goal` is a `GoalEvent`, sent once per goal. The app ignores a second one for the same end within 8 seconds.

- `seesGoal` is false when a camera at spot 1 or 2 can't see enough of the goal. The app shows a warning.

## On the main phone: `PositionMerging`

Receives the newest frame from each camera, none older than a second, and returns one merged frame with `source` 0. The count is the number of people inside the lines.

## JSON

```json
{"version":1,"time":1234.5,"source":1,"pitchLength":40,"pitchWidth":20,
 "people":[{"id":7,"x":12.3,"y":8.1,"confidence":0.8}],
 "ball":{"x":20.0,"y":10.0,"confidence":0.6}}
```

`ball` is left out when it can't be seen. `team` is optional.
