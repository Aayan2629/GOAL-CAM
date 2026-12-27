# Saved matches

On the main phone, in the app's Documents folder (visible in the Files app and in Finder):

```
Matches/<match id>/match.json
Matches/<match id>/<goal id>-<phone id>.mov
```

`match.json` holds `startedAt` and `goals`. Each goal has `side` (A is the left goal), `time`, `automatic` and `clips`. Each clip has `spot`, `file`, `start` and `duration`.

`time` and `start` are both seconds on the main phone's clock. So the goal happens `goal.time - clip.start` seconds into a clip, and clips of the same goal line up the same way. A clip runs from 30 seconds before the goal to 5 seconds after.

`Matches/<match id>/positions.jsonl` has one merged `PositionFrame` per line, about 5 a second, on the same clock. It is only there if tracking was on.

Each camera phone keeps its full match in `Recordings/<match id>/`, as 10 second `.mov` pieces with times in `index.json`.
