import AVFoundation
import Network
import UIKit

/// A camera phone: finds the main phone, films when told to, and sends clips when asked.
@MainActor final class CameraNode: ObservableObject {
    enum Connection: Equatable { case searching, connecting, connected }
    struct Found: Identifiable, Equatable {
        let id: String
        let name: String
        let endpoint: NWEndpoint
    }

    @Published private(set) var connection = Connection.searching
    @Published private(set) var found: [Found] = []
    @Published private(set) var gameName = ""
    @Published private(set) var phase = Phase.waiting
    @Published private(set) var spot = 0
    @Published private(set) var pitch = PitchMap()
    @Published private(set) var filming = false
    @Published private(set) var problem: String?
    @Published private(set) var sending = 0
    @Published var points: [PitchPoint] = [] { didSet { resetTracker() } }

    let source: FrameSource
    var camera: CameraSource? { source as? CameraSource }
    private let recorder: Recorder
    private let me: PhoneInfo
    private let practicePort: NWEndpoint.Port?
    private var browser: NWBrowser?
    private var link: Link?
    private var lastHeard = 0.0
    private var chosen: String?
    private var matchID: String?
    /// Practice cameras share one phone, so each needs its own folder.
    private var recordingID: String? { matchID.map { practicePort == nil ? $0 : "\($0)-\(me.id)" } }
    private var timer: Timer?
    /// Controller time minus this phone's time, from the quickest recent round trip.
    private var samples: [(trip: Double, offset: Double)] = []
    private var offset: Double? { samples.min { $0.trip < $1.trip }?.offset }
    private var trackerBox = TrackerBox()
    private var trackingOn = false
    @Published private(set) var seesGoal: Bool?
    /// Why tracking isn't working, from the tracker.
    @Published private(set) var trackingNote: String?
    @Published private(set) var wide = false
    private var tracker: MatchTracker?

    init(source: FrameSource, name: String, id: String, practicePort: NWEndpoint.Port? = nil, pieceLength: Double = 10) {
        self.source = source
        self.practicePort = practicePort
        me = PhoneInfo(id: id, name: name)
        recorder = Recorder(queue: source.queue, pieceLength: pieceLength)
        let recorder = recorder, box = trackerBox
        source.onVideo = { recorder.video($0); box.offer($0) }
        source.onAudio = { recorder.audio($0) }
        source.onProblem = { [weak self] p in Task { @MainActor in self?.problem = p } }
        recorder.onProblem = { [weak self] p in Task { @MainActor in self?.problem = p; self?.filming = false } }
        box.onOutput = { [weak self] out in Task { @MainActor in self?.report(out) } }
    }

    func start() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        source.start()
        search()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func leave() {
        timer?.invalidate(); timer = nil
        browser?.cancel(); browser = nil
        link?.onClose = nil; link?.close(); link = nil
        stopFilming()
        trackerBox.set(nil)
        source.stop()
    }

    /// iOS drops the search while the app is away.
    func wake() { if link == nil { search() } }

    // MARK: Finding the main phone

    private func search() {
        browser?.cancel()
        connection = .searching
        if let practicePort { return join(.hostPort(host: "127.0.0.1", port: practicePort)) }
        let p = NWParameters()
        p.includePeerToPeer = true
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Settings.service, domain: nil), using: p)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { r -> Found? in
                guard case .service(let name, _, _, _) = r.endpoint else { return nil }
                var id = name
                if case .bonjour(let txt) = r.metadata, let match = txt["id"] { id = match }
                return Found(id: id, name: name, endpoint: r.endpoint)
            }
            Task { @MainActor in self?.update(found) }
        }
        b.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .waiting:
                    self?.problem = "Turn Wi-Fi on, and allow Local Network for GOAL-CAM in Settings. You don't need to join a network."
                case .ready: self?.problem = nil
                case .failed:
                    try? await Task.sleep(for: .seconds(1))
                    if self?.link == nil, self?.timer != nil { self?.search() }
                default: break
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    private func update(_ new: [Found]) {
        found = new.sorted { $0.name < $1.name }
        guard link == nil else { return }
        if let chosen, let game = found.first(where: { $0.id == chosen }) { return join(game.endpoint) }
        guard chosen == nil, found.count == 1 else { return }
        // Give a second nearby game a moment to show up before picking for them.
        Task {
            try? await Task.sleep(for: .seconds(1))
            if link == nil, chosen == nil, found.count == 1 { choose(found[0]) }
        }
    }

    func choose(_ game: Found) { chosen = game.id; if link == nil { join(game.endpoint) } }

    private func join(_ endpoint: NWEndpoint) {
        connection = .connecting
        lastHeard = localNow()
        samples = []
        let l = Link(NWConnection(to: endpoint, using: Link.parameters()))
        link = l
        l.onReady = { [weak self, weak l] in
            guard let self, let l, self.link === l else { return }
            l.send(.hello(self.me))
            for _ in 0..<5 { l.send(.ping(sent: localNow())) }
        }
        l.onMessage = { [weak self] m in self?.handle(m) }
        l.onClose = { [weak self, weak l] in
            guard let self, self.link === l else { return }
            self.link = nil
            self.sending = 0
            self.connection = .searching
            Task {
                try? await Task.sleep(for: .seconds(1))
                if self.link == nil, self.timer != nil { self.search() }
            }
        }
        l.start()
    }

    private func handle(_ message: Message) {
        lastHeard = localNow()
        switch message {
        case .pong(let sent, let controller):
            let now = localNow()
            samples.append((now - sent, controller - (sent + now) / 2))
            if samples.count > 30 { samples.removeFirst() }
        case .state(let id, let name, let phase, let spot, let pitch, let tracking):
            connection = .connected
            gameName = name
            let moved = spot != self.spot || pitch != self.pitch || tracking != trackingOn
            let newSpot = spot != self.spot
            if newSpot, self.spot != 0 { points = [] }
            self.spot = spot; self.pitch = pitch; trackingOn = tracking
            if filming, matchID != id { stopFilming() }
            matchID = id
            self.phase = phase
            if phase == .playing, !filming { startFilming() }
            if phase != .playing, filming { stopFilming() }
            // The normal lens is too narrow to see the ball land in the net.
            if newSpot, !filming { use(wide: spot <= 2) }
            if moved { resetTracker() }
        case .wantClip(let goal, let from, let to): sendClip(goal, from, to)
        case .removed:
            chosen = "none"
            link?.close()
            stopFilming()
        default: break
        }
    }

    private func tick() {
        if trackingNote != tracker?.problem { trackingNote = tracker?.problem }
        if let link {
            link.send(.ping(sent: localNow()))
            link.send(.status(status()))
            if localNow() - lastHeard > 10 { link.close() }
        }
    }

    private func status() -> CameraStatus {
        let heat = ProcessInfo.processInfo.thermalState
        return CameraStatus(battery: Double(UIDevice.current.batteryLevel), freeBytes: Files.freeBytes,
                            hot: heat == .serious || heat == .critical, recording: filming,
                            clockReady: offset != nil, problem: problem, seesGoal: seesGoal)
    }

    // MARK: Filming

    private func startFilming() {
        guard let recordingID else { return }
        // The phone may have been turned over since tracking was set up.
        trackerBox.set(tracker, upsideDown: source.rotation == 180)
        recorder.start(matchID: recordingID, rotation: source.rotation)
        source.hold(true)
        filming = true
    }
    private func stopFilming() { recorder.stop(); source.hold(false); filming = false }

    private func sendClip(_ goalID: String, _ from: Double, _ to: Double) {
        guard let offset, let matchID, let recordingID, let link else { return }
        sending += 1
        Task {
            defer { if self.link === link { sending = max(0, sending - 1) } }
            do {
                let clip = try await recorder.clip(matchID: recordingID, from: from - offset, to: to - offset)
                let bytes = Files.size(ofFile: clip.url)
                link.send(file: clip.url, header: .init(matchID: matchID, goalID: goalID, start: clip.start + offset, duration: clip.duration, bytes: bytes))
            } catch {
                link.send(.noClip(goalID: goalID, reason: error.localizedDescription))
            }
        }
    }

    // MARK: Tracking

    func use(wide: Bool) {
        guard let camera, CameraSource.hasWide, wide != self.wide, !filming else { return }
        self.wide = wide
        points = []
        camera.use(wide: wide) { [weak self] in Task { @MainActor in self?.resetTracker() } }
    }

    private func resetTracker() {
        tracker = trackingOn && spot > 0 ? Tracking.make(spot: spot, pitch: pitch, points: points, fieldOfView: source.fieldOfView) : nil
        seesGoal = nil
        trackingNote = nil
        trackerBox.set(tracker, upsideDown: source.rotation == 180)
    }

    private func report(_ out: TrackerOutput) {
        if let s = out.seesGoal, s != seesGoal { seesGoal = s }
        guard let offset, let link, connection == .connected else { return }
        if var p = out.positions { p.time += offset; p.source = spot; link.send(.positions(p)) }
        if var g = out.goal, phase == .playing { g.time += offset; link.send(.goal(g)) }
    }
}

extension Files {
    static func size(ofFile url: URL) -> Int64 { Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
}

/// Feeds the tracker every picture, skipping any that arrive while it's busy. A shot covers the last metres in a tenth of a second.
final class TrackerBox {
    var onOutput: ((TrackerOutput) -> Void)?
    private let queue = DispatchQueue(label: "goalcam.tracking", qos: .userInitiated)
    private let lock = NSLock()
    private var tracker: MatchTracker?
    private var upsideDown = false
    private var busy = false

    func set(_ new: MatchTracker?, upsideDown: Bool = false) {
        lock.withLock { tracker = new; self.upsideDown = upsideDown }
    }

    func offer(_ buffer: CMSampleBuffer) {
        let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
        guard let picture = CMSampleBufferGetImageBuffer(buffer) else { return }
        let (work, turned): (MatchTracker?, Bool) = lock.withLock {
            guard let tracker, !busy else { return (nil, false) }
            busy = true
            return (tracker, upsideDown)
        }
        guard let work else { return }
        queue.async {
            let out = work.process(picture, upsideDown: turned, time: time)
            self.lock.withLock { self.busy = false }
            self.onOutput?(out)
        }
    }
}

/// The one place the tracking code is plugged in.
enum Tracking {
    static let available = true
    static func make(spot: Int, pitch: PitchMap, points: [PitchPoint], fieldOfView: Double?) -> MatchTracker? {
        LiveMatchTracker(spot: spot, pitch: pitch, points: points, fieldOfView: fieldOfView)
    }
    static func merger() -> PositionMerging { PeopleMerger() }
}
