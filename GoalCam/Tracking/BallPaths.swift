import Foundation

/// Links ball-shaped spots from frame to frame into paths.
struct BallPaths {
    struct Sighting { var time: Double; var pixel: Vec2; var diameter: Double; var place: Vec3; var stretch: Double; var shade: Double }
    struct Path { var id: Int; var sightings: [Sighting]; var velocity: Vec2 }

    private var nextID = 0
    private(set) var paths: [Path] = []
    let ballDiameter: Double

    init(ballDiameter: Double) { self.ballDiameter = ballDiameter }

    mutating func follow(_ spots: [BallSpot], _ time: Double, place: (BallSpot) -> Vec3) {
        var free = spots
        paths.sort { $0.sightings.count > $1.sightings.count }
        for i in paths.indices {
            let last = paths[i].sightings.last!, dt = time - last.time
            let speed = (paths[i].velocity.x * paths[i].velocity.x + paths[i].velocity.y * paths[i].velocity.y).squareRoot()
            let guess = Vec2(last.pixel.x + paths[i].velocity.x * dt, last.pixel.y + paths[i].velocity.y * dt)
            // A new path has no speed yet, so let it jump as far as a 30 m/s shot would.
            let reach = paths[i].sightings.count < 3
                ? last.diameter * (1 + 30 / ballDiameter * dt)
                : last.diameter * 1.5 + speed * dt
            let options = free.indices.filter {
                let ratio = free[$0].diameter / last.diameter
                return ratio > 0.6 && ratio < 1.7 && abs(free[$0].shade - last.shade) < 60 && gap(free[$0].centre, guess) < reach
            }
            guard let pick = options.min(by: { gap(free[$0].centre, guess) < gap(free[$1].centre, guess) }) else { continue }
            let s = free.remove(at: pick)
            paths[i].velocity = Vec2((s.centre.x - last.pixel.x) / dt, (s.centre.y - last.pixel.y) / dt)
            paths[i].sightings.append(Sighting(time: time, pixel: s.centre, diameter: s.diameter, place: place(s), stretch: s.stretch, shade: s.shade))
        }
        paths += free.enumerated().map { n, s in Path(id: nextID + n, sightings: [Sighting(time: time, pixel: s.centre, diameter: s.diameter, place: place(s), stretch: s.stretch, shade: s.shade)], velocity: Vec2(0, 0)) }
        nextID += free.count
        for i in paths.indices { paths[i].sightings.removeAll { time - $0.time > 3 } }
        paths.removeAll { $0.sightings.isEmpty || time - $0.sightings.last!.time > 0.4 }
    }

    private func gap(_ a: Vec2, _ b: Vec2) -> Double {
        ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }
}

/// Picks out the ball anywhere on the pitch, for the live map. A dropped-out ball shows as no ball.
final class BallMapper {
    private let camera: CameraModel, pitch: PitchSpec
    private var follower: BallPaths

    init(camera: CameraModel, pitch: PitchSpec) {
        self.camera = camera; self.pitch = pitch
        follower = BallPaths(ballDiameter: pitch.ballDiameter)
    }

    /// `people` are boxes in the same pixels as the spots. Heads and hands are round too, so spots in the
    /// upper part of a person don't count.
    func update(_ spots: [BallSpot], people: [(min: Vec2, max: Vec2)], turned: Bool = false,
                time: Double) -> PositionFrame.Ball? {
        let usable = spots.filter { s in
            place(s) != nil && !people.contains { b in
                let down = (turned ? b.max.y - s.centre.y : s.centre.y - b.min.y) / (b.max.y - b.min.y)
                return s.centre.x > b.min.x && s.centre.x < b.max.x && down > 0 && down < 0.75
            }
        }
        follower.follow(usable, time) { place($0) ?? Vec3(0, 0, 0) }
        let moving = follower.paths.compactMap { p -> (score: Double, at: Vec3)? in
            let s = p.sightings.filter { time - $0.time < 1.5 }
            guard s.count >= 4, let last = s.last, last.time == time else { return nil }
            let travelled = s.map { ($0.place - s[0].place).length }.max()!
            guard travelled > 0.6 else { return nil }
            return (Double(min(s.count, 20)) + min(travelled, 10), last.place)
        }
        guard let best = moving.max(by: { $0.score < $1.score }) else { return nil }
        return .init(x: best.at.x, y: best.at.y, confidence: min(0.95, 0.3 + best.score / 45))
    }

    /// On the floor if it looks the right size for that spot on the floor, otherwise in the air.
    private func place(_ s: BallSpot) -> Vec3? {
        let inPlay = { (p: Vec3) in
            (-1...self.pitch.length + 1).contains(p.x) && (-1...self.pitch.width + 1).contains(p.y)
        }
        if let g = camera.ground(s.centre, z: pitch.ballDiameter / 2), inPlay(g) {
            let ratio = s.diameter / (camera.scale(at: g) * pitch.ballDiameter)
            if ratio > 0.6, ratio < 1.6 { return g }
            if ratio <= 0.6 { return nil }
        }
        let a = camera.ball(at: s.centre, diameterPixels: s.diameter, realDiameter: pitch.ballDiameter)
        return inPlay(a) && a.z > 0 && a.z < 7 ? a : nil
    }
}
