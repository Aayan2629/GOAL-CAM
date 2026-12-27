import Foundation

/// Runs made-up shots through the goal code and counts right and wrong calls.
func testGoals() {
    let each = Int(value("--each") ?? "") ?? 20, fps = Double(value("--fps") ?? "") ?? 60
    let only = (value("--only") ?? "").split(separator: ",").compactMap { Shot(rawValue: String($0)) }, trace = args.contains("--trace")
    let jobs = Shot.allCases.filter { only.isEmpty || only.contains($0) }.flatMap { s in (value("--seed").flatMap { Int($0) }.map { [$0] } ?? Array((Int(value("--from") ?? "") ?? 0)..<(Int(value("--from") ?? "") ?? 0) + each)).map { (s, $0) } }
    var results = [(called: Bool, real: Bool, late: Double)?](repeating: nil, count: jobs.count)
    var why = [String](repeating: "", count: jobs.count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: jobs.count) { n in
        let (shot, seed) = jobs[n]
        guard let scene = try? Scene(shot, seed: seed + 1000 * Shot.allCases.firstIndex(of: shot)!) else { return }
        // The scene is drawn at the half size the phone code works in, so it looks at every pixel.
        let watcher = GoalWatcher(side: .a, camera: scene.camera, pitch: scene.pitch)
        if !watcher.seesGoal { print("goal not in view", shot, seed) }
        let sizes = watcher.ballSizes
        let finder = BallFinder(region: watcher.region(), step: 1, minDiameter: sizes.min, maxDiameter: sizes.max)
        var pixels = [UInt8](repeating: 0, count: scene.w * scene.h), dice = Dice(seed + 5)
        var event: GoalEvent?
        for i in 0..<Int(3.95 * fps) {
            let t = Double(i) / fps
            scene.frame(t, into: &pixels, &dice)
            let spots = pixels.withUnsafeBufferPointer { finder.find(luma: $0.baseAddress!, bytesPerRow: scene.w) }
            if args.contains("--why"), let c = scene.crossing, t > c - 0.3, t < c + 1.2 {
                let b = scene.ball(t)
                let near = spots.map { ($0, scene.camera.ball(at: $0.centre, diameterPixels: $0.diameter, realDiameter: 0.2)) }
                    .min { ($0.1 - b).length < ($1.1 - b).length }
                let seen = near.map { ($0.1 - b).length < 0.35 } ?? false
                lock.withLock { why[n] += seen ? (t < c ? "o" : b.x < 0 ? "i" : "u") : (t < c ? "." : b.x < 0 ? "-" : "_") }
            }
            if trace, t > 0.8 {
                let b = scene.ball(t)
                print(String(format: "%.3f ball %.2f %.2f %.2f |", t, b.x, b.y, b.z), spots.map { s in
                    let p = scene.camera.ball(at: s.centre, diameterPixels: s.diameter, realDiameter: 0.2)
                    return String(format: "(%.2f %.2f %.2f d%.0f)", p.x, p.y, p.z, s.diameter)
                }.joined(separator: " "))
            }
            if let e = watcher.update(spots, time: t) { event = event ?? e; if trace { print("GOAL", e) } }
        }
        lock.withLock { results[n] = (event != nil, scene.crossing != nil, event.map { $0.time - (scene.crossing ?? $0.time) } ?? 0) }
    }
    if args.contains("--why") { for (n, j) in jobs.enumerated() { print(j.0, j.1, results[n]?.called ?? false ? "caught" : "MISSED", String(format: "%.2f", results[n]?.late ?? 0), why[n]) } }
    var hits = 0, goals = 0, wrong = 0, misses = 0
    for shot in Shot.allCases where only.isEmpty || only.contains(shot) {
        // The physics decides what was a goal: a "saved" shot can still trickle in.
        let mine = zip(jobs, results).filter { $0.0.0 == shot }.compactMap { j, r in r.map { (seed: j.1, r: $0) } }
        let real = mine.filter(\.r.real), rest = mine.filter { !$0.r.real }
        let caught = real.filter(\.r.called).count, extra = rest.filter(\.r.called).count
        let bad = mine.filter { $0.r.called != $0.r.real }.map(\.seed)
        let lates = real.filter(\.r.called).map(\.r.late), worst = lates.max() ?? 0
        print("\(shot.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)) caught \(caught) of \(real.count) goals, \(extra) false in \(rest.count) non-goals, time off \(String(format: "%.2f to %.2f", lates.min() ?? 0, worst)) s, over half a second \(lates.filter { abs($0) > 0.5 }.count), wrong seeds \(bad)")
        hits += caught; goals += real.count; wrong += extra; misses += rest.count
    }
    print("Goals caught \(hits)/\(goals). False goals \(wrong)/\(misses).")
}

/// Made-up players seen by several imperfect cameras: does the count hold?
func testPeople() {
    for (label, cameras, hide) in [("2 cameras", [1, 2], 0.25), ("4 cameras", [1, 2, 3, 4], 0.25), ("1 camera", [1], 0.25),
                                   ("2 cameras, crowded", [1, 2], 0.45)] {
        var right = 0, near = 0, total = 0, off = 0.0, swaps = 0
        for seed in 1...10 {
            var d = Dice(seed * 77)
            for _ in 0..<5 { _ = d.next() }
            var men = (0..<10).map { _ in (d.roll(1, 39), d.roll(1, 19), 0.0, 0.0) }
            var hidden = [[Double]](repeating: [Double](repeating: -1, count: 10), count: 7)
            let bias = (0..<7).map { _ in (d.roll(-0.35, 0.35), d.roll(-0.35, 0.35)) }
            let merger = PeopleMerger()
            var latest: [Int: PositionFrame] = [:], owner: [Int: Int] = [:]
            for i in 0..<(60 * 24) {
                let t = Double(i) / 24
                for k in men.indices {
                    // Players run about, but give each other half a metre.
                    men[k].2 = max(-6, min(6, men[k].2 * 0.98 + d.roll(-1, 1))); men[k].3 = max(-6, min(6, men[k].3 * 0.98 + d.roll(-1, 1)))
                    if men[k].0 < 1 { men[k].2 = 2 }; if men[k].0 > 39 { men[k].2 = -2 }
                    if men[k].1 < 1 { men[k].3 = 2 }; if men[k].1 > 19 { men[k].3 = -2 }
                    for j in men.indices where j != k {
                        let dx = men[k].0 - men[j].0, dy = men[k].1 - men[j].1, r = hypot(dx, dy)
                        if r < 0.6, r > 0 { men[k].0 += dx / r * 0.1; men[k].1 += dy / r * 0.1 }
                    }
                    men[k].0 += men[k].2 / 24; men[k].1 += men[k].3 / 24
                }
                for (n, c) in cameras.enumerated() where i % 3 == n % 3 {
                    var seen: [PositionFrame.Person] = []
                    for k in men.indices {
                        if hidden[c][k] < t, d.roll(0, 1) < hide / 12 { hidden[c][k] = t + d.roll(0.2, 1.8) }
                        let far = c == 1 ? men[k].0 : c == 2 ? 40 - men[k].0 : abs(men[k].1 - (c == 3 ? 0 : 20))
                        if hidden[c][k] > t || d.roll(0, 1) < 0.08 + far * 0.004 { continue }
                        let s = 0.1 + far * 0.008
                        seen.append(.init(id: k, x: men[k].0 + bias[c].0 + d.roll(-s, s) * 2, y: men[k].1 + bias[c].1 + d.roll(-s, s), confidence: 0.8))
                    }
                    if d.roll(0, 1) < 0.02 { seen.append(.init(id: 99, x: d.roll(0, 40), y: d.roll(0, 20), confidence: 0.4)) }
                    latest[c] = PositionFrame(time: t, source: c, people: seen)
                    guard let m = merger.merge(Array(latest.values), at: t), t > 3 else { continue }
                    let real = men.filter { (0...40).contains($0.0) && (0...20).contains($0.1) }.count
                    total += 1
                    if m.count == real { right += 1 }
                    if abs(m.count - real) <= 1 { near += 1 }
                    for p in m.people {
                        let k = men.indices.min { hypot(men[$0].0 - p.x, men[$0].1 - p.y) < hypot(men[$1].0 - p.x, men[$1].1 - p.y) }!
                        off += hypot(men[k].0 - p.x, men[k].1 - p.y) / Double(m.people.count)
                        if let o = owner[p.id], o != k { swaps += 1 }
                        owner[p.id] = k
                    }
                }
            }
        }
        print("\(label): count exact \(100 * right / total)%, within one \(100 * near / total)%, average position error \(String(format: "%.2f", off / Double(total))) m, number changes \(swaps / 10) a minute")
    }
}

/// Does the camera maths find where a phone is from marks that are a few pixels out?
func testCamera() {
    var worst = 0.0, sum = 0.0, floor = 0.0, blind = 0.0, bad = 0
    for seed in 1...200 {
        var d = Dice(seed)
        for _ in 0..<5 { _ = d.next() }
        let back = d.roll(2.5, 4), up = d.roll(2.2, 3.5), side = d.roll(-1, 1)
        var marks = Scene.camera(back: back, up: up, tilt: d.roll(20, 27), fov: 69, w: 1920, h: 1080, side: side)
        for i in marks.indices { marks[i].pixel.x += d.roll(-5, 5); marks[i].pixel.y += d.roll(-5, 5) }
        guard let m = try? CameraModel.solve(marks: marks, pitch: PitchSpec(), width: 1920, height: 1080, fieldOfView: 69),
              let n = try? CameraModel.solve(marks: marks, pitch: PitchSpec(), width: 1920, height: 1080, fieldOfView: nil)
        else { bad += 1; continue }
        let e = (m.position - Vec3(-back, 10 + side, up)).length
        worst = max(worst, e); sum += e
        blind += (n.position - Vec3(-back, 10 + side, up)).length
        let truth = Scene.camera(back: back, up: up, tilt: 24, fov: 69, w: 1920, h: 1080, side: side)
        if let exact = try? CameraModel.solve(marks: truth, pitch: PitchSpec(), width: 1920, height: 1080, fieldOfView: 69),
           let px = exact.project(Vec3(20, 10, 0)), let g = exact.ground(px) { floor = max(floor, (g - Vec3(20, 10, 0)).length) }
    }
    print(String(format: "Camera place off by %.2f m on average, %.2f m at worst, %.2f m without the lens angle. %d of 200 failed. Round trip error %.5f m.", sum / 200, worst, blind / 200, bad, floor))
    let c = cos(0.4), s = sin(0.4)
    let corners = [(0.0, 0.0), (38.2, 0.1), (38.0, 19.4), (0.1, 19.1)].map { Vec2(5 + $0.0 * c + $0.1 * s, 2 + $0.0 * s - $0.1 * c) }
    print("Survey:", PitchSurvey(cornersInOrder: corners)!)
}

/// Writes one made-up shot as full-size grey video, with its setup file, to check the video reader end to end.
func writeSample() {
    guard let shot = (value("--only") ?? "placed").split(separator: ",").first.flatMap({ Shot(rawValue: String($0)) }),
          let folder = value("--to"), let scene = try? Scene(shot, seed: 1, w: 1920, h: 1080) else { return }
    let pitch = scene.pitch
    let places = pitch.goalFrame(.a) + [Vec3(20, 0, 0), Vec3(20, 20, 0)]
    let setup = VideoSetup(side: .a, fieldOfView: 104, points: places.compactMap { p in
        scene.camera.project(p).map { .init(u: $0.x / 1920, v: $0.y / 1080, x: p.x, y: p.y, z: p.z) }
    })
    try? JSONEncoder().encode(setup).write(to: URL(fileURLWithPath: folder + "/setup.json"))
    try? "\(scene.crossing ?? 0)\n".write(toFile: folder + "/goals.txt", atomically: true, encoding: .utf8)
    _ = FileManager.default.createFile(atPath: folder + "/video.gray", contents: nil)
    guard let out = FileHandle(forWritingAtPath: folder + "/video.gray") else { return }
    var pixels = [UInt8](repeating: 0, count: 1920 * 1080), dice = Dice(3)
    for i in 0..<180 { scene.frame(Double(i) / 60, into: &pixels, &dice); out.write(Data(pixels)) }
}

/// Reads "frame x y confidence" lines from another person detector and prints the followed count per frame.
func followDetections() {
    let follower = PeopleFollower(), fps = Double(value("--fps") ?? "") ?? 10
    var frames: [Int: [PeopleFollower.Seen]] = [:]
    while let line = readLine() {
        let p = line.split(separator: " ").compactMap { Double($0) }
        if p.count == 4 { frames[Int(p[0]), default: []].append(.init(x: p[1], y: p[2], confidence: p[3])) }
    }
    var ids = Set<Int>()
    for i in 0...(frames.keys.max() ?? 0) {
        let t = Double(i) / fps
        follower.update(frames[i] ?? [], camera: 1, time: t)
        let people = follower.people(at: t)
        ids.formUnion(people.map(\.id))
        print(i, frames[i]?.count ?? 0, people.count, people.map { String(format: "%d:%.2f:%.2f", $0.id, $0.x, $0.y) }.joined(separator: ","))
    }
    print("numbers used", ids.count)
}

/// Plays the same goal twice with a quiet spell between, on one watcher. It should call exactly two goals.
func testTwice() {
    let shots: [Shot] = [.placed, .bounceIn, .tapIn], each = Int(value("--each") ?? "") ?? 5
    var lines = [String](repeating: "", count: shots.count * each)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: lines.count) { n in
        let shot = shots[n % shots.count], seed = 700 + n
        guard let scene = try? Scene(shot, seed: seed) else { return }
        let watcher = GoalWatcher(side: .a, camera: scene.camera, pitch: scene.pitch), sizes = watcher.ballSizes
        let finder = BallFinder(region: watcher.region(), step: 1, minDiameter: sizes.min, maxDiameter: sizes.max)
        var pixels = [UInt8](repeating: 0, count: scene.w * scene.h), dice = Dice(seed), goals: [String] = []
        for i in 0..<(60 * 16) {
            let t = Double(i) / 60
            // Play to 3.9 s, hold the opening scene until 11 s, then play again.
            scene.frame(t < 3.9 ? t : max(0, t - 11), into: &pixels, &dice)
            let spots = pixels.withUnsafeBufferPointer { finder.find(luma: $0.baseAddress!, bytesPerRow: scene.w) }
            if let g = watcher.update(spots, time: t) { goals.append(String(format: "%.2f", g.time)) }
        }
        lock.withLock { lines[n] = "\(shot) \(seed): should be \(String(format: "%.2f, %.2f", scene.crossing ?? 0, 11 + (scene.crossing ?? 0))) and was \(goals.joined(separator: ", "))" }
    }
    lines.forEach { print($0) }
}
