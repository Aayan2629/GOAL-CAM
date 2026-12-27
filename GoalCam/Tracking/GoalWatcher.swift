import Foundation

/// Watches one goal from the camera behind it. It works out how far away the ball is from how big it looks,
/// so a ball seen through the net but still on the pitch isn't mistaken for one that went in.
final class GoalWatcher {
    private typealias Sighting = BallPaths.Sighting
    private typealias Path = BallPaths.Path

    private let side: Side, camera: CameraModel, pitch: PitchSpec
    private var follower: BallPaths
    private var paths: [Path] { follower.paths }
    private var seenOutside: [Sighting] = []
    /// The ball was seen going over the line. It becomes a goal once the ball settles in the net.
    private var crossing: (time: Double, confidence: Double)?
    /// Where the last goal's ball came to rest.
    private var lastRest: Vec3?
    private var ready = true
    private var lastInside = -Double.infinity
    private var lastGoal = -Double.infinity

    /// How deep the net goes behind the line, in metres.
    var netDepth = 1.2
    /// Quiet time before another goal can count.
    var restAfterGoal = 5.0

    init(side: Side, camera: CameraModel, pitch: PitchSpec) {
        self.side = side; self.camera = camera; self.pitch = pitch
        follower = BallPaths(ballDiameter: pitch.ballDiameter)
    }

    /// Whether the goal and the floor inside the net are in the picture. Without that, goals can't be judged.
    var seesGoal: Bool {
        let line = side == .a ? 0 : pitch.length, back = side == .a ? -0.8 : 0.8
        let half = pitch.goalWidth / 2 - 0.3
        let needed = pitch.goalFrame(side) + [Vec3(line + back, pitch.width / 2 - half, 0), Vec3(line + back, pitch.width / 2 + half, 0)]
        return out(camera.position) < -0.8 && needed.allSatisfy {
            guard let p = camera.project($0) else { return false }
            return p.x >= 0 && p.y >= 0 && p.x <= camera.width && p.y <= camera.height
        }
    }

    /// The part of the picture worth searching: the goal and a margin round it.
    func region(margin: Double = 0.2) -> BallFinder.Region {
        let deep = pitch.goalFrame(side).map { Vec3($0.x + (side == .a ? -netDepth : netDepth), $0.y, $0.z) }
        let px = (pitch.goalFrame(side) + deep).compactMap { camera.project($0) }
        let x0 = px.map(\.x).min() ?? 0, x1 = px.map(\.x).max() ?? camera.width
        let y0 = px.map(\.y).min() ?? 0, y1 = px.map(\.y).max() ?? camera.height
        let mx = (x1 - x0) * margin, my = (y1 - y0) * margin
        let left = max(0, Int(x0 - mx)) & ~1, top = max(0, Int(y0 - my)) & ~1
        let right = min(Int(camera.width), Int(x1 + mx)), bottom = min(Int(camera.height), Int(y1 + my))
        return .init(x: left, y: top, width: max(8, right - left), height: max(8, bottom - top))
    }

    /// Smallest and largest a ball can look between 12 m out on the pitch and the back of the net.
    var ballSizes: (min: Double, max: Double) {
        let sign = side == .a ? 1.0 : -1.0, line = side == .a ? 0 : pitch.length
        let far = camera.scale(at: Vec3(line + 12 * sign, pitch.width / 2, 0.1)) * pitch.ballDiameter
        let near = [0.1, pitch.goalHeight].map {
            camera.scale(at: Vec3(line - netDepth * sign, pitch.width / 2, $0)) * pitch.ballDiameter
        }.max()!
        return (max(4, far * 0.7), min(camera.width / 4, near * 1.6))
    }

    /// Call for every frame, even when nothing was found.
    func update(_ spots: [BallSpot], time: Double) -> GoalEvent? {
        follower.follow(spots, time) {
            camera.ball(at: $0.centre, diameterPixels: $0.diameter, realDiameter: pitch.ballDiameter)
        }
        // Remembered across paths, because a keeper or a bounce can hide the ball for a moment.
        seenOutside.removeAll { time - $0.time > 2 }
        seenOutside += paths.compactMap { p in
            let s = p.sightings.last!
            return s.time == time && p.sightings.count >= 2 && out(s.place) > 0.1 && out(s.place) < 15 ? s : nil
        }
        for path in paths where path.sightings.count >= 2 && path.sightings.last!.time == time {
            if crossing == nil, isInside(path.sightings.last!.place) { crossing = crossed(path) }
        }
        if let c = crossing, time - c.time > 2.5 { crossing = nil }
        if insideNow(time) { lastInside = time }
        if !ready {
            let sinceGoal = time - lastGoal
            // The ball is usually picked out of the net. If it's left there, start again anyway.
            guard sinceGoal > restAfterGoal, time - lastInside > 1 || sinceGoal > 15 else { return nil }
            ready = true
            crossing = nil
        }
        for path in paths {
            guard let rest = resting(path, time) else { continue }
            var goal: GoalEvent?
            if let c = crossing {
                goal = GoalEvent(side: side, time: c.time, confidence: c.confidence)
            } else if time - rest.since > 0.8, rest.spread < 0.12,
                      lastRest.map({ (rest.place - $0).length > 0.4 }) ?? true {
                // Nobody saw it cross, perhaps because the keeper was in the way, but a ball is now lying in the net.
                goal = GoalEvent(side: side, time: rest.since, confidence: 0.5)
            }
            if let goal {
                ready = false
                lastGoal = time
                lastRest = rest.place
                crossing = nil
                return goal
            }
        }
        return nil
    }

    /// Metres out from the goal line. Negative is in the net.
    private func out(_ p: Vec3) -> Double { side == .a ? p.x : pitch.length - p.x }

    private func inMouth(_ p: Vec3, slack: Double) -> Bool {
        abs(p.y - pitch.width / 2) < pitch.goalWidth / 2 + slack && p.z < pitch.goalHeight + slack && p.z > -0.4
    }
    private func isInside(_ p: Vec3) -> Bool {
        let o = out(p)
        return o < -0.12 && o > -netDepth - 0.5 && inMouth(p, slack: 0.1)
    }
    private func insideNow(_ time: Double) -> Bool {
        paths.contains { $0.sightings.last!.time == time && isInside($0.sightings.last!.place) }
    }

    /// A ball caught by the net drops and lies there, low down and perfectly round. Heads and shirts don't.
    private func resting(_ path: Path, _ time: Double) -> (place: Vec3, since: Double, spread: Double)? {
        guard path.sightings.last!.time == time else { return nil }
        let low = path.sightings.reversed().prefix {
            isInside($0.place) && $0.place.z < 0.5 && $0.stretch < 1.35
        }
        guard low.count >= 3, let last = low.first, let first = low.last, time - first.time >= 0.16 else { return nil }
        let recent = low.prefix { time - $0.time < 0.8 }
        return (last.place, first.time, recent.map { ($0.place - last.place).length }.max()!)
    }

    /// Did this come from the pitch, through the mouth of the goal, faster than a walk?
    private func crossed(_ path: Path) -> (time: Double, confidence: Double)? {
        let entry = path.sightings.first { isInside($0.place) }!
        let own = path.sightings.filter { $0.time < entry.time && out($0.place) > 0.1 }
        let before = own.count >= 2 ? own : seenOutside.filter { s in
            // The ball vanished for a moment. Whatever came before must be close enough to be the same ball.
            let gap = entry.time - s.time
            return gap > 0 && gap < 0.6 && (s.place - entry.place).length < min(2.5, 0.6 + 25 * gap)
        }
        guard before.count >= 2, let a = before.last, entry.time - a.time < 0.6 else { return nil }
        let early = before.first { a.time - $0.time < 0.4 } ?? before[0]
        let pace = (out(early.place) - out(entry.place)) / max(entry.time - early.time, 1e-3)
        guard pace > 1.5 else { return nil }
        let oa = out(a.place), k = oa / max(oa - out(entry.place), 1e-6)
        guard inMouth(a.place + (entry.place - a.place) * k, slack: 0.12) else { return nil }
        return (a.time + (entry.time - a.time) * k, min(0.95, 0.75 + 0.02 * Double(before.count)))
    }
}
