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
    private struct Crossing { var time: Double; var pace: Double; var shade: Double; var unbroken: Bool; var count: Int; var isShot: Bool; var entry: Sighting }
    /// Things seen going over the line lately. One becomes a goal once a ball settles in the net.
    private var crossings: [Crossing] = []
    /// Where the last goal's ball came to rest.
    private var lastRest: Vec3?
    /// Fast, steady runs at goal in the last half second, by path.
    private var shots: [Int: Shot] = [:]
    private struct Shot { var time: Double; var place: Vec3; var speed: Vec3; var shade: Double }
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
        for path in paths { if let s = shot(path, time) { shots[path.id] = s } }
        shots = shots.filter { time - $0.value.time < 0.5 }
        for path in paths where path.sightings.count >= 2 && path.sightings.last!.time == time {
            // Only when it has just come in, or has just been spotted already in there.
            let last = path.sightings.suffix(2).map { isInside($0.place) }
            if last[1], !last[0] || path.sightings.count == 2,
               let c = crossed(path, entry: last[0] ? path.sightings[0] : path.sightings.last!) { crossings.append(c) }
        }
        crossings.removeAll { time - $0.time > 2.5 }
        if insideNow(time) { lastInside = time }
        if !ready {
            let sinceGoal = time - lastGoal
            // The ball is usually picked out of the net. If it's left there, start again anyway.
            guard sinceGoal > restAfterGoal, time - lastInside > 1 || sinceGoal > 15 else { return nil }
            ready = true
            crossings = []
        }
        for path in paths {
            // A hard shot can bounce straight back out, so being well inside for a moment is enough for those.
            if let c = crossings.first(where: { stayed(path, after: $0, time) }) {
                return called(at: c.time, confidence: 0.7, now: time, rest: nil)
            }
            guard let rest = resting(path, time) else { continue }
            // Arms and legs cross the line too. The ball is the fast one that matches what's lying in the net.
            let fits = crossings.filter { $0.time < rest.since + 0.05 && abs($0.shade - rest.shade) < 45 }
            if let c = fits.max(by: { score($0, path, rest.since) < score($1, path, rest.since) }) {
                return called(at: c.time, confidence: min(0.95, 0.75 + 0.02 * Double(c.count)), now: time, rest: rest.place)
            }
            if time - rest.since > 0.8, rest.spread < 0.5, lastRest.map({ (rest.place - $0).length > 0.4 }) ?? true {
                // Nobody saw it cross, perhaps because the keeper was in the way, but a ball is now lying in the net.
                let before = seenOutside.last { $0.time < rest.since && rest.since - $0.time < 1 && abs($0.shade - rest.shade) < 45 }
                return called(at: before?.time ?? rest.since, confidence: 0.5, now: time, rest: rest.place)
            }
        }
        return nil
    }

    private func called(at crossed: Double, confidence: Double, now: Double, rest: Vec3?) -> GoalEvent {
        ready = false
        lastGoal = now
        lastRest = rest
        crossings = []
        return GoalEvent(side: side, time: crossed, confidence: confidence)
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
    private func resting(_ path: Path, _ time: Double) -> (place: Vec3, since: Double, spread: Double, shade: Double)? {
        guard path.sightings.last!.time == time else { return nil }
        let low = path.sightings.reversed().prefix {
            isInside($0.place) && $0.place.z < 0.5 && $0.stretch < 1.35
        }
        guard low.count >= 3, let last = low.first, let first = low.last, time - first.time >= 0.16 else { return nil }
        let recent = low.prefix { time - $0.time < 0.8 }
        return (last.place, first.time, recent.map { ($0.place - last.place).length }.max()!,
                recent.map(\.shade).reduce(0, +) / Double(recent.count))
    }

    /// A real shot covers ground quickly in a nearly straight line, which bits of a moving player never do for long.
    private func shot(_ path: Path, _ time: Double) -> Shot? {
        guard let last = path.sightings.last, last.time == time, out(last.place) > 0.1 else { return nil }
        let run = path.sightings.filter { time - $0.time < 0.25 }
        guard run.count >= 4, run.allSatisfy({ $0.stretch < 2.2 && $0.place.z > -0.3 }), let first = run.first, out(first.place) - out(last.place) > 1 else { return nil }
        let n = Double(run.count), mt = run.map(\.time).reduce(0, +) / n
        let spread = run.reduce(0) { $0 + ($1.time - mt) * ($1.time - mt) }
        let middle = run.reduce(Vec3(0, 0, 0)) { $0 + $1.place } * (1 / n)
        let speed = run.reduce(Vec3(0, 0, 0)) { $0 + ($1.place - middle) * (($1.time - mt) / spread) }
        let wobble = run.map { ($0.place - (middle + speed * ($0.time - mt))).length }.max()!
        let towards = side == .a ? -speed.x : speed.x
        // Only hard shots bounce back out. Anything slower settles in the net and is caught that way.
        guard towards > 13, speed.length < 45, wobble < 0.45 else { return nil }
        return Shot(time: time, place: middle + speed * (time - mt), speed: speed,
                    shade: run.map(\.shade).reduce(0, +) / n)
    }

    /// Did this turn up in the net where and when a shot would have?
    private func followsShot(_ entry: Sighting) -> Bool {
        shots.values.contains { s in
            let gap = entry.time - s.time
            guard gap >= 0, gap < 0.4, abs(s.shade - entry.shade) < 45 else { return false }
            // The net stops the ball, so only look as far along its line as the place it turned up.
            let reach = abs(s.speed.x) > 1 ? (entry.place.x - s.place.x) / s.speed.x : 0
            let there = s.place + s.speed * reach
            return reach >= 0 && reach < gap + 0.06 && abs(there.y - entry.place.y) < 0.45 && abs(there.z - entry.place.z) < 0.6
        }
    }

    /// A shot that carried on well past the line and then dropped.
    private func stayed(_ path: Path, after c: Crossing, _ time: Double) -> Bool {
        guard c.isShot, time - c.time < 0.8, path.sightings.last!.time == time,
              let start = path.sightings.firstIndex(where: { $0.time == c.entry.time && $0.pixel == c.entry.pixel }) else { return false }
        let after = path.sightings[start...]
        let good = after.filter {
            isInside($0.place) && out($0.place) < -0.3 && $0.stretch < 1.35 && abs($0.shade - c.shade) < 35
        }
        guard good.count >= 5, Double(good.count) > 0.6 * Double(after.count), let first = good.first,
              time - first.time >= 0.2 else { return false }
        // A ball the net has stopped is falling. A head that only seems to be in the net stays at its height.
        // It falls smoothly too, so a jump means two different things were joined up.
        let smooth = zip(good, good.dropFirst()).allSatisfy {
            abs($1.place.z - $0.place.z) < 0.08 + 6 * ($1.time - $0.time)
        }
        guard smooth else { return false }
        let low = good.suffix(3).map(\.place.z).max()!
        return good.dropLast(3).map(\.place.z).max()! - low > 0.15
    }

    /// Best is the same path that came to rest, then something fast that came in shortly before.
    private func score(_ c: Crossing, _ path: Path, _ rested: Double) -> Double {
        let same = path.sightings.contains { $0.time == c.entry.time && $0.pixel == c.entry.pixel }
        return min(c.pace, 15) * (c.unbroken ? 1.5 : 1) * (same ? 2 : 1) - 8 * (rested - c.time)
    }

    /// Did this come from the pitch, through the mouth of the goal, faster than a walk?
    private func crossed(_ path: Path, entry: Sighting) -> Crossing? {
        let own = path.sightings.filter { $0.time < entry.time && out($0.place) > 0.1 }
        let before = own.count >= 2 ? own : seenOutside.filter { s in
            // The ball vanished for a moment. Whatever came before must be close enough to be the same ball.
            let gap = entry.time - s.time
            return gap > 0 && gap < 0.6 && abs(s.shade - entry.shade) < 45 && (s.place - entry.place).length < min(2.5, 0.6 + 25 * gap)
        }
        guard before.count >= 2, let a = before.last, entry.time - a.time < 0.6 else { return nil }
        let early = before.first { a.time - $0.time < 0.4 } ?? before[0]
        let pace = (out(early.place) - out(entry.place)) / max(entry.time - early.time, 1e-3)
        guard pace > 1.5 else { return nil }
        let oa = out(a.place), k = oa / max(oa - out(entry.place), 1e-6)
        guard inMouth(a.place + (entry.place - a.place) * k, slack: 0.12) else { return nil }
        return Crossing(time: a.time + (entry.time - a.time) * k, pace: pace,
                        shade: entry.shade,
                        unbroken: own.count >= 2, count: before.count, isShot: followsShot(entry), entry: entry)
    }
}
