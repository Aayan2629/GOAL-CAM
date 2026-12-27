import AVFoundation
import XCTest
@testable import GoalCam

@MainActor final class PipelineTests: XCTestCase {
    /// Two practice cameras connect over a real connection, film, and deliver clips that become a reel.
    func testGoalBecomesClipsAndReel() async throws {
        Settings.before = 6; Settings.after = 2
        defer { Settings.before = 30; Settings.after = 5 }
        let host = GameHost(practice: true)
        host.start()
        defer { host.close(); Library.delete(host.match);  }
        try await until(20, "cameras join") { host.ready == 2 && host.seats.allSatisfy(\.status.clockReady) }
        host.kickOff()
        try await Task.sleep(for: .seconds(14))
        host.addGoal(.a)
        try await until(20, "clip from behind the goal") { host.match.goals[0].clips.count == 1 }
        XCTAssertEqual(host.match.goals[0].clips[0].spot, 1)
        XCTAssertEqual(host.match.phase, .playing)
        try await Task.sleep(for: .seconds(3))
        host.addGoal(.b)
        host.addGoal(.b)
        host.removeGoal(.b)
        XCTAssertEqual(host.match.score(.b), 1)
        try await Task.sleep(for: .seconds(3))
        host.endGame()
        try await until(30, "every angle") { host.match.goals.allSatisfy { $0.clips.count == 2 } }

        for goal in host.match.goals {
            for clip in goal.clips {
                XCTAssertEqual(clip.duration, 8, accuracy: 0.2)
                XCTAssertEqual(goal.time - clip.start, 6, accuracy: 0.1)
                let asset = AVURLAsset(url: host.folder.appendingPathComponent(clip.file))
                let video = try await asset.loadTracks(withMediaType: .video)
                let audio = try await asset.loadTracks(withMediaType: .audio)
                XCTAssertEqual(video.count, 1); XCTAssertEqual(audio.count, 1)
            }
        }
        let reel = try await Reel.make(host.match)
        let length = try await AVURLAsset(url: reel).load(.duration).seconds
        XCTAssertEqual(length, 32, accuracy: 1)
    }

    func testAutomaticGoals() async throws {
        let host = GameHost(practice: true)
        defer { host.close(); Library.delete(host.match) }
        host.automaticGoals = true
        host.kickOff()
        try await Task.sleep(for: .milliseconds(100))
        let t = localNow()
        host.automatic(.init(side: .a, time: t, confidence: 1))
        host.automatic(.init(side: .a, time: t, confidence: 1))
        XCTAssertEqual(host.match.score(.a), 1, "the same goal counts once")
        host.undo(host.notice!)
        XCTAssertEqual(host.match.score(.a), 0)
        host.automaticGoals = false
        host.automatic(.init(side: .b, time: t, confidence: 1))
        XCTAssertEqual(host.match.score(.b), 0, "switched off")
        host.automaticGoals = true
    }

    func testScanMeasuresPitchAndCameras() throws {
        // A 30 by 16 pitch turned 30 degrees, with a camera behind the left goal.
        let a = Float.pi / 6
        func place(_ x: Float, _ y: Float, _ h: Float = 0) -> SIMD3<Float> { [x * cos(a) - y * sin(a) + 4, h - 1.4, x * sin(a) + y * cos(a) - 2] }
        let m = try XCTUnwrap(Scanner.map(corners: [place(0, 0), place(30, 0), place(30, 16), place(0, 16)], cameras: [place(-1, 8, 2.2)]))
        XCTAssertEqual(m.length, 30, accuracy: 0.01); XCTAssertEqual(m.width, 16, accuracy: 0.01)
        XCTAssertEqual(m.camera(1).x, -1, accuracy: 0.01); XCTAssertEqual(m.camera(1).y, 8, accuracy: 0.01)
        XCTAssertEqual(m.camera(1).height, 2.2, accuracy: 0.01)
    }

    func testClipDropsWhatCameBeforeABreak() {
        let run = Recorder.unbroken([.init(file: "3", start: 40, end: 50), .init(file: "1", start: 0, end: 10), .init(file: "2", start: 30, end: 40)])
        XCTAssertEqual(run.map(\.file), ["2", "3"])
    }

    func testCountIgnoresPeopleOffThePitch() {
        let f = PositionFrame(time: 0, people: [.init(id: 1, x: 5, y: 5), .init(id: 2, x: -1, y: 5), .init(id: 3, x: 5, y: 21)])
        XCTAssertEqual(f.count, 1)
    }

    private func until(_ seconds: Double, _ what: String, _ test: () -> Bool) async throws {
        let end = Date.now + seconds
        while !test() {
            if Date.now > end { XCTFail("Timed out waiting for \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
