import Foundation

/// How a filmed camera was set up. Marks use the app's PitchPoint fields.
struct VideoSetup: Codable {
    struct Point: Codable { var u: Double, v: Double, x: Double, y: Double, z: Double? }
    var side: Side
    var fieldOfView: Double?
    var length: Double?
    var width: Double?
    var points: [Point]
}

/// Reads grey 1920x1080 frames from ffmpeg and prints every goal it finds. With a list of real goal times,
/// it also says how many it caught, missed and made up.
func watchVideo() {
    guard let path = value("--setup"), let data = FileManager.default.contents(atPath: path) else {
        print("Needs --setup setup.json"); return
    }
    let w = 1920, h = 1080, fps = Double(value("--fps") ?? "") ?? 60
    var pitch = PitchSpec()
    let camera: CameraModel, side: Side
    do {
        let setup = try JSONDecoder().decode(VideoSetup.self, from: data)
        pitch.length = setup.length ?? 40
        pitch.width = setup.width ?? 20
        side = setup.side
        camera = try CameraModel.solve(
            marks: setup.points.map { Mark(place: Vec3($0.x, $0.y, $0.z ?? 0), pixel: Vec2($0.u * Double(w), $0.v * Double(h))) },
            pitch: pitch, width: Double(w), height: Double(h), fieldOfView: setup.fieldOfView)
    } catch { print("Setup problem: \(error)"); return }
    let p = camera.position
    print(String(format: "Camera at x %.1f, y %.1f, %.1f m up. Marks fit to %.1f pixels.", p.x, p.y, p.z, camera.errorPixels))
    let watcher = GoalWatcher(side: side, camera: camera, pitch: pitch), sizes = watcher.ballSizes
    if !watcher.seesGoal { print("Warning: this camera can't see the whole goal and the floor inside it.") }
    let finder = BallFinder(region: watcher.region(), step: 2, minDiameter: sizes.min, maxDiameter: sizes.max)

    var found: [Double] = [], n = 0, spent = 0.0
    while true {
        var frame = Data(capacity: w * h)
        while frame.count < w * h, let more = try? FileHandle.standardInput.read(upToCount: w * h - frame.count), !more.isEmpty { frame.append(more) }
        guard frame.count == w * h else { break }
        let t = Double(n) / fps, began = Date()
        let spots = frame.withUnsafeBytes { finder.find(luma: $0.bindMemory(to: UInt8.self).baseAddress!, bytesPerRow: w) }
        if let g = watcher.update(spots, time: t) {
            found.append(g.time)
            print(String(format: "Goal at %.1f s, confidence %.2f", g.time, g.confidence))
        }
        spent += Date().timeIntervalSince(began)
        n += 1
    }
    print(String(format: "%d frames, %.1f ms each.", n, spent / Double(max(n, 1)) * 1000))
    if let list = value("--goals").flatMap({ try? String(contentsOfFile: $0, encoding: .utf8) }) {
        let real = list.split(whereSeparator: \.isNewline).compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        // Written-down times are rough, so allow a few seconds either way.
        var left = found
        var missed: [Double] = []
        for r in real {
            if let i = left.indices.filter({ abs(left[$0] - r) < 5 }).min(by: { abs(left[$0] - r) < abs(left[$1] - r) }) { left.remove(at: i) } else { missed.append(r) }
        }
        print("Caught \(real.count - missed.count) of \(real.count). Missed at \(missed). False goals at \(left).")
    }
}
