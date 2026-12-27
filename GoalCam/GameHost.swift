import Foundation
import Network
import UIKit

/// The main phone: runs the game, keeps score and collects clips.
@MainActor final class GameHost: ObservableObject {
    struct Seat: Identifiable {
        let id: String
        var name: String
        var spot: Int
        var status = CameraStatus()
        var online = true
        var lastHeard = 0.0
        fileprivate var link: Link?
        fileprivate var asked: Set<String> = []
    }
    struct Notice: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var undo: Match?
        static func == (a: Notice, b: Notice) -> Bool { a.id == b.id }
    }

    @Published private(set) var match: Match
    @Published private(set) var seats: [Seat] = []
    @Published private(set) var problem: String?
    @Published var notice: Notice?
    @Published var automaticGoals: Bool {
        didSet { UserDefaults.standard.set(automaticGoals, forKey: "automaticGoals"); broadcast() }
    }
    let positions = PositionStore()
    let isPractice: Bool

    private var listener: NWListener?
    private var guests: [ObjectIdentifier: Link] = [:]
    private var timer: Timer?
    private var practiceCameras: [CameraNode] = []
    private var log: FileHandle?
    private var lastLogged = 0.0
    private var closed = false

    init(practice: Bool = false, resuming old: Match? = nil) {
        isPractice = practice
        automaticGoals = UserDefaults.standard.object(forKey: "automaticGoals") as? Bool ?? true
        let f = DateFormatter(); f.dateFormat = "EEE d MMM, h:mm a"
        match = old ?? Match(name: practice ? "Practice game" : f.string(from: .now))
        positions.merger = Tracking.merger()
    }

    var folder: URL { Files.match(match.id) }
    func seat(at spot: Int) -> Seat? { seats.first { $0.spot == spot } }
    var ready: Int { seats.filter(\.online).count }
    var elapsed: Double { match.startedAt.map { (match.finishedAt ?? localNow()) - $0 } ?? 0 }

    func start() {
        listen()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        if isPractice { positions.showsSample = true }
    }

    func close() {
        closed = true
        timer?.invalidate(); timer = nil
        practiceCameras.forEach { $0.leave() }
        if isPractice { (1...2).forEach { Library.deleteRecording("\(match.id)-practice-\($0)") } }
        listener?.cancel(); listener = nil
        seats.forEach { $0.link?.close() }
        guests.values.forEach { $0.close() }
        positions.showsSample = false
        try? log?.close(); log = nil
        if match.startedAt == nil { try? FileManager.default.removeItem(at: folder) }
    }

    func wake() { if listener == nil, !closed { listen() } }

    // MARK: Connecting

    private func listen() {
        guard let l = try? NWListener(using: Link.parameters()) else { problem = "This phone can't accept cameras. Turn Wi-Fi on."; return }
        if !isPractice {
            l.service = NWListener.Service(name: "\(UIDevice.current.name) \(match.id.prefix(4))", type: Settings.service, domain: nil,
                                           txtRecord: NWTXTRecord(["id": match.id]))
        }
        l.newConnectionHandler = { [weak self] c in Task { @MainActor in self?.welcome(c) } }
        l.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.listener === l else { return }
                switch state {
                case .ready:
                    self.problem = nil
                    if self.isPractice, self.practiceCameras.isEmpty, let port = l.port { self.addPracticeCameras(port) }
                case .waiting: self.problem = "Turn Wi-Fi on, and allow Local Network for GOAL-CAM in Settings."
                case .failed, .cancelled:
                    self.listener = nil
                    try? await Task.sleep(for: .seconds(1))
                    self.wake()
                default: break
                }
            }
        }
        listener = l
        l.start(queue: .main)
    }

    private func addPracticeCameras(_ port: NWEndpoint.Port) {
        practiceCameras = (1...2).map { i in
            CameraNode(source: PracticeSource(), name: "Practice camera \(i)", id: "practice-\(i)", practicePort: port)
        }
        practiceCameras.forEach { $0.start() }
    }

    private func welcome(_ connection: NWConnection) {
        guard guests.count < 12 else { connection.cancel(); return }
        let l = Link(connection), key = ObjectIdentifier(l)
        guests[key] = l
        l.onMessage = { [weak self, weak l] m in
            guard let self, let l else { return }
            if case .hello(let phone) = m { self.guests[key] = nil; self.join(phone, l) }
            else if case .ping(let sent) = m { l.send(.pong(sent: sent, controller: localNow())) }
        }
        l.onClose = { [weak self] in self?.guests[key] = nil }
        l.start()
    }

    private func join(_ phone: PhoneInfo, _ link: Link) {
        let index: Int
        if let i = seats.firstIndex(where: { $0.id == phone.id }) {
            seats[i].link?.onClose = nil
            seats[i].link?.close()
            index = i
        } else {
            guard let spot = (1...Settings.maxCameras).first(where: { seat(at: $0) == nil }) else {
                link.send(.removed)
                return
            }
            seats.append(Seat(id: phone.id, name: phone.name, spot: spot))
            index = seats.count - 1
        }
        seats[index].link = link
        seats[index].online = true
        seats[index].lastHeard = localNow()
        seats[index].asked = []
        let id = phone.id
        link.onMessage = { [weak self, weak link] m in
            guard let self, let link else { return }
            self.handle(m, from: id, link)
        }
        link.onFile = { [weak self] header, url in self?.receive(header, url, from: id) }
        link.onClose = { [weak self, weak link] in
            guard let self, let i = self.seats.firstIndex(where: { $0.id == id && $0.link === link }) else { return }
            self.seats[i].online = false
            self.seats[i].link = nil
            self.seats[i].asked = []
        }
        tell(seats[index])
    }

    private func tell(_ seat: Seat) {
        seat.link?.send(.state(matchID: match.id, name: match.name, phase: match.phase, spot: seat.spot, pitch: match.pitch,
                               tracking: Tracking.available && !isPractice))
    }
    private func broadcast() { seats.forEach(tell) }

    private func handle(_ message: Message, from id: String, _ link: Link) {
        guard let i = seats.firstIndex(where: { $0.id == id }) else { return }
        seats[i].lastHeard = localNow()
        switch message {
        case .ping(let sent): link.send(.pong(sent: sent, controller: localNow()))
        case .status(let s): if seats[i].status != s { seats[i].status = s }
        case .noClip(let goal, let reason):
            if let g = match.goals.firstIndex(where: { $0.id == goal }) { match.goals[g].failures[id] = reason; save() }
        case .positions(var p):
            p.source = seats[i].spot
            positions.receive(p)
            record()
        case .goal(let e): automatic(e)
        default: break
        }
    }

    func move(_ id: String, to spot: Int) {
        guard let i = seats.firstIndex(where: { $0.id == id }) else { return }
        if let other = seats.firstIndex(where: { $0.spot == spot }) { seats[other].spot = seats[i].spot }
        seats[i].spot = spot
        broadcast()
    }

    func remove(_ id: String) {
        guard let i = seats.firstIndex(where: { $0.id == id }) else { return }
        seats[i].link?.send(.removed)
        seats.remove(at: i)
    }

    func use(_ pitch: PitchMap) { match.pitch = pitch; save(); broadcast() }

    // MARK: The game

    func kickOff() {
        guard match.phase == .waiting else { return }
        match.phase = .playing
        match.startedAt = localNow()
        save(); broadcast()
    }

    func endGame() {
        guard match.phase == .playing else { return }
        match.phase = .finished
        match.finishedAt = localNow()
        save(); broadcast()
    }

    func addGoal(_ side: Side) {
        guard match.phase == .playing else { return }
        match.goals.append(Goal(side: side, time: localNow()))
        save()
    }

    /// Takes off the latest goal at that end.
    func removeGoal(_ side: Side) {
        guard let i = match.goals.lastIndex(where: { $0.side == side }) else { return }
        let before = match
        match.goals.remove(at: i)
        save()
        notice = Notice(text: "Goal removed", undo: before)
    }

    func undo(_ notice: Notice) {
        // Only the goals go back, so nothing that arrived since is lost.
        guard let old = notice.undo else { return }
        let now = Set(match.goals.map(\.id)), then = Set(old.goals.map(\.id))
        if then.count > now.count { match.goals += old.goals.filter { !now.contains($0.id) } }
        else { match.goals.removeAll { !then.contains($0.id) } }
        match.goals.sort { $0.time < $1.time }
        self.notice = nil
        save()
    }

    func automatic(_ e: GoalEvent) {
        guard automaticGoals, match.phase == .playing, let start = match.startedAt, e.time > start, e.time < localNow() + 1,
              !match.goals.contains(where: { $0.side == e.side && abs($0.time - e.time) < 8 }) else { return }
        let before = match
        match.goals.append(Goal(side: e.side, time: e.time, automatic: true))
        match.goals.sort { $0.time < $1.time }
        save()
        notice = Notice(text: e.side == .a ? "Goal spotted on the left" : "Goal spotted on the right", undo: before)
    }

    func wantAllAngles(_ goalID: String) {
        guard let g = match.goals.firstIndex(where: { $0.id == goalID }) else { return }
        match.goals[g].wantsAllAngles = true
        match.goals[g].failures = [:]
        collect()
    }

    // MARK: Clips

    private func tick() {
        let now = localNow()
        for i in seats.indices where seats[i].online && now - seats[i].lastHeard > 10 { seats[i].link?.close() }
        positions.refresh()
        collect()
    }

    /// Asks for any clip that is due and hasn't arrived. The angle behind the net comes during play; the rest wait for the end.
    private func collect() {
        for goal in match.goals {
            let ready = goal.time + Settings.after <= localNow() || match.phase == .finished
            guard ready else { continue }
            let main = seat(at: goal.mainSpot).flatMap { $0.online ? $0.id : nil } ?? seats.filter(\.online).min { $0.spot < $1.spot }?.id
            for i in seats.indices where seats[i].online && seats[i].status.clockReady {
                let id = seats[i].id
                guard id == main || match.phase == .finished || goal.wantsAllAngles,
                      !seats[i].asked.contains(goal.id), goal.failures[id] == nil,
                      !goal.clips.contains(where: { $0.phoneID == id }) else { continue }
                seats[i].asked.insert(goal.id)
                let from = max(goal.time - Settings.before, match.startedAt ?? 0)
                let to = min(goal.time + Settings.after, match.finishedAt ?? .infinity)
                seats[i].link?.send(.wantClip(goalID: goal.id, from: from, to: to))
            }
        }
    }

    private func receive(_ header: FileHeader, _ url: URL, from id: String) {
        guard header.matchID == match.id, let g = match.goals.firstIndex(where: { $0.id == header.goalID }),
              let seat = seats.first(where: { $0.id == id }) else { try? FileManager.default.removeItem(at: url); return }
        let file = "\(Files.safe(header.goalID))-\(Files.safe(id)).mov"
        let place = folder.appendingPathComponent(file)
        try? FileManager.default.removeItem(at: place)
        guard (try? FileManager.default.moveItem(at: url, to: place)) != nil else {
            problem = "This phone couldn't save a clip. Check its free space."
            return
        }
        match.goals[g].clips.removeAll { $0.phoneID == id }
        match.goals[g].clips.append(Clip(phoneID: id, spot: seat.spot, file: file, start: header.start, duration: header.duration))
        save()
    }

    /// Clips still on their way, for the end screen.
    var waitingFor: Int {
        match.goals.reduce(0) { sum, g in
            sum + seats.filter { s in s.online && g.failures[s.id] == nil && !g.clips.contains { $0.phoneID == s.id } }.count
        }
    }

    // MARK: Saving

    private func save() { Library.save(match) }

    private func record() {
        guard match.phase == .playing, let f = positions.frame, f.time - lastLogged >= 0.2 else { return }
        lastLogged = f.time
        if log == nil {
            let url = folder.appendingPathComponent("positions.jsonl")
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            log = try? FileHandle(forWritingTo: url)
            _ = try? log?.seekToEnd()
        }
        if var d = try? JSONEncoder().encode(f) { d.append(10); try? log?.write(contentsOf: d) }
    }
}

enum Library {
    static func save(_ match: Match) {
        guard let d = try? JSONEncoder().encode(match) else { return }
        try? d.write(to: Files.match(match.id).appendingPathComponent("match.json"), options: .atomic)
    }
    static func matches() -> [Match] {
        let all = (try? FileManager.default.contentsOfDirectory(at: Files.folder("Matches"), includingPropertiesForKeys: nil)) ?? []
        return all.compactMap { try? JSONDecoder().decode(Match.self, from: Data(contentsOf: $0.appendingPathComponent("match.json"))) }
            .filter { $0.startedAt != nil }.sorted { $0.created > $1.created }
    }
    /// A game the app was closed in the middle of. The clock restarts with the phone, which rules out older ones.
    static func unfinished() -> Match? {
        matches().first { $0.phase == .playing && $0.name != "Practice game" && ($0.startedAt ?? .infinity) < localNow()
            && Date.now.timeIntervalSince($0.created) < 6 * 3600 }
    }
    static func delete(_ match: Match) { try? FileManager.default.removeItem(at: Files.match(match.id)) }
    static func recordings() -> [(id: String, date: Date, bytes: Int64)] {
        let all = (try? FileManager.default.contentsOfDirectory(at: Files.folder("Recordings"), includingPropertiesForKeys: [.creationDateKey])) ?? []
        return all.map { ($0.lastPathComponent, (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast, Files.size($0)) }
            .filter { $0.2 > 0 }.sorted { $0.1 > $1.1 }
    }
    static func deleteRecording(_ id: String) { try? FileManager.default.removeItem(at: Files.recording(id)) }
}
