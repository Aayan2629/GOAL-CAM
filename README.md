# GOAL-CAM

An iPhone app that films a futsal match from two to six iPhones and gives you a clip of every goal from every angle.

One phone taps **New game** and becomes the main phone. The others tap **Connect** and become cameras. They link directly to each other. Wi-Fi has to be switched on, but nobody joins a network.

## Build

Needs Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate
open GoalCam.xcodeproj
```

In the simulator, the camera is replaced by a drawn pitch, so the whole app can be tried without a phone. Two simulators can connect to each other.

## Formats

- [Positions, scan and goal events](docs/position-format.md)
- [Saved matches](docs/match-format.md)

## What else is here

- [PLAN.md](PLAN.md): the plan, as first written on 27 December 2026
- [tracking](tracking/README.md): tests for the code that follows people and spots goals
- [clips](clips/README.md): the Mac tool that turns match videos into goal clips and a reel
- [fence-clips](fence-clips/README.md): 3D-printable phone holders for the fence, not printed or tested yet

Match videos never go in this repository, because they show people's faces.
