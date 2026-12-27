// Copied from the tracking work. Draws shots at goal for the tests.
import Foundation
@testable import GoalCam

/// A repeatable random source.
struct Dice: RandomNumberGenerator {
    var s: UInt64
    init(_ seed: Int) { s = UInt64(seed) &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
    mutating func roll(_ a: Double, _ b: Double) -> Double { .random(in: a...b, using: &self) }
}

/// What happens to the ball, and whether it should count.
enum Shot: String, CaseIterable {
    case hard, placed, tapIn, bounceIn, offKeeper
    case wide, over, saved, post, across, sideNet, noBall
}

struct Body { var x: Double; var y: Double; var vx: Double; var vy: Double; var shade: Double }

/// Draws what the phone behind goal A would film: floor, lines, net, players and a blurred ball, with noise.
struct GoalCam_Scene {
    let pitch = PitchSpec()
    let camera: CameraModel
    let w: Int, h: Int
    var fps = 60.0, shutter = 1 / 120.0
    var noise = 3.0
    var ballShade = 225.0
    var path: [Vec3] = []      // every 1/480 s
    var bodies: [Body] = []
    var keeper: Body
    let backdrop: [Float]
    let netAlpha: [Float]
    /// How far the net moves after being hit.
    var netHit = Double.infinity
    let shot: Shot
    var crossing: Double?

    static func camera(back: Double, up: Double, tilt: Double, fov: Double, w: Double, h: Double, side: Double) -> [Mark] {
        // Marks come from a real camera placed by hand, then moved a few pixels as a finger would.
        let p = PitchSpec(), f = w / 2 / tan(fov * .pi / 360)
        let c = Vec3(-back, p.width / 2 + side, up), t = tilt * .pi / 180
        func px(_ q: Vec3) -> Vec2 {
            let dx = q.x - c.x, dy = q.y - c.y, dz = q.z - c.z
            let fwd = dx * cos(t) - dz * sin(t), down = -dz * cos(t) - dx * sin(t)
            return Vec2(w / 2 + f * dy / fwd, h / 2 + f * down / fwd)
        }
        return (p.goalFrame(.a) + [Vec3(20, 0, 0), Vec3(20, 20, 0)]).map { Mark(place: $0, pixel: px($0)) }
    }

    init(_ shot: Shot, seed: Int, w: Int = 960, h: Int = 540, fov: Double = 104) throws {
        var d = Dice(seed * 31 + 7)
        for _ in 0..<5 { _ = d.next() }
        self.w = w; self.h = h; self.shot = shot
        let marks = Self.camera(back: d.roll(2.2, 3.5), up: d.roll(2.4, 3.0), tilt: d.roll(27, 33), fov: fov,
                                w: Double(w), h: Double(h), side: d.roll(-0.4, 0.4))
        camera = try CameraModel.solve(marks: marks, pitch: pitch, width: Double(w), height: Double(h), fieldOfView: fov)
        noise = d.roll(1.5, 4.5)
        shutter = 1 / d.roll(60, 240)
        ballShade = d.roll(0, 1) < 0.8 ? d.roll(200, 245) : d.roll(150, 200)
        keeper = Body(x: 0.7, y: 10 + d.roll(-0.5, 0.5), vx: 0, vy: d.roll(-0.6, 0.6), shade: d.roll(30, 170))
        for _ in 0..<5 {
            bodies.append(.init(x: d.roll(3, 18), y: d.roll(3, 17), vx: d.roll(-2.5, 2.5), vy: d.roll(-2.5, 2.5), shade: d.roll(25, 200)))
        }
        if shot == .noBall {
            // Someone runs up to the goal and into the net without the ball.
            bodies.append(.init(x: 4, y: 10 + d.roll(-1, 1), vx: -d.roll(2, 3), vy: 0, shade: d.roll(25, 200)))
        }

        // Floor, lines and wall.
        var back = [Float](repeating: 0, count: w * h), net = back
        let floor = d.roll(90, 140)
        var grain = Dice(seed + 99)
        for y in 0..<h { for x in 0..<w {
            let p = Vec2(Double(x) + 0.5, Double(y) + 0.5)
            var v = 70.0 + 20 * sin(Double(x) / 37)
            if let g = camera.ground(p), g.x < 43 {
                v = floor + 12 * sin(g.y * 5) - g.x * 0.8
                let t = max(0.04, 0.6 / camera.scale(at: g))
                let line = abs(g.x) < t || abs(g.y) < t || abs(g.y - 20) < t || abs(g.x - 20) < t
                    || abs(hypot(g.x, g.y - 10) - 6) < t
                if line { v = 215 }
            }
            back[y * w + x] = Float(v + grain.roll(-3, 3))
            // Net: 10 cm squares on the back sheet at x = -1 and the sloping roof.
            let a = camera.ball(at: p, diameterPixels: 100, realDiameter: 1), dir = (a - camera.position).unit
            let k = (-1 - camera.position.x) / dir.x, q = camera.position + dir * k
            if dir.x > 0, q.z > 0, q.z < 2, abs(q.y - 10) < 1.5 {
                let mpp = 1 / camera.scale(at: q), cord = 0.004
                func cover(_ u: Double) -> Double { let m = abs(u / 0.1 - (u / 0.1).rounded()) * 0.1; return m < mpp / 2 ? min(1, cord / mpp) : 0 }
                net[y * w + x] = Float(min(1, cover(q.y) + cover(q.z)))
            }
        } }
        backdrop = back; netAlpha = net
        defer { if shot == .noBall { crossing = nil; netHit = .infinity } }
        path = Self.fly(shot, &d, pitch, &keeper, &netHit, &crossing)
    }

    static func fly(_ shot: Shot, _ d: inout Dice, _ p: PitchSpec, _ keeper: inout Body,
                    _ netHit: inout Double, _ crossing: inout Double?) -> [Vec3] {
        let dt = 1 / 480.0, r = 0.1
        var pos = Vec3(d.roll(6, 11), 10 + d.roll(-4, 4), r)
        var speed = d.roll(14, 24), aim = Vec3(0, 10 + d.roll(-1.2, 1.2), d.roll(0.2, 1.6))
        switch shot {
        case .placed: speed = d.roll(8, 13); aim.z = r
        case .tapIn: pos = Vec3(d.roll(1.5, 3), 10 + d.roll(-1, 1), r); speed = d.roll(3, 6); aim.z = r
        case .bounceIn: aim.z = r; speed = d.roll(9, 14)
        case .wide: aim.y = 10 + (d.roll(0, 1) < 0.5 ? -1 : 1) * d.roll(1.75, 3)
        case .over: aim.z = d.roll(2.3, 3.2)
        case .post: aim.y = 10 + (d.roll(0, 1) < 0.5 ? -1.55 : 1.55)
        case .sideNet: aim.y = 10 + (d.roll(0, 1) < 0.5 ? -1 : 1) * d.roll(1.65, 1.9); pos.y = aim.y > 10 ? 17 : 3
        case .across: pos = Vec3(d.roll(0.4, 1.2), 5, r); aim = Vec3(pos.x, 15, r); speed = d.roll(7, 14)
        default: break
        }
        let start = 0.9
        let flat = (pow(aim.x - pos.x, 2) + pow(aim.y - pos.y, 2)).squareRoot(), t = flat / speed
        var v = Vec3((aim.x - pos.x) / t, (aim.y - pos.y) / t, (aim.z - pos.z) / t + (aim.z > r + 0.01 ? 4.905 * t : 0))
        if shot == .bounceIn { v.z = 2.5 }
        if shot == .saved || shot == .offKeeper { keeper.vy = 0; keeper.y = 10 + (aim.y - 10) * 0.6 + pos.y * 0 }
        var out: [Vec3] = [], touched = false, inside = false
        for i in 0..<(480 * 4) {
            let now = Double(i) * dt
            out.append(shot == .noBall ? Vec3(30, 18, r) : pos)
            if now < start { continue }
            let old = pos
            v.z -= 9.81 * dt
            pos = pos + v * dt
            if pos.z < r {
                let bounced = v.z < -0.5
                pos.z = r; v.z = bounced ? -v.z * 0.6 : 0
                let keep = bounced ? 0.93 : 0.9992
                v.x *= keep; v.y *= keep
            }
            if !touched, pos.x < 0.75, shot == .saved || shot == .offKeeper {
                touched = true
                v = shot == .saved ? Vec3(d.roll(1, 6), d.roll(-4, 4), d.roll(0, 2)) : Vec3(v.x * 0.35, d.roll(-0.4, 0.4), 1)
            }
            if !touched, shot == .post, pos.x < 0.1 { touched = true; v = Vec3(-v.x * 0.5, d.roll(-3, 3), v.z * 0.5) }
            if old.x >= 0, pos.x < 0, abs(pos.y - 10) < 1.5, pos.z < 2 { inside = true; crossing = now }
            if inside {
                if pos.x < -0.9 { if netHit > now { netHit = now }; pos.x = -0.9; v = Vec3(abs(v.x) * 0.06, v.y * 0.2, v.z * 0.2) }
                if abs(pos.y - 10) > 1.4 { pos.y = 10 + (pos.y > 10 ? 1.4 : -1.4); v.y *= -0.1 }
            } else if pos.x < 0, pos.x > -1, abs(pos.y - 10) < 1.65, pos.z < 2 {
                pos.y = 10 + (pos.y > 10 ? 1.65 : -1.65); v = Vec3(v.x * 0.1, v.y * -0.1, v.z)
            }
            if pos.x < -2.2 { pos.x = -2.2; v = Vec3(-v.x * 0.3, v.y * 0.5, v.z * 0.5) }
        }
        return out
    }

    func ball(_ t: Double) -> Vec3 { path[min(path.count - 1, max(0, Int(t * 480)))] }

    func frame(_ t: Double, into out: inout [UInt8], _ d: inout Dice) {
        var img = backdrop
        var things: [(Double, () -> Void)] = []
        func ellipse(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ shade: Double, _ weight: Float = 1) {
            let x0 = max(0, Int(cx - rx - 1)), x1 = min(w - 1, Int(cx + rx + 1))
            let y0 = max(0, Int(cy - ry - 1)), y1 = min(h - 1, Int(cy + ry + 1))
            guard x0 <= x1, y0 <= y1 else { return }
            for y in y0...y1 { for x in x0...x1 {
                let e = (pow((Double(x) + 0.5 - cx) / rx, 2) + pow((Double(y) + 0.5 - cy) / ry, 2)).squareRoot()
                let a = Float(min(1, max(0, (1 - e) * min(rx, ry) + 0.5))) * weight
                if a > 0 { let i = y * w + x; img[i] += (Float(shade * (1 - 0.25 * max(0, (Double(y) - cy) / ry))) - img[i]) * a }
            } }
        }
        func body(_ b: Body, _ k: Double) {
            let x = b.x + b.vx * t, y = b.y + b.vy * t
            guard x > -0.9 else { return }
            let parts: [(Double, Double, Double, Double, Double)] = [
                (0.12 * sin(t * 9 + k), 0.4, 0.09, 0.42, b.shade * 0.7), (-0.12 * sin(t * 9 + k), 0.4, 0.09, 0.42, b.shade * 0.7 + 10),
                (0, 1.12, 0.22, 0.36, b.shade), (0.3 * sin(t * 7 + k), 1.1, 0.07, 0.3, 150), (0, 1.45, 0.07, 0.14, 140), (0, 0.8, 0.19, 0.18, b.shade * 0.7), (0, 1.62, 0.11, 0.13, 140)]
            things.append((hypot(x - camera.position.x, y - camera.position.y), {
                for q in parts {
                    let c = Vec3(x, y + q.0, q.1)
                    guard let px = camera.project(c) else { continue }
                    let s = camera.scale(at: c)
                    ellipse(px.x, px.y, q.2 * s, q.3 * s, q.4)
                }
            }))
        }
        for (i, b) in bodies.enumerated() { body(b, Double(i)) }
        body(keeper, 9)
        let at = ball(t)
        things.append((hypot(at.x - camera.position.x, at.y - camera.position.y), {
            // Exposure blur: the average of the ball at several moments.
            guard let p0 = camera.project(ball(t - shutter / 2)), let p1 = camera.project(ball(t + shutter / 2)) else { return }
            let s = camera.scale(at: at), rad = 0.1 * s
            let smear = hypot(p1.x - p0.x, p1.y - p0.y), n = max(1, Int(smear / 1.0))
            if n == 1 { ellipse(p0.x, p0.y, rad, rad, ballShade); return }
            let x0 = max(0, Int(min(p0.x, p1.x) - rad - 1)), x1 = min(w - 1, Int(max(p0.x, p1.x) + rad + 1))
            let y0 = max(0, Int(min(p0.y, p1.y) - rad - 1)), y1 = min(h - 1, Int(max(p0.y, p1.y) + rad + 1))
            guard x0 <= x1, y0 <= y1 else { return }
            let ux = (p1.x - p0.x) / smear, uy = (p1.y - p0.y) / smear
            for y in y0...y1 { for x in x0...x1 {
                let dx = Double(x) + 0.5 - p0.x, dy = Double(y) + 0.5 - p0.y
                let along = dx * ux + dy * uy, off = abs(dx * uy - dy * ux)
                guard off < rad + 0.5 else { continue }
                let half = max(0, rad * rad - off * off).squareRoot()
                let cover = (min(along + half, smear) - max(along - half, 0)) / smear
                let a = Float(max(0, min(1, cover)) * min(1, rad + 0.5 - off))
                if a > 0 { let i = y * w + x; img[i] += (Float(ballShade) - img[i]) * a }
            } }
        }))
        for thing in things.sorted(by: { $0.0 > $1.0 }) { thing.1() }
        let sway = t > netHit ? 5 * exp(-(t - netHit) * 2.5) * sin((t - netHit) * 25) : 0
        let shift = Int(sway.rounded())
        // The camera's automatic exposure drifts by up to a tenth.
        let gain = 1 + 0.1 * sin(t * 1.3 + noise * 9)
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x, sx = min(w - 1, max(0, x + shift))
            let a = netAlpha[y * w + sx]
            var v = img[i]; if a > 0 { v += (200 - v) * a }
            let bits = d.next()
            // Sum of four bytes is close enough to a bell curve for sensor noise.
            let n = Double(bits & 255) + Double(bits >> 8 & 255) + Double(bits >> 16 & 255) + Double(bits >> 24 & 255)
            out[i] = UInt8(max(0, min(255, Double(v) * gain + (n - 510) / 147 * noise)))
        } }
    }
}
