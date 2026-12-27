import Foundation

struct Vec2: Codable, Equatable {
    var x: Double, y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// Pitch metres. x runs from goal A's end to goal B's, y from sideline 1 to sideline 2, z is up.
struct Vec3: Codable, Equatable {
    var x: Double, y: Double, z: Double
    init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    func dot(_ b: Vec3) -> Double { x * b.x + y * b.y + z * b.z }
    func cross(_ b: Vec3) -> Vec3 { Vec3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x) }
    var length: Double { dot(self).squareRoot() }
    var unit: Vec3 { self * (1 / max(length, 1e-12)) }
    /// The pitch map's y points down the page, which makes (x, y, up) left-handed. The camera maths needs it flipped.
    var flipped: Vec3 { Vec3(x, -y, z) }
}

struct PitchSpec: Codable, Equatable {
    var length = 40.0
    var width = 20.0
    /// Inside of the posts, and underside of the crossbar. These are futsal's sizes.
    var goalWidth = 3.0
    var goalHeight = 2.0
    /// Futsal balls are about 0.20 m across, size 5 footballs about 0.22 m.
    var ballDiameter = 0.20

    /// Post bases, then crossbar ends.
    func goalFrame(_ side: Side) -> [Vec3] {
        let x = side == .a ? 0 : length, y1 = (width - goalWidth) / 2, y2 = (width + goalWidth) / 2
        return [Vec3(x, y1, 0), Vec3(x, y2, 0), Vec3(x, y1, goalHeight), Vec3(x, y2, goalHeight)]
    }
}

/// A known place on the pitch and the pixel where it appears.
struct Mark { var place: Vec3; var pixel: Vec2 }

enum CalibrationError: Error, Equatable {
    /// Needs four marks on the floor, or four on one goal frame.
    case tooFewPoints
    /// The marks don't describe a real camera view, for example three of them are in a line.
    case badLayout
}

/// Where a fixed phone is, which way it points, and how pitch metres map to its pixels.
struct CameraModel: Codable, Equatable {
    private(set) var width: Double
    private(set) var height: Double
    private(set) var focal: Double
    private var row0: Vec3, row1: Vec3, row2: Vec3
    private var centre: Vec3
    /// Typical distance between the marks and where this camera model puts them, in pixels.
    private(set) var errorPixels = 0.0

    /// Position on the pitch, in metres. Compare two cameras' positions to see how far apart they are.
    var position: Vec3 { centre.flipped }

    /// `fieldOfView` is AVCaptureDevice.Format.videoFieldOfView, in degrees across the picture's width.
    /// Without it, this tries a range of lenses and keeps the one whose view fits the marks best.
    static func solve(marks: [Mark], pitch: PitchSpec, width: Double, height: Double,
                      fieldOfView: Double?) throws -> CameraModel {
        if let fieldOfView {
            return try solve(marks: marks, pitch: pitch, width: width, height: height,
                             focal: width / 2 / tan(fieldOfView * .pi / 360))
        }
        var best: CameraModel?
        var failure: Error = CalibrationError.badLayout
        for degrees in stride(from: 50.0, through: 112.0, by: 1) {
            do {
                let m = try solve(marks: marks, pitch: pitch, width: width, height: height,
                                  focal: width / 2 / tan(degrees * .pi / 360))
                if m.errorPixels < best?.errorPixels ?? .infinity { best = m }
            } catch { failure = error }
        }
        guard let best else { throw failure }
        return best
    }

    private static func solve(marks: [Mark], pitch: PitchSpec, width: Double, height: Double,
                              focal: Double) throws -> CameraModel {
        let points = marks.map { (world: $0.place.flipped, pixel: $0.pixel) }
        let planes: [([(world: Vec3, pixel: Vec2)], Vec3, Vec3)] = [
            (points.filter { $0.world.z == 0 }, Vec3(1, 0, 0), Vec3(0, 1, 0)),
            (points.filter { $0.world.x == 0 }, Vec3(0, 1, 0), Vec3(0, 0, 1)),
            (points.filter { $0.world.x == pitch.length }, Vec3(0, 1, 0), Vec3(0, 0, 1)),
        ]
        let usable = planes.filter { $0.0.count >= 4 }
        guard !usable.isEmpty else { throw CalibrationError.tooFewPoints }
        let models = usable.compactMap { plane -> CameraModel? in
            guard var m = fromPlane(plane.0, plane.1, plane.2, width: width, height: height, focal: focal)
            else { return nil }
            m.refine(points)
            return m
        }
        guard let best = models.min(by: { $0.errorPixels < $1.errorPixels }), best.errorPixels.isFinite,
              best.centre.z > 0, points.allSatisfy({ best.depth($0.world) > 0 })
        else { throw CalibrationError.badLayout }
        return best
    }

    func project(_ p: Vec3) -> Vec2? { projectFlipped(p.flipped) }

    /// Pixels per metre for something at this point.
    func scale(at p: Vec3) -> Double { focal / max(depth(p.flipped), 0.01) }

    /// Where the line of sight through a pixel meets a level `z` metres up. Nil above the horizon.
    func ground(_ pixel: Vec2, z: Double = 0) -> Vec3? {
        let r = ray(pixel)
        guard r.z < -1e-4, centre.z > z else { return nil }
        return (centre + r * ((z - centre.z) / r.z)).flipped
    }

    /// Where a ball is, from its pixel position and how big it looks.
    func ball(at pixel: Vec2, diameterPixels: Double, realDiameter: Double) -> Vec3 {
        let forward = focal * realDiameter / max(diameterPixels, 0.1)
        return (centre + ray(pixel) * forward).flipped
    }

    /// Direction through a pixel, scaled so that one unit is one metre forward.
    private func ray(_ p: Vec2) -> Vec3 {
        let a = (p.x - width / 2) / focal, b = (p.y - height / 2) / focal
        return row0 * a + row1 * b + row2
    }
    private func depth(_ w: Vec3) -> Double { row2.dot(w - centre) }
    private func projectFlipped(_ w: Vec3) -> Vec2? {
        let d = w - centre, z = row2.dot(d)
        guard z > 0.05 else { return nil }
        return Vec2(focal * row0.dot(d) / z + width / 2, focal * row1.dot(d) / z + height / 2)
    }

    private static func fromPlane(_ pts: [(world: Vec3, pixel: Vec2)], _ e1: Vec3, _ e2: Vec3,
                                  width: Double, height: Double, focal: Double) -> CameraModel? {
        let origin = pts.reduce(Vec3(0, 0, 0)) { $0 + $1.world } * (1 / Double(pts.count))
        var ata = [[Double]](repeating: [Double](repeating: 0, count: 8), count: 8)
        var atb = [Double](repeating: 0, count: 8)
        for p in pts {
            let d = p.world - origin, a = d.dot(e1), b = d.dot(e2)
            let u = (p.pixel.x - width / 2) / focal, v = (p.pixel.y - height / 2) / focal
            for (row, rhs) in [([a, b, 1, 0, 0, 0, -u * a, -u * b], u), ([0, 0, 0, a, b, 1, -v * a, -v * b], v)] {
                for i in 0..<8 {
                    atb[i] += row[i] * rhs
                    for j in 0..<8 { ata[i][j] += row[i] * row[j] }
                }
            }
        }
        guard let h = solveLinear(ata, atb) else { return nil }
        let h1 = Vec3(h[0], h[3], h[6]), h2 = Vec3(h[1], h[4], h[7]), h3 = Vec3(h[2], h[5], 1)
        let scale = (h1.length + h2.length) / 2
        guard scale > 1e-9 else { return nil }
        let r1 = h1.unit
        let r2 = (h2 - r1 * r1.dot(h2)).unit
        let r3 = r1.cross(r2), e3 = e1.cross(e2)
        func row(_ k: KeyPath<Vec3, Double>) -> Vec3 {
            e1 * r1[keyPath: k] + e2 * r2[keyPath: k] + e3 * r3[keyPath: k]
        }
        let rows = (row(\.x), row(\.y), row(\.z))
        let t = h3 * (1 / scale)
        let centre = origin - (rows.0 * t.x + rows.1 * t.y + rows.2 * t.z)
        return CameraModel(width: width, height: height, focal: focal,
                           row0: rows.0, row1: rows.1, row2: rows.2, centre: centre)
    }

    /// Nudges the camera until every mark fits as well as possible (Levenberg-Marquardt).
    private mutating func refine(_ pts: [(world: Vec3, pixel: Vec2)]) {
        func residuals(_ m: CameraModel) -> [Double] {
            pts.flatMap { p -> [Double] in
                guard let q = m.projectFlipped(p.world) else { return [1e4, 1e4] }
                return [q.x - p.pixel.x, q.y - p.pixel.y]
            }
        }
        var damping = 1e-3
        var current = residuals(self)
        var cost = current.reduce(0) { $0 + $1 * $1 }
        for _ in 0..<60 {
            var ata = [[Double]](repeating: [Double](repeating: 0, count: 6), count: 6)
            var atb = [Double](repeating: 0, count: 6)
            let step = 1e-5
            let columns = (0..<6).map { i -> [Double] in
                var d = [Double](repeating: 0, count: 6); d[i] = step
                return zip(residuals(moved(d)), current).map { ($0 - $1) / step }
            }
            for i in 0..<6 {
                atb[i] = -zip(columns[i], current).reduce(0) { $0 + $1.0 * $1.1 }
                for j in 0..<6 { ata[i][j] = zip(columns[i], columns[j]).reduce(0) { $0 + $1.0 * $1.1 } }
            }
            for i in 0..<6 { ata[i][i] *= 1 + damping }
            guard let d = solveLinear(ata, atb) else { break }
            let next = moved(d), r = residuals(next), c = r.reduce(0) { $0 + $1 * $1 }
            if c < cost {
                let done = cost - c < 1e-10 * max(cost, 1e-6)
                self = next; current = r; cost = c; damping = max(damping / 5, 1e-9)
                if done { break }
            } else {
                damping *= 5
                if damping > 1e8 { break }
            }
        }
        errorPixels = (cost / Double(pts.count)).squareRoot()
    }

    private func moved(_ d: [Double]) -> CameraModel {
        var m = self
        let w = Vec3(d[0], d[1], d[2]), angle = w.length
        if angle > 0 {
            let k = w.unit, c = cos(angle), s = sin(angle)
            func turn(_ v: Vec3) -> Vec3 { v * c + k.cross(v) * s + k * (k.dot(v) * (1 - c)) }
            m.row0 = turn(row0).unit
            let r1 = turn(row1)
            m.row1 = (r1 - m.row0 * m.row0.dot(r1)).unit
            m.row2 = m.row0.cross(m.row1)
        }
        m.centre = centre + Vec3(d[3], d[4], d[5])
        return m
    }
}

func solveLinear(_ a: [[Double]], _ b: [Double]) -> [Double]? {
    var a = a, b = b
    let n = b.count
    let size = a.flatMap { $0 }.reduce(0) { max($0, abs($1)) }
    for i in 0..<n {
        let p = (i..<n).max { abs(a[$0][i]) < abs(a[$1][i]) }!
        guard abs(a[p][i]) > 1e-13 * size else { return nil }
        a.swapAt(i, p); b.swapAt(i, p)
        for r in (i + 1)..<n {
            let k = a[r][i] / a[i][i]
            if k == 0 { continue }
            for c in i..<n { a[r][c] -= k * a[i][c] }
            b[r] -= k * b[i]
        }
    }
    for i in stride(from: n - 1, through: 0, by: -1) {
        for c in (i + 1)..<max(n, i + 1) { b[i] -= a[i][c] * b[c] }
        b[i] /= a[i][i]
    }
    return b
}

/// Turns the corners marked during the walk-around scan into a pitch size.
struct PitchSurvey: Codable, Equatable {
    var length: Double
    var width: Double
    /// How far the scanned corners are from a true rectangle, in metres. Rescan above about 0.5.
    var error: Double

    /// Corners in floor-plan metres (ARKit's x and z), walking round in the order A1, B1, B2, A2.
    init?(cornersInOrder c: [Vec2]) {
        guard c.count == 4 else { return nil }
        // The best-fitting rectangle's sides follow the average direction of each opposite pair.
        let along = Vec2((c[1].x - c[0].x + c[2].x - c[3].x) / 2, (c[1].y - c[0].y + c[2].y - c[3].y) / 2)
        let across = Vec2((c[3].x - c[0].x + c[2].x - c[1].x) / 2, (c[3].y - c[0].y + c[2].y - c[1].y) / 2)
        let turn = along.x * across.y - along.y * across.x >= 0 ? 1.0 : -1.0
        let ux = along.x + across.y * turn, uy = along.y - across.x * turn
        let n = (ux * ux + uy * uy).squareRoot()
        guard n > 1e-6 else { return nil }
        let u = Vec2(ux / n, uy / n), v = Vec2(-u.y * turn, u.x * turn)
        length = along.x * u.x + along.y * u.y
        width = across.x * v.x + across.y * v.y
        let mx = c.reduce(0) { $0 + $1.x } / 4, my = c.reduce(0) { $0 + $1.y } / 4
        let l = length / 2, w = width / 2
        let signs: [(Double, Double)] = [(-l, -w), (l, -w), (l, w), (-l, w)]
        error = zip(c, signs).map { p, s in
            let x = mx + u.x * s.0 + v.x * s.1, y = my + u.y * s.0 + v.y * s.1
            return ((p.x - x) * (p.x - x) + (p.y - y) * (p.y - y)).squareRoot()
        }.max()!
        guard length > 1, width > 1 else { return nil }
    }
}
