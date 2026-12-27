#if canImport(Vision)
import CoreVideo
import Foundation
import Vision

/// Runs on one mounted camera phone. Everything stays on the phone: people come from Apple's built-in
/// Vision framework, and the ball and goals come from comparing pictures and measuring.
final class LiveMatchTracker: MatchTracker {
    /// Why tracking or goals aren't working, in words for the screen. Nil when all is well.
    var problem: String? { lock.withLock { issue } }
    /// True when this phone can call goals.
    var seesGoal: Bool { lock.withLock { goalReady } }
    /// People checks each second. Drops by itself when the phone gets hot.
    var peopleRate = 8.0

    private let spot: Int
    private let spec: PitchSpec
    private let points: [PitchPoint]
    private let fieldOfView: Double?

    private struct Setup {
        var turned: Bool, width: Int, height: Int
        var camera: CameraModel
        var ballFinder: BallFinder
        var ballMapper: BallMapper
        var goalFinder: BallFinder?
        var goalWatcher: GoalWatcher?
    }
    private var setup: Setup?
    private var failedFor: (turned: Bool, width: Int, height: Int)?
    private var lastBallLook = -Double.infinity
    private var lastPeopleLook = -Double.infinity
    private var ball: (seen: PositionFrame.Ball, time: Double)?

    // Shared with the people queue.
    private let lock = NSLock()
    private let peopleQueue = DispatchQueue(label: "goalcam.people", qos: .userInitiated)
    private let follower = PeopleFollower()
    private var peopleBusy = false
    private var boxes: [(min: Vec2, max: Vec2)] = []
    private var ready: (people: [PositionFrame.Person], time: Double)?
    private var issue: String?
    private var goalReady = false

    init(spot: Int, pitch: PitchMap, points: [PitchPoint], fieldOfView: Double? = nil) {
        self.spot = spot
        self.points = points
        self.fieldOfView = fieldOfView
        var s = PitchSpec()
        s.length = pitch.length
        s.width = pitch.width
        s.goalWidth = pitch.goalWidth
        spec = s
    }

    func process(_ picture: CVPixelBuffer, upsideDown: Bool, time: Double) -> TrackerOutput {
        guard prepare(picture, upsideDown), let setup else { return TrackerOutput() }
        var output = TrackerOutput()
        output.seesGoal = spot <= 2 ? setup.goalWatcher != nil : nil
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue

        CVPixelBufferLockBaseAddress(picture, .readOnly)
        if let base = CVPixelBufferGetBaseAddressOfPlane(picture, 0) {
            let luma = UnsafePointer(base.assumingMemoryBound(to: UInt8.self))
            let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
            if let finder = setup.goalFinder, let watcher = setup.goalWatcher {
                output.goal = watcher.update(finder.find(luma: luma, bytesPerRow: row), time: time)
            }
            if time - lastBallLook >= (hot ? 0.12 : 0.06) {
                lastBallLook = time
                let people = lock.withLock { boxes }
                let spots = setup.ballFinder.find(luma: luma, bytesPerRow: row)
                if let b = setup.ballMapper.update(spots, people: people, turned: upsideDown, time: time) { ball = (b, time) }
            }
        }
        CVPixelBufferUnlockBaseAddress(picture, .readOnly)

        if time - lastPeopleLook >= 1 / (hot ? min(4, peopleRate) : peopleRate),
           lock.withLock({ peopleBusy ? false : { peopleBusy = true; return true }() }) {
            lastPeopleLook = time
            peopleQueue.async { [self] in
                lookForPeople(picture, upsideDown, time, setup.camera)
                lock.withLock { peopleBusy = false }
            }
        }

        if let found = lock.withLock({ defer { ready = nil }; return ready }) {
            if let b = ball, time - b.time > 0.5 { ball = nil }
            output.positions = PositionFrame(time: found.time, source: spot, pitchLength: spec.length,
                                             pitchWidth: spec.width, people: found.people, ball: ball?.seen)
        }
        return output
    }

    // MARK: Setting up

    private func prepare(_ picture: CVPixelBuffer, _ turned: Bool) -> Bool {
        let w = CVPixelBufferGetWidth(picture), h = CVPixelBufferGetHeight(picture)
        if let s = setup, s.turned == turned, s.width == w, s.height == h { return true }
        if let f = failedFor, f == (turned, w, h) { return false }
        setup = nil
        failedFor = (turned, w, h)

        let format = CVPixelBufferGetPixelFormatType(picture)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else {
            say("This camera format can't be tracked.")
            return false
        }
        let marks = points.map { p in
            Mark(place: Vec3(p.x, p.y, p.z),
                 pixel: Vec2((turned ? 1 - p.u : p.u) * Double(w), (turned ? 1 - p.v : p.v) * Double(h)))
        }
        let camera: CameraModel
        do {
            camera = try CameraModel.solve(marks: marks, pitch: spec, width: Double(w), height: Double(h),
                                           fieldOfView: fieldOfView)
        } catch CalibrationError.tooFewPoints {
            say("Mark at least four points so this phone knows where it is.")
            return false
        } catch {
            say("Those marks don't fit together. Check each one is on the right spot.")
            return false
        }

        let whole = BallFinder.Region(x: 0, y: 0, width: w, height: h)
        var s = Setup(turned: turned, width: w, height: h, camera: camera,
                      ballFinder: BallFinder(region: whole, step: 2, minDiameter: 6, maxDiameter: Double(w) / 12),
                      ballMapper: BallMapper(camera: camera, pitch: spec))
        var note: String?
        if spot == 1 || spot == 2 {
            let watcher = GoalWatcher(side: spot == 1 ? .a : .b, camera: camera, pitch: spec)
            if watcher.seesGoal {
                let sizes = watcher.ballSizes
                s.goalFinder = BallFinder(region: watcher.region(), step: 2, minDiameter: sizes.min, maxDiameter: sizes.max)
                s.goalWatcher = watcher
            } else {
                note = "Move this phone further behind the goal so the whole goal is in the picture. Goals can't be counted automatically yet."
            }
        }
        if note == nil, camera.errorPixels > Double(w) * 0.015 {
            note = "The marks are a bit off. Check each one again for better positions."
        }
        lock.withLock { goalReady = s.goalWatcher != nil }
        say(note)
        setup = s
        failedFor = nil
        return true
    }

    private func say(_ text: String?) { lock.withLock { issue = text } }

    // MARK: People

    private func lookForPeople(_ picture: CVPixelBuffer, _ turned: Bool, _ time: Double, _ camera: CameraModel) {
        // Vision shrinks what it's given, so far players also get looked at in two overlapping halves.
        let areas = [CGRect(x: 0, y: 0, width: 1, height: 1),
                     CGRect(x: 0, y: 0, width: 0.55, height: 1), CGRect(x: 0.45, y: 0, width: 0.55, height: 1)]
        let requests = areas.map { area -> VNDetectHumanRectanglesRequest in
            let r = VNDetectHumanRectanglesRequest()
            r.upperBodyOnly = false
            r.regionOfInterest = area
            return r
        }
        do {
            try VNImageRequestHandler(cvPixelBuffer: picture, orientation: turned ? .down : .up).perform(requests)
        } catch {
            return
        }
        var found: [(box: CGRect, confidence: Double)] = []
        for (area, request) in zip(areas, requests) {
            for person in request.results ?? [] where person.confidence > 0.35 {
                let b = person.boundingBox
                // A body cut by the edge between halves is seen whole by one of the other looks.
                if area.width < 1, (area.minX > 0 && b.minX < 0.01) || (area.maxX < 1 && b.maxX > 0.99) { continue }
                found.append((CGRect(x: area.minX + b.minX * area.width, y: b.minY,
                                     width: b.width * area.width, height: b.height), Double(person.confidence)))
            }
        }
        let kept = Self.withoutRepeats(found)

        let w = camera.width, h = camera.height
        // Vision measures up from the bottom left of the upright picture. The camera model uses raw pixels.
        func pixel(_ x: CGFloat, _ y: CGFloat) -> Vec2 {
            let u = Double(x), v = 1 - Double(y)
            return Vec2((turned ? 1 - u : u) * w, (turned ? 1 - v : v) * h)
        }
        let seen = kept.compactMap { person -> PeopleFollower.Seen? in
            let b = person.box
            // Feet out of the picture: use the top of the head at about 1.7 m instead.
            let place = b.minY < 0.01 ? camera.ground(pixel(b.midX, b.maxY), z: 1.7)
                                      : camera.ground(pixel(b.midX, b.minY))
            guard let place, (-2...spec.length + 2).contains(place.x), (-2...spec.width + 2).contains(place.y)
            else { return nil }
            return .init(x: place.x, y: place.y, confidence: person.confidence)
        }
        follower.update(seen, camera: spot, time: time)
        let people = follower.people(at: time)
        let corners = kept.map { p -> (min: Vec2, max: Vec2) in
            let a = pixel(p.box.minX, p.box.minY), b = pixel(p.box.maxX, p.box.maxY)
            return (Vec2(min(a.x, b.x), min(a.y, b.y)), Vec2(max(a.x, b.x), max(a.y, b.y)))
        }
        lock.withLock {
            ready = (people, time)
            boxes = corners
        }
    }

    private static func withoutRepeats(_ found: [(box: CGRect, confidence: Double)]) -> [(box: CGRect, confidence: Double)] {
        var kept: [(box: CGRect, confidence: Double)] = []
        for f in found.sorted(by: { $0.confidence > $1.confidence }) {
            let repeated = kept.contains { k in
                let o = k.box.intersection(f.box)
                guard !o.isNull else { return false }
                let shared = o.width * o.height, a = k.box.width * k.box.height, b = f.box.width * f.box.height
                return shared / (a + b - shared) > 0.45 || shared / min(a, b) > 0.8
            }
            if !repeated { kept.append(f) }
        }
        return kept
    }
}
#endif
