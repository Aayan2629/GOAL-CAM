import CoreMedia
import XCTest
@testable import GoalCam

/// Drawn shots, passed through the app as real camera pictures.
final class TrackingTests: XCTestCase {
    func testShotsUprightAndUpsideDown() throws {
        var slowest = 0.0, total = 0.0, frames = 0, hard = 0, hardCaught = 0
        for turned in [false, true] {
            for (shot, seed) in [(Shot.hard, 1), (.hard, 2), (.hard, 3), (.hard, 4), (.hard, 5), (.hard, 6), (.placed, 2), (.tapIn, 3), (.wide, 4), (.over, 5), (.saved, 6), (.noBall, 7)] {
                let scene = try GoalCam_Scene(shot, seed: seed)
                let tracker = LiveMatchTracker(spot: 1, pitch: PitchMap(), points: points(scene), fieldOfView: 104)
                var goals: [GoalEvent] = [], luma = [UInt8](repeating: 0, count: scene.w * scene.h), dice = Dice(seed + 5)
                for i in 0..<237 {
                    let t = Double(i) / 60
                    scene.frame(t, into: &luma, &dice)
                    let picture = picture(luma, scene.w, scene.h, turned)
                    let from = localNow()
                    let out = tracker.process(picture, upsideDown: turned, time: t)
                    let took = localNow() - from
                    if i > 5 { slowest = max(slowest, took); total += took; frames += 1 }
                    if i == 0 { XCTAssertNil(tracker.problem); XCTAssertEqual(out.seesGoal, true) }
                    if let g = out.goal { goals.append(g) }
                }
                let name = "\(shot) \(turned ? "upside down" : "upright")"
                if shot == .hard {
                    // Some hard shots are missed. They must never count twice.
                    XCTAssertLessThanOrEqual(goals.count, 1, name)
                    hard += 1; hardCaught += goals.count
                } else {
                    XCTAssertEqual(goals.count, scene.crossing == nil ? 0 : 1, name)
                }
                if let g = goals.first, let c = scene.crossing { XCTAssertEqual(g.time, c, accuracy: 1, name); XCTAssertEqual(g.side, .a) }
            }
        }
        print("HARD caught \(hardCaught) of \(hard)")
        XCTAssertGreaterThanOrEqual(hardCaught * 2, hard)
        print("SPEED average \(Int(total / Double(frames) * 1e6)) us, slowest \(Int(slowest * 1e6)) us a frame")
    }

    func testAsksForMarks() {
        let t = LiveMatchTracker(spot: 1, pitch: PitchMap(), points: [], fieldOfView: 104)
        _ = t.process(picture([UInt8](repeating: 90, count: 960 * 540), 960, 540, false), upsideDown: false, time: 0)
        XCTAssertNotNil(t.problem)
    }

    /// The marking screen and the tracker must agree on which side is which.
    func testLandmarksMatchTheCamera() throws {
        for spot in 1...2 {
            let marks = PitchMap().landmarks(spot)
            let eye = Vec3(spot == 1 ? -3 : 43, 10, 2.7), look = spot == 1 ? 1.0 : -1.0, f = 960 / tan(52 * Double.pi / 180), tilt = 30 * Double.pi / 180
            let points = marks.map { m -> PitchPoint in
                let ahead = (m.x - eye.x) * look, right = (m.y - eye.y) * look, down = eye.z - m.z
                let depth = ahead * cos(tilt) + down * sin(tilt), v = down * cos(tilt) - ahead * sin(tilt)
                return .init(u: (960 + f * right / depth) / 1920, v: (540 + f * v / depth) / 1080, x: m.x, y: m.y, z: m.z)
            }
            XCTAssertLessThan(points[0].u, points[3].u, "left post is on the left")
            XCTAssertLessThan(points[4].u, points[5].u, "left end is on the left")
            let t = LiveMatchTracker(spot: spot, pitch: PitchMap(), points: points, fieldOfView: 104)
            let out = t.process(picture([UInt8](repeating: 90, count: 960 * 540), 960, 540, false), upsideDown: false, time: 0)
            XCTAssertNil(t.problem, "spot \(spot)")
            XCTAssertEqual(out.seesGoal, true, "spot \(spot)")
        }
    }

    private func points(_ s: GoalCam_Scene) -> [PitchPoint] {
        (s.pitch.goalFrame(.a) + [Vec3(20, 0, 0), Vec3(20, 20, 0)]).compactMap { q in
            s.camera.project(q).map { .init(u: $0.x / Double(s.w), v: $0.y / Double(s.h), x: q.x, y: q.y, z: q.z) }
        }
    }

    /// Doubles the drawing to 1080p in the camera's own format.
    private func picture(_ luma: [UInt8], _ w: Int, _ h: Int, _ turned: Bool) -> CVPixelBuffer {
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, w * 2, h * 2, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &out)
        let b = out!
        CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
        let y = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        luma.withUnsafeBufferPointer { from in
            for j in 0..<h * 2 { for i in 0..<w * 2 {
                let n = (j / 2) * w + i / 2
                y[j * row + i] = from[turned ? w * h - 1 - n : n]
            } }
        }
        memset(CVPixelBufferGetBaseAddressOfPlane(b, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(b, 1) * h)
        return b
    }
}
