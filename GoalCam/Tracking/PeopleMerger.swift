import Foundation

/// Follows separate people through a stream of positions, from one camera or several.
/// Each person is a moving dot with a number. Nothing here knows who they are.
final class PeopleFollower {
    struct Seen {
        var x: Double; var y: Double; var confidence: Double
        /// Typical error of this position in metres. Far-away people are harder to place.
        var error = 0.3
    }

    private struct Track {
        var id: Int
        var x: Double, y: Double
        var vx = 0.0, vy = 0.0
        /// How unsure the position and speed are: variances of each, and how they go together.
        var p = 0.1, pv = 0.0, v = 4.0
        var confidence: Double
        var time: Double
        var lastSeen: Double
        var born: Double
        var hits = 1
        var confirmed = false
        /// When each camera last saw this person.
        var cameras: [Int: Double]
    }

    private var tracks: [Track] = []
    private var nextID = 1

    /// Furthest one person can be from where they were expected, in metres.
    var reach = 1.4
    /// How long somebody stays on the map while hidden, in seconds.
    var memory = 1.5

    func update(_ seen: [Seen], camera: Int, time: Double) {
        let guesses = tracks.map { moved($0, to: time) }
        var cost = [[Double]](repeating: [Double](repeating: 0, count: tracks.count), count: seen.count)
        for (i, s) in seen.enumerated() {
            for (j, g) in guesses.enumerated() {
                let d = ((s.x - g.x) * (s.x - g.x) + (s.y - g.y) * (s.y - g.y)).squareRoot()
                // Prefer people already established over ones that have just appeared.
                let limit = reach + min(1.2, s.error + g.p.squareRoot())
                cost[i][j] = d < limit ? d + (tracks[j].confirmed ? 0 : 0.5) : Self.never
            }
        }
        let match = assign(cost, columns: tracks.count)
        for (i, s) in seen.enumerated() {
            guard let j = match[i], cost[i][j] < Self.never else {
                tracks.append(Track(id: nextID, x: s.x, y: s.y, confidence: s.confidence, time: time,
                                    lastSeen: time, born: time, cameras: [camera: time]))
                tracks[tracks.count - 1].p = s.error * s.error
                nextID += 1
                continue
            }
            var t = moved(tracks[j], to: time)
            // A Kalman filter: trust the new position more when it's precise or the old one is stale.
            let r = s.error * s.error, sum = t.p + r, k = t.p / sum, kv = t.pv / sum
            let ex = s.x - t.x, ey = s.y - t.y
            t.x += ex * k; t.y += ey * k
            t.vx = limit(t.vx + ex * kv); t.vy = limit(t.vy + ey * kv)
            t.v -= kv * t.pv; t.pv *= 1 - k; t.p *= 1 - k
            t.lastSeen = t.time
            t.confidence += (s.confidence - t.confidence) * 0.3
            t.hits += 1
            t.cameras[camera] = time
            if t.hits >= 4, time - t.born > 0.25 { t.confirmed = true }
            tracks[j] = t
        }
        tracks.removeAll { time - $0.lastSeen > ($0.confirmed ? memory : 0.5) }
        joinDoubles(time)
    }

    func people(at time: Double) -> [PositionFrame.Person] {
        tracks.filter(\.confirmed).map { t in
            let g = moved(t, to: time)
            let fade = max(0.2, 1 - max(0, time - t.lastSeen) / memory * 0.8)
            return .init(id: t.id, x: g.x, y: g.y, confidence: t.confidence * fade)
        }.sorted { $0.id < $1.id }
    }

    private static let never = 1e6
    private func limit(_ v: Double) -> Double { min(9, max(-9, v)) }

    private func moved(_ track: Track, to time: Double) -> Track {
        var t = track
        let dt = time - t.time
        guard dt > 0 else { return t }
        // Somebody hidden is assumed to slow down, so they don't slide off the pitch.
        let keep = exp(-dt / 1.2), travel = 1.2 * (1 - keep)
        t.x += t.vx * travel; t.y += t.vy * travel
        t.vx *= keep; t.vy *= keep
        let push = 9.0 * dt    // Players speed up and turn at about 3 m/s each second.
        t.p += 2 * travel * t.pv + travel * travel * t.v + push * dt * dt / 3
        t.pv = (t.pv + travel * t.v) * keep + push * dt / 2
        t.v = t.v * keep * keep + push
        t.time = time
        return t
    }

    /// The same person can start as two dots when two cameras disagree. If no camera has seen both at once
    /// and they stay together, keep the older one.
    private func joinDoubles(_ time: Double) {
        var gone = Set<Int>()
        for i in tracks.indices where !gone.contains(i) {
            for j in tracks.indices where j != i && !gone.contains(j) && !gone.contains(i) {
                let a = tracks[i], b = tracks[j]
                guard a.id < b.id, time - b.born > 0.3 else { continue }
                let d = ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
                let together = a.cameras.contains { c in b.cameras[c.key].map { abs($0 - c.value) < 0.05 } ?? false }
                if d < 1.3, !together {
                    gone.insert(j)
                    tracks[i].cameras.merge(b.cameras) { max($0, $1) }
                    tracks[i].hits += b.hits
                    tracks[i].confirmed = a.confirmed || b.confirmed
                    tracks[i].lastSeen = max(a.lastSeen, b.lastSeen)
                }
            }
        }
        tracks = tracks.enumerated().filter { !gone.contains($0.offset) }.map(\.element)
    }

    /// Pairs rows with columns at the lowest total cost (Hungarian method).
    private func assign(_ cost: [[Double]], columns m: Int) -> [Int?] {
        let n = cost.count
        guard n > 0, m > 0 else { return .init(repeating: nil, count: n) }
        let size = max(n, m)
        func c(_ i: Int, _ j: Int) -> Double { i < n && j < m ? cost[i][j] : Self.never }
        var u = [Double](repeating: 0, count: size + 1), v = u
        var row = [Int](repeating: 0, count: size + 1), way = row
        for i in 1...size {
            row[0] = i
            var j0 = 0
            var least = [Double](repeating: .infinity, count: size + 1)
            var used = [Bool](repeating: false, count: size + 1)
            repeat {
                used[j0] = true
                let i0 = row[j0]
                var delta = Double.infinity, j1 = 0
                for j in 1...size where !used[j] {
                    let cur = c(i0 - 1, j - 1) - u[i0] - v[j]
                    if cur < least[j] { least[j] = cur; way[j] = j0 }
                    if least[j] < delta { delta = least[j]; j1 = j }
                }
                for j in 0...size {
                    if used[j] { u[row[j]] += delta; v[j] -= delta } else { least[j] -= delta }
                }
                j0 = j1
            } while row[j0] != 0
            repeat { let j1 = way[j0]; row[j0] = row[j1]; j0 = j1 } while j0 != 0
        }
        var out = [Int?](repeating: nil, count: n)
        for j in 1...size where row[j] >= 1 && row[j] <= n && j <= m { out[row[j] - 1] = j - 1 }
        return out
    }
}

/// Joins every camera's view into one map, so somebody seen by three phones is counted once.
final class PeopleMerger: PositionMerging {
    private let follower = PeopleFollower()
    private var used: [Int: Double] = [:]
    private var ball: (seen: PositionFrame.Ball, time: Double)?

    /// Roughly where each numbered camera stands, only to judge how far away it is.
    private static func place(_ f: PositionFrame) -> (x: Double, y: Double) {
        let l = f.pitchLength, w = f.pitchWidth
        switch f.source {
        case 1: return (0, w / 2)
        case 2: return (l, w / 2)
        case 3: return (l / 4, 0)
        case 4: return (l * 0.75, w)
        case 5: return (l * 0.75, 0)
        default: return (l / 4, w)
        }
    }

    func merge(_ latest: [PositionFrame], at time: Double) -> PositionFrame? {
        guard let shape = latest.first else { return nil }
        let fresh = latest.filter { $0.time > used[$0.source] ?? -.infinity }.sorted { $0.time < $1.time }
        for f in fresh {
            used[f.source] = f.time
            // A metre outside the lines is still followed, so stepping over a line doesn't restart anyone.
            let near = f.people.filter {
                (-1...f.pitchLength + 1).contains($0.x) && (-1...f.pitchWidth + 1).contains($0.y)
            }
            let camera = Self.place(f)
            follower.update(near.map {
                let far = ((camera.x - $0.x) * (camera.x - $0.x) + (camera.y - $0.y) * (camera.y - $0.y)).squareRoot()
                return .init(x: $0.x, y: $0.y, confidence: $0.confidence, error: 0.2 + 0.018 * far)
            },
                            camera: f.source, time: f.time)
            if let b = f.ball, ball.map({ f.time - $0.time > 0.3 || b.confidence >= $0.seen.confidence }) ?? true {
                ball = (b, f.time)
            }
        }
        if let b = ball, time - b.time > 0.7 { ball = nil }
        return PositionFrame(time: time, source: 0, pitchLength: shape.pitchLength, pitchWidth: shape.pitchWidth,
                             people: follower.people(at: time), ball: ball?.seen)
    }
}
