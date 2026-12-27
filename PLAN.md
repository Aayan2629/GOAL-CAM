# Goal Cam: the plan

Draft 2, 27 December 2026. "Goal Cam" is a working name, and building has just started. The code will live at [Aayan2629/GOAL-CAM](https://github.com/Aayan2629/GOAL-CAM).

## What we're making

An iPhone app that films a futsal match from two to six iPhones and gives players a clip of every goal, from every angle.

1. You put the phones in fixed spots around the pitch. The app tells you which phone goes where.
2. One tap starts every camera.
3. When someone scores, the goal is marked, either by a button or by ball tracking.
4. You can replay it straight away.
5. A live map shows where the players are and how many are on the pitch.
6. After the match, the app cuts the 30 seconds before each goal from every phone and builds the reel.

## The short version

- **Tonight:** you want the app finished tonight and submitted to Apple straight away. We'll try for a first build with two cameras, a controller and the goal button. It counts as ready only after it passes a test on real phones.
- **Tomorrow's game (Monday 28 December):** use the app if it passes that test. It can go onto your phones straight from Xcode, without waiting for the App Store. If it doesn't pass, film with the normal Camera app, so you get the footage either way.
- **App Store:** submit as soon as the build passes. Apple decides when it goes live, so don't count on it being in the store for tomorrow. Everything else follows as updates.
- **Ball tracking:** we try it from the start, on tomorrow's footage. The goal button ships either way, so tracking can't hold up the app.

## Camera spots

Each spot has a fixed number, so a spot means the same thing in every match. You need at least two cameras. More cameras fill the next numbers.

```
              Sideline 1
        [3]               [5]
     +-----------------------+
     |           |           |
[1] GOAL A       |        GOAL B [2]
     |           |           |
     +-----------------------+
        [6]               [4]
              Sideline 2
```

| Cameras | Spots used | What you get |
|---|---|---|
| 2 (minimum) | 1, 2 | One behind each goal |
| 4 | 1 to 4 | Adds one on each sideline, at opposite ends |
| 6 | 1 to 6 | One behind each goal, two on each sideline |

Three and five also work by filling the numbers in order.

To cover the whole pitch, use at least four. With two, players at the far end look tiny and block each other.

Mount the phones high and steady, in landscape. Behind a goal, get above the net or just to the side of it, because the camera may focus on the mesh.

**One extra phone is the controller.** It starts the match and has the goal buttons. It doesn't film, because tapping a mounted camera shakes it and nobody can reach one behind a goal during play. So the smallest full setup is three phones: two cameras and a controller.

## How it works

**Joining.** One phone creates a match and the others join it. Each phone is given a spot and shows a small pitch map with its place lit up. The controller shows every phone's connection, battery and free storage.

**Connecting.** You want no Wi-Fi network and no router: open the app, tap Connect, and the phones find each other. iPhones can do this over a direct link, which still uses the Wi-Fi radio, so Wi-Fi stays switched on without joining a network. Apple has deprecated its older toolkit for this (Multipeer Connectivity), so we build on its replacement, Network framework [1]. The newest version of that needs iOS 26, so we need to check which iOS your friends' phones run.

The catch is scale. An Apple engineer says this kind of link isn't meant for large groups and gets much worse with each added phone, and Apple gives no official limit [12]. Two cameras and a controller is the safest size. Six cameras and a controller needs its own test, with a small travel router as the backup.

**Recording.** Every phone records the whole match to its own storage. Only small messages pass between phones during play: start, stop, "goal at this time" and player positions. If the link drops, the filming carries on. The app must stay open on screen, because iPhones don't let apps use the camera in the background [2].

**Lining up the angles.** The controller compares clocks with each phone so that one goal time matches the same moment on all of them. A loud clap at the start is the backup.

**Marking a goal.** The controller has two big buttons: Goal A and Goal B. A tap adds the goal to the match timeline. An undo button handles mistakes.

**Instant replay.** Tapping a goal on the timeline pulls that clip from the camera behind that goal. The other angles wait until after the match.

**After the match.** Each phone cuts its own clips and sends them to the controller, which joins them into a reel. I suggest adding about 5 seconds after the goal to catch the celebration.

**Storage.** 1080p video is roughly 60 MB a minute [3], and 60 frames a second takes more. At that rate:

- One phone filming for an hour uses about 3.6 GB. Six phones use about 22 GB.
- One goal, as a 35-second clip from six angles, is about 210 MB.

So full matches stay on the phones, and only finished clips would go to the cloud. The first version doesn't need the cloud at all, because you can share clips straight from the controller.

## Live pitch view

The controller shows the pitch from above, with a dot for each player and a count of how many people are on it.

- **It runs on the phones, free, with no internet.** Apple's Vision framework, built into iOS, finds people in an image [13]. Strictly speaking that is a small AI model, but it has no bill and nothing leaves the phone.
- **It follows bodies, not faces.** Players are far away and often turned around, so faces wouldn't work well. It also means we never identify anyone.
- **Setup:** you mark the pitch corners once on each camera, so the app can turn what it sees into a spot on the map.
- **Expect mistakes at first.** Players hide behind each other, and two cameras can count the same person twice. The count will be an estimate until we've tuned it on real matches.

## Where AI is used

| When | What runs | Cost |
|---|---|---|
| During the match | Finding people and the ball, on the phones | None |
| After the match | A stronger AI that makes the clips | To be tested |

**The clip maker.** After the match, it gets the goal times, the saved player and ball positions, and the 30 seconds before each goal from every angle. It works out what happened and who moved where, picks the best angles and cuts the clip. "Who" means "player 4", not a name. Simple code can already do the basic cut, so you still get clips if the AI fails.

We'll test it on your MacBook with tomorrow's footage before choosing which AI to use. It means sending video of people to an outside company, so players need to agree to that, and parents for anyone under 18.

**Don't use Gemini in the app.** Google's terms ban its API in apps likely to be used by people under 18, and tell you not to send personal information on the free plan, where people may review what you send [14]. Futsal players include kids. The live view doesn't need it anyway.

## Phone clips for the fence

3D-printed clips will hold the phones on the fence or netting around the pitch, for different phone sizes. They need to:

- hold the phone in landscape, with the camera and charging port clear
- grip tightly enough to survive a ball hitting the fence, with a safety strap as backup
- come off without damaging the venue's fence

We still need the fence type and measurements, the phone models, and whether you can use a 3D printer. For tomorrow, plan on tripods or solid mounts.

## Ball tracking

This is the riskiest part. A futsal ball is small and fast, it blurs, and players hide it. Published research lists the same problems [4]. "Knows where the ball is at all times" is the goal, but expect gaps, especially with only two cameras.

What the app really needs is narrower: did the ball go into this goal? The camera behind each goal has the best chance of answering that.

1. **On your MacBook first.** Run a ball detector on tomorrow's footage and compare it with the written goal list.
2. **Set a pass mark.** I suggest it finds at least 9 in 10 goals with no more than one false goal a match. One game is too small a sample to prove that, so we test on several.
3. **If it passes, move it into the app.** It runs after the match first. Live tracking comes last, because filming and running AI together adds heat and drains the battery.
4. **If it doesn't pass,** the button does the job and tracking suggests goals for you to confirm.

**Licence warning.** Your notes mention YOLO. The popular Ultralytics version requires either publishing your whole app's source code or paying for a licence [5]. I'd start with RF-DETR instead. Its Nano to Large detection models are free for commercial use under Apache 2.0 [6].

## Tomorrow's game

This tests the camera spots, the footage and the clips. If tonight's build passes its phone test, it tests the app too. Before relying on it, record for 10 minutes on every phone and check that all the video saved.

**Before**
- Use at least two phones, in spots 1 and 2. Add 3 and 4 if you have them.
- Set each to 1080p at 60 frames a second, and turn off Auto FPS.
- Charge them, bring power banks, and free up at least 10 GB on each.
- Bring tripods or solid mounts, and tape.
- Turn on airplane mode so calls don't interrupt. If you're using the app, turn Wi-Fi back on afterwards so the phones can connect.
- You've said permission is sorted. For any player under 18, make sure that includes a parent.

**During**
- Start every phone, then do one loud clap that they can all see or hear.
- Someone off the pitch starts a stopwatch at the clap and writes down the time and end of every goal.
- Don't move or stop the phones until the end.

**After**
- Copy the original files to the MacBook with AirDrop or a cable. Messaging apps shrink video.
- Put them in the `soccer` folder with the goal list.

**What we want to learn:** Can you see the ball go in? Do the angles line up? Did any phone overheat, fill up or fall over? Do your friends want the clips?

## Build order

Each stage works on its own, so we always have something to show.

| Stage | What it adds | Done when |
|---|---|---|
| 0. Clips on the MacBook | Cuts tomorrow's footage using the goal list | Your friends have a reel |
| 1. Two cameras and a controller | Joining, spots, start and stop, goal buttons, clips | It gets through a full match without losing footage |
| 2. Replay and reel | Instant replay, all angles joined, sharing | A player gets their goal without the MacBook |
| 3. App Store, version 1 | Two or more cameras, goal button, replay, reel, sharing | Apple approves it |
| 4. Four and six cameras | The remaining spots, tested properly | A full match works on six phones |
| 5. Live pitch view | Player dots and a people count | The count is right most of the time in a real match |
| 6. AI clip maker | Best angles and who moved where | Players prefer its clips to the basic cut |
| 7. Ball tracking in the app | Automatic goals, if it passed the test | It meets the pass mark over several matches |
| 8. Cloud | Clips stored online and shared by link | Players can open their clips anywhere |

The app, the fence clips and the tracking are separate pieces of work that run side by side. Tracking and the live view can move up the order if they test well early.

## Timing

| When | Target |
|---|---|
| Tonight, Sun 27 Dec | First build tried on real phones, and submitted if it passes |
| Mon 28 Dec | Match filmed, on the app or the Camera app |
| Tue 29 Dec | First reel sent to your friends |
| Thu 31 Dec | First ball and player tracking results |
| Sun 3 Jan | App tested at a second match, and a pitch for venues using real clips |

Tonight is a stretch. The code can come together quickly, but testing needs you, the phones and a cable. If the build isn't ready to submit, the fallback is the week of 4 January. New Year may also make venues hard to reach.

### Getting onto the App Store quickly

- **Developer account:** you mentioned on the call that you already have one. Check that it's the paid membership (99 USD a year [8]) and still active. A free Apple account can't publish, and it only runs test versions on up to 3 devices for 7 days at a time [7]. The paid account holder must be a legal adult [8].
- **Start now, alongside the build:** the app name, icon, screenshots, a privacy policy page and a support page. The App Store name has to be free, so have a second choice ready.
- **Make it easy to review:** Apple's reviewer may not have three phones and a pitch. We should include a demo match that works on one phone, plus a short video of the real setup.
- **Review time:** Apple says it typically reviews 90% of submissions within 48 hours [9]. Some developers have recently reported waits of days or weeks [10], and a rejection means fixing and resubmitting. So we control when we submit, but not when it goes live.

## What changed from your notes

| Your notes | This plan |
|---|---|
| 2 to 3 phones | 2 minimum, up to 6 |
| MacBook processes everything after the match | An iPhone app, with the MacBook for early tests |
| Players don't tap anything | Players still don't, but someone off the pitch taps the goal button until tracking is good enough |
| Launch within about a week | First build tried tonight, App Store as soon as it passes, pitch within the week |

Still left for later: in or out calls, naming the scorer, and player stats.

## Competition

Your notes mention Veo. Its Veo Go product already records matches with two iPhones and makes automatic highlights for football [11]. So "films on iPhones" isn't enough of a difference. What we could offer is more angles of each goal, clips players get right after the game, and something made for casual futsal venues. We should ask venues whether they care about that.

## Decisions for you

I've assumed an answer to each, so nothing is stuck.

1. **Who holds the controller?** I've assumed a sub or friend on the sideline.
2. **How many iPhones can you get, which models, and which iOS?** I've assumed three for this week.
3. **Can the first App Store version launch without automatic goals?** Not answered yet. I've assumed yes, because it gets you there sooner. The same goes for the live pitch view.
4. **Who pays?** I've assumed we ask venues and players before building any payments.

## What's next

1. Build and test the first version on real phones.
2. Film tomorrow's match.
3. Test ball tracking, player tracking and the clip maker on that footage.

The code and this plan go into your GitHub repository. Keep match videos out of it, because they're too large and show people's faces.

## Sources

1. [Apple: moving from Multipeer Connectivity to Network framework](https://developer.apple.com/documentation/technotes/tn3213-moving-from-multipeer-connectivity-to-network-framework.md)
2. [Apple: camera not available in the background](https://developer.apple.com/documentation/avfoundation/averror-swift.struct/code/deviceisnotavailableinbackground.md)
3. [Swivl: video resolution and memory on iOS](https://swivl.zendesk.com/hc/en-us/articles/11034359428891-Video-Resolution-and-Memory-FAQs-iOS)
4. [PeerJ: review of ball detection in sports](https://peerj.com/articles/cs-3079)
5. [Ultralytics licensing](https://ultralytics.com/licenses)
6. [Roboflow: RF-DETR licensing](https://roboflow.com/blog/apache-2-rf-detr-vs-agpl)
7. [Apple: comparing memberships](https://developer.apple.com/support/compare-memberships)
8. [Apple: Developer Program enrolment](https://developer.apple.com/help/account/membership/program-enrollment/)
9. [Choicely: app review times in 2026, quoting Apple's target](https://www.choicely.com/tutorials/how-long-does-app-review-take)
10. [Apple Developer Forums: review time complaints](https://developer.apple.com/forums/thread/852350)
11. [Veo Go](https://veo.com/product/veo-go)
12. [Apple Developer Forums: peer-to-peer limits](https://developer.apple.com/forums/thread/785308)
13. [Apple: Vision framework people detection](https://developer.apple.com/documentation/vision/vndetecthumanrectanglesrequest.md)
14. [Google: Gemini API terms](https://ai.google.dev/gemini-api/terms_preview)
