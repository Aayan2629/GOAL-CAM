import Foundation
import CoreVideo

/// Where everyone is at one moment. See docs/position-format.md.
struct PositionFrame: Codable, Equatable {
    struct Person: Codable, Equatable, Identifiable {
        /// Stays the same while this person is being followed. It isn't an identity.
        var id: Int
        /// Metres from goal A's end, 0 to pitch length.
        var x: Double
        /// Metres from sideline 1, 0 to pitch width.
        var y: Double
        var confidence: Double = 1
        var team: String?
    }
    struct Ball: Codable, Equatable {
        var x: Double
        var y: Double
        var confidence: Double = 1
    }
    var version = 1
    /// Controller clock, seconds.
    var time: Double
    /// Camera spot 1 to 6, or 0 once the cameras' views are merged.
    var source: Int = 0
    var pitchLength = 40.0
    var pitchWidth = 20.0
    var people: [Person]
    /// Nil when the ball can't be seen.
    var ball: Ball?

    var count: Int {
        people.filter { (0...pitchLength).contains($0.x) && (0...pitchWidth).contains($0.y) }.count
    }
}

/// The pitch as measured by the scan, or the standard futsal size if nobody scanned.
struct PitchMap: Codable, Equatable {
    struct Camera: Codable, Equatable {
        var x: Double
        var y: Double
        /// Metres above the floor.
        var height: Double
    }
    var length = 40.0
    var width = 20.0
    var goalWidth = 3.0
    var goalHeight = 2.0
    var scanned = false
    /// Measured camera places, by spot.
    var cameras: [Int: Camera] = [:]

    /// Where a camera sits, measured or assumed.
    func camera(_ spot: Int) -> Camera {
        if let c = cameras[spot] { return c }
        switch spot {
        case 1: return .init(x: 0, y: width / 2, height: 2.5)
        case 2: return .init(x: length, y: width / 2, height: 2.5)
        case 3: return .init(x: length * 0.25, y: 0, height: 2.5)
        case 4: return .init(x: length * 0.75, y: width, height: 2.5)
        case 5: return .init(x: length * 0.75, y: 0, height: 2.5)
        default: return .init(x: length * 0.25, y: width, height: 2.5)
        }
    }

    struct Landmark { var name: String; var x: Double; var y: Double; var z = 0.0 }

    /// Points this camera should be able to see. Behind a goal it's the goal frame plus the halfway line;
    /// on a sideline it's four floor points, no three in a line.
    func landmarks(_ spot: Int) -> [Landmark] {
        let l = length, w = width, half = l / 2, post = goalWidth / 2, top = goalHeight
        /// `side` is which way the camera's left points across the pitch.
        func behind(_ x: Double, _ side: Double) -> [Landmark] {
            [.init(name: "Left post, at the floor", x: x, y: w / 2 + side * post),
             .init(name: "Left post, at the crossbar", x: x, y: w / 2 + side * post, z: top),
             .init(name: "Right post, at the crossbar", x: x, y: w / 2 - side * post, z: top),
             .init(name: "Right post, at the floor", x: x, y: w / 2 - side * post),
             .init(name: "Halfway line, left end", x: half, y: side < 0 ? 0 : w),
             .init(name: "Halfway line, right end", x: half, y: side < 0 ? w : 0)]
        }
        /// `end` is the nearer goal line and `far` the sideline opposite.
        func beside(_ end: Double, _ far: Double, _ goal: String) -> [Landmark] {
            [.init(name: "Far corner by the \(goal) goal", x: end, y: far),
             .init(name: "Near post of the \(goal) goal, at the floor", x: end, y: w / 2 + (far == 0 ? post : -post)),
             .init(name: "Centre spot", x: half, y: w / 2),
             .init(name: "Halfway line, far end", x: half, y: far)]
        }
        switch spot {
        case 1: return behind(0, -1)
        case 2: return behind(l, 1)
        case 3: return beside(0, w, "left")
        case 4: return beside(l, 0, "right")
        case 5: return beside(l, w, "right")
        default: return beside(0, 0, "left")
        }
    }
}

/// A goal seen by tracking.
struct GoalEvent: Codable, Equatable {
    /// The goal the ball went into: A is the left end.
    var side: Side
    /// Seconds on the clock the tracker was given.
    var time: Double
    var confidence: Double
}

/// One point matched between the camera picture and the pitch.
struct PitchPoint: Codable, Equatable {
    /// 0 to 1 across the upright picture, from its top left.
    var u: Double
    var v: Double
    /// Metres on the pitch.
    var x: Double
    var y: Double
    /// Metres above the floor.
    var z = 0.0
}

struct TrackerOutput {
    var positions: PositionFrame?
    var goal: GoalEvent?
    /// False when a camera behind a goal can't see enough of it to spot goals.
    var seesGoal: Bool?
}

/// Runs on each camera phone. Called one frame at a time on a background queue;
/// frames that arrive while it is busy are skipped.
protocol MatchTracker: AnyObject {
    /// Why tracking isn't working, in words for the screen.
    var problem: String? { get }
    /// `upsideDown` means the picture must be turned 180 degrees to be upright.
    func process(_ picture: CVPixelBuffer, upsideDown: Bool, time: Double) -> TrackerOutput
}

/// Turns the newest frame from each camera into one picture. The tracking work supplies the real one.
protocol PositionMerging {
    func merge(_ latest: [PositionFrame], at time: Double) -> PositionFrame?
}

/// Stand-in: trusts whichever camera sees the most people, so nobody is counted twice.
struct BestViewMerger: PositionMerging {
    func merge(_ latest: [PositionFrame], at time: Double) -> PositionFrame? {
        guard var best = latest.max(by: { $0.count < $1.count }) else { return nil }
        best.ball = latest.compactMap(\.ball).max { $0.confidence < $1.confidence }
        best.source = 0
        best.time = time
        return best
    }
}

@MainActor final class PositionStore: ObservableObject {
    @Published private(set) var frame: PositionFrame?
    @Published var showsSample = false { didSet { showsSample ? startSample() : stopSample() } }
    var merger: PositionMerging = BestViewMerger()
    private var latest: [Int: PositionFrame] = [:]
    private var timer: Timer?

    func receive(_ new: PositionFrame) {
        guard !showsSample, new.version == 1 else { return }
        latest[new.source] = new
        refresh()
    }

    /// Drops anything older than a second, so a lost camera doesn't leave people frozen on the pitch.
    func refresh() {
        guard !showsSample else { return }
        let now = localNow()
        latest = latest.filter { abs(now - $0.value.time) < 1 }
        frame = merger.merge(Array(latest.values), at: now)
    }

    private func startSample() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.frame = SamplePositions.frame(at: localNow()) }
        }
    }
    private func stopSample() { timer?.invalidate(); timer = nil; frame = nil }
}

/// Ten made-up players and a ball.
enum SamplePositions {
    static func frame(at t: Double) -> PositionFrame {
        let homes: [(Double, Double)] = [(2, 10), (11, 5), (11, 15), (18, 7), (17, 13),
                                         (38, 10), (29, 5), (29, 15), (22, 13), (23, 6)]
        let sway = sin(t * 0.25) * 6
        let people = homes.enumerated().map { i, h -> PositionFrame.Person in
            let k = Double(i), keeper = i == 0 || i == 5
            return .init(id: i + 1,
                         x: min(39.5, max(0.5, h.0 + (keeper ? 0 : sway) + sin(t * 0.6 + k * 1.7) * (keeper ? 0.6 : 2.5))),
                         y: min(19.5, max(0.5, h.1 + cos(t * 0.5 + k * 2.3) * (keeper ? 1.4 : 2.4))),
                         team: i < 5 ? "A" : "B")
        }
        return .init(time: t, people: people,
                     ball: .init(x: 20 + sin(t * 0.45) * 16, y: 10 + sin(t * 0.8) * 7))
    }
}
