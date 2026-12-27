import Foundation
import CoreMedia

/// Seconds on this phone's steady clock. Camera frames are stamped with the same clock.
func localNow() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

enum Side: String, Codable { case a = "A", b = "B" }

struct Clip: Codable, Identifiable, Hashable {
    var id: String { phoneID }
    var phoneID: String
    var spot: Int
    var file: String
    /// Controller clock time of the first frame.
    var start: Double
    var duration: Double
}

struct Goal: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var side: Side
    /// Controller clock time.
    var time: Double
    var clips: [Clip] = []
    /// Phone id to the reason that phone has no clip.
    var failures: [String: String] = [:]
    var wantsAllAngles = false
    /// Spotted by tracking rather than tapped.
    var automatic = false

    var mainSpot: Int { side == .a ? 1 : 2 }
    var orderedClips: [Clip] {
        clips.sorted { ($0.spot == mainSpot ? 0 : $0.spot) < ($1.spot == mainSpot ? 0 : $1.spot) }
    }
}

enum Phase: String, Codable { case waiting, playing, finished }

struct Match: Codable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var created = Date()
    var phase = Phase.waiting
    /// Controller clock times.
    var startedAt: Double?
    var finishedAt: Double?
    var goals: [Goal] = []
    var pitch = PitchMap()

    func score(_ side: Side) -> Int { goals.filter { $0.side == side }.count }
}

struct PhoneInfo: Codable {
    var id: String
    var name: String
}

struct CameraStatus: Codable, Equatable {
    var battery: Double = -1
    var freeBytes: Int64 = 0
    var hot = false
    var recording = false
    var clockReady = false
    var problem: String?
    var seesGoal: Bool?
}

/// Everything the phones say to each other. Clips travel separately, as files.
enum Message: Codable {
    case hello(PhoneInfo)
    /// Sent on joining and whenever something changes, so a phone that dropped out catches up.
    case state(matchID: String, name: String, phase: Phase, spot: Int, pitch: PitchMap, tracking: Bool)
    case ping(sent: Double)
    case pong(sent: Double, controller: Double)
    case status(CameraStatus)
    /// Times are on the controller clock.
    case wantClip(goalID: String, from: Double, to: Double)
    case noClip(goalID: String, reason: String)
    case positions(PositionFrame)
    case goal(GoalEvent)
    case removed
}

struct FileHeader: Codable {
    var matchID: String
    var goalID: String
    var start: Double
    var duration: Double
    var bytes: Int64
}

enum Settings {
    static var before = 30.0
    static var after = 5.0
    static let service = "_goalcam._tcp"
    static let maxCameras = 6
}

enum Files {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static func folder(_ path: String) -> URL {
        let url = documents.appendingPathComponent(path, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static func match(_ id: String) -> URL { folder("Matches/\(safe(id))") }
    static func recording(_ id: String) -> URL { folder("Recordings/\(safe(id))") }
    /// Ids arrive from other phones, so never let one act as a path.
    static func safe(_ id: String) -> String { id.filter { $0.isLetter || $0.isNumber || $0 == "-" } }
    static var freeBytes: Int64 {
        (try? documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage) ?? 0
    }
    static func size(_ url: URL) -> Int64 {
        let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
        return (all?.allObjects as? [URL] ?? []).reduce(0) {
            $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
}
