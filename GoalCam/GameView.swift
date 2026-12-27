import AVKit
import SwiftUI

struct GameView: View {
    @StateObject var host: GameHost
    @ObservedObject private var positions: PositionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var ending = false
    @State private var leaving = false
    @State private var showGoals = false
    @State private var scanning = false
    @State private var camera: Int?
    @State private var tapped = 0

    init(host: GameHost) { _host = StateObject(wrappedValue: host); positions = host.positions }

    var body: some View {
        ZStack {
            Color.backdrop.ignoresSafeArea()
            VStack(spacing: 14) {
                top
                HStack(alignment: .bottom, spacing: 10) {
                    score(.a)
                    PitchView(pitch: host.match.pitch, frame: positions.frame, seats: host.seats) { camera = $0 }
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    score(.b)
                }
            }
            .padding(.top, 14).padding(.bottom, 4)
            notice
        }
        .buttonStyle(Press())
        .sensoryFeedback(.success, trigger: host.match.goals.count) { $1 > $0 }
        .onAppear { host.start(); UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: scene) { if scene == .active { host.wake() } }
        .alert("End the game?", isPresented: $ending) {
            Button("End game", role: .destructive) { host.endGame(); showGoals = true }
            Button("Keep playing", role: .cancel) {}
        } message: { Text("Every camera stops filming and sends its goal clips here.") }
        .alert("Leave now?", isPresented: $leaving) {
            Button("Leave", role: .destructive) { close() }
            Button("Stay", role: .cancel) {}
        } message: { Text("Some clips are still on their way. They stay on the camera phones, but this phone won't collect them later.") }
        .sheet(isPresented: $showGoals) { GoalsView(host: host) }
        .sheet(isPresented: Binding { camera != nil } set: { if !$0 { camera = nil } }) { CameraSheet(host: host, spot: camera ?? 1) }
        .fullScreenCover(isPresented: $scanning) { ScanView(pitch: host.match.pitch) { host.use($0) } }
    }

    private func close() { host.close(); dismiss() }

    private var top: some View {
        ZStack {
            HStack {
                if host.match.phase == .playing { clock }
                else {
                    Button { host.match.phase == .finished && host.waitingFor > 0 ? (leaving = true) : close() } label: { Pill(title: "Close", icon: "xmark") }
                }
                Spacer()
                if host.match.phase == .waiting, host.isPractice {
                    count
                } else if host.match.phase == .waiting {
                    Button { scanning = true } label: { Pill(title: host.match.pitch.scanned ? "Scan again" : "Scan pitch", icon: "viewfinder") }
                } else {
                    count
                    Button { showGoals = true } label: { Pill(title: "Goals", icon: "play.fill") }
                }
            }
            switch host.match.phase {
            case .waiting:
                Button { host.kickOff() } label: {
                    Pill(title: host.ready == 0 ? "Waiting for cameras" : "Start game", icon: host.ready == 0 ? nil : "record.circle", tint: host.ready == 0 ? nil : .person)
                }
                .disabled(host.ready == 0)
            case .playing: Button { ending = true } label: { Pill(title: "End game") }
            case .finished:
                Text(host.waitingFor > 0 ? "Collecting \(host.waitingFor) clips" : "Game over").font(.headline)
            }
        }
        .frame(height: 44)
    }

    private var clock: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            HStack(spacing: 7) {
                Circle().fill(Color.goalArea).frame(width: 9, height: 9)
                Text(Duration.seconds(host.elapsed).formatted(.time(pattern: .minuteSecond))).font(.headline.monospacedDigit())
            }
            .frame(minHeight: 44).padding(.leading, 6)
        }
        .accessibilityLabel("Filming")
    }

    /// Never shows a number when nothing is counting.
    @ViewBuilder private var count: some View {
        if let frame = positions.frame {
            HStack(spacing: 6) {
                Image(systemName: "figure.run")
                Text("\(frame.count) on pitch").monospacedDigit()
                if positions.showsSample { Text("sample").font(.caption).foregroundStyle(.secondary) }
            }
            .font(.callout.weight(.semibold)).padding(.trailing, 6)
        }
    }

    private func score(_ side: Side) -> some View {
        let playing = host.match.phase == .playing, n = host.match.score(side), name = side == .a ? "left" : "right"
        return VStack(spacing: 10) {
            Spacer(minLength: 0)
            Text("\(n)").font(.system(size: 64, weight: .bold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText(value: Double(n)))
                .animation(.spring(response: 0.35, dampingFraction: 1), value: n)
                .minimumScaleFactor(0.5).lineLimit(1)
                .accessibilityLabel("Score, \(name) goal, \(n)")
            Button { host.removeGoal(side) } label: {
                Image(systemName: "minus").font(.headline).frame(width: 60, height: 44).glass(Capsule())
            }
            .disabled(!playing || n == 0).accessibilityLabel("Take off a \(name) goal")
            Button { host.addGoal(side) } label: {
                Image(systemName: "plus").font(.system(size: 32, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 80, height: 80).glass(Circle(), tint: .person)
            }
            .disabled(!playing).accessibilityLabel("Goal in the \(name) goal")
        }
        .frame(width: 84)
    }

    @ViewBuilder private var notice: some View {
        VStack {
            Spacer()
            if let n = host.notice {
                HStack(spacing: 14) {
                    Text(n.text).font(.callout.weight(.semibold))
                    if n.undo != nil {
                        Button("Undo") { host.undo(n) }.font(.callout.weight(.bold)).foregroundStyle(Color.ball).frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 20).frame(minHeight: 48).glass(Capsule())
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                .task(id: n.id) {
                    try? await Task.sleep(for: .seconds(6))
                    if host.notice == n { host.notice = nil }
                }
            } else if let p = host.problem {
                Text(p).font(.footnote.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 40).glass(Capsule())
            }
        }
        .padding(.bottom, 14)
        .animation(.spring(response: 0.35, dampingFraction: 1), value: host.notice)
    }
}

struct CameraSheet: View {
    @ObservedObject var host: GameHost
    @State var spot: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let s = host.seat(at: spot) {
                    Section {
                        LabeledContent("Phone", value: s.name)
                        LabeledContent("Connection", value: s.online ? "Connected" : "Lost. It keeps filming and will rejoin.")
                        if s.status.battery >= 0 { LabeledContent("Battery", value: s.status.battery.formatted(.percent.precision(.fractionLength(0)))) }
                        LabeledContent("Free space", value: s.status.freeBytes.formatted(.byteCount(style: .file)))
                        if s.status.hot { Label("This phone is hot. Shade it if you can.", systemImage: "thermometer.high") }
                        if s.status.seesGoal == false { Label("It can't see the whole goal, so it can't spot goals.", systemImage: "viewfinder") }
                        if let p = s.status.problem { Label(p, systemImage: "exclamationmark.triangle") }
                    }
                    Section {
                        Picker("Spot", selection: Binding { spot } set: { host.move(s.id, to: $0); spot = $0 }) {
                            ForEach(1...Settings.maxCameras, id: \.self) { Text("\($0)") }
                        }
                    } footer: { Text("1 is behind the left goal and 2 is behind the right goal.") }
                    if host.match.phase == .waiting {
                        Button("Remove camera", role: .destructive) { host.remove(s.id); dismiss() }
                    }
                }
            }
            .navigationTitle("Camera \(spot)").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct GoalsView: View {
    @ObservedObject var host: GameHost
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            MatchList(match: host.match, folder: host.folder, automatic: Tracking.available && !host.isPractice ? $host.automaticGoals : nil) { host.wantAllAngles($0.id) }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
    }
}

/// Goals with their clips, and the highlights once the game is over.
struct MatchList: View {
    var match: Match
    var folder: URL
    var automatic: Binding<Bool>?
    var moreAngles: ((Goal) -> Void)?
    @State private var playing: Playing?
    @State private var reel: URL?
    @State private var making = false
    @State private var error: String?

    struct Playing: Identifiable { let id = UUID(); let url: URL; let from: Double }

    var body: some View {
        List {
            if let automatic, match.phase == .playing {
                Section { Toggle("Spot goals automatically", isOn: automatic).tint(.person) } footer: { Text("It can miss some goals. Use plus and minus to fix the score.") }
            }
            if match.phase == .finished, match.goals.contains(where: { !$0.clips.isEmpty }) {
                Section {
                    if let reel {
                        Button { playing = .init(url: reel, from: 0) } label: { Label("Watch highlights", systemImage: "play.fill") }
                        ShareLink(item: reel) { Label("Share highlights", systemImage: "square.and.arrow.up") }
                    } else {
                        Button { make() } label: {
                            HStack { Label(making ? "Making highlights" : "Make highlights", systemImage: "film"); Spacer(); if making { ProgressView() } }
                        }
                        .disabled(making)
                    }
                }
            }
            if match.goals.isEmpty { Text("No goals yet.").foregroundStyle(.secondary) }
            ForEach(match.goals.sorted { $0.time > $1.time }) { goal in
                Section {
                    ForEach(goal.orderedClips) { clip in
                        let url = folder.appendingPathComponent(clip.file)
                        HStack {
                            Button { playing = .init(url: url, from: max(0, goal.time - clip.start - 8)) } label: {
                                Label("Camera \(clip.spot)", systemImage: "play.fill").frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                            }
                            ShareLink(item: url) { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 36) }
                                .accessibilityLabel("Share camera \(clip.spot) clip")
                        }
                        .buttonStyle(.borderless)
                    }
                    if goal.clips.isEmpty {
                        Text(goal.failures.values.first ?? (match.phase == .playing ? "Clip coming in a few seconds" : "No clip")).foregroundStyle(.secondary)
                    }
                    if let moreAngles, match.phase == .playing, !goal.wantsAllAngles, !goal.clips.isEmpty {
                        Button("Get the other angles") { moreAngles(goal) }
                    }
                } header: {
                    Text("\(goal.side == .a ? "Left" : "Right") goal at \(Duration.seconds(goal.time - (match.startedAt ?? goal.time)).formatted(.time(pattern: .minuteSecond)))\(goal.automatic ? ", spotted automatically" : "")")
                }
            }
        }
        .navigationTitle("\(match.score(.a)) to \(match.score(.b))").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            let url = folder.appendingPathComponent("Highlights.mp4")
            if !making, FileManager.default.fileExists(atPath: url.path) { reel = url }
        }
        .onChange(of: match.goals) { reel = nil }
        .fullScreenCover(item: $playing) { p in Player(url: p.url, from: p.from) }
        .alert("Highlights didn't work", isPresented: Binding { error != nil } set: { if !$0 { error = nil } }) { Button("OK") {} } message: { Text(error ?? "") }
    }

    private func make() {
        making = true
        Task {
            do { reel = try await Reel.make(match) } catch { self.error = error.localizedDescription }
            making = false
        }
    }
}

struct Player: View {
    let url: URL
    let from: Double
    @State private var player: AVPlayer?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: player).ignoresSafeArea()
            Button { dismiss() } label: { Image(systemName: "xmark").font(.headline).frame(width: 48, height: 48).glass(Circle()) }
                .buttonStyle(Press()).padding(12).accessibilityLabel("Close")
        }
        .onAppear {
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            let p = AVPlayer(url: url)
            p.seek(to: CMTime(seconds: from, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            p.play()
            player = p
        }
        .onDisappear { player?.pause() }
    }
}

struct LibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var matches = Library.matches()
    @State private var recordings = Library.recordings()
    @State private var deleting: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Games") {
                    if matches.isEmpty { Text("Games you run from this phone show up here.").foregroundStyle(.secondary) }
                    ForEach(matches) { m in
                        NavigationLink { MatchList(match: closed(m), folder: Files.match(m.id)) } label: {
                            LabeledContent(m.name, value: "\(m.score(.a)) to \(m.score(.b))")
                        }
                    }
                    .onDelete { $0.forEach { Library.delete(matches[$0]) }; matches = Library.matches() }
                }
                if !recordings.isEmpty {
                    Section {
                        ForEach(recordings, id: \.id) { r in
                            HStack {
                                LabeledContent(r.date.formatted(date: .abbreviated, time: .shortened), value: r.bytes.formatted(.byteCount(style: .file)))
                                Button(role: .destructive) { deleting = r.id } label: { Image(systemName: "trash").frame(width: 44, height: 36) }
                                    .buttonStyle(.borderless).accessibilityLabel("Delete recording")
                            }
                        }
                    } header: { Text("Full recordings on this phone") } footer: { Text("Copy these to a computer from the Files app before deleting them.") }
                }
            }
            .navigationTitle("Past games").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Delete this recording?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }) {
                Button("Delete", role: .destructive) { if let deleting { Library.deleteRecording(deleting) }; recordings = Library.recordings() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The full match filmed by this phone can't be brought back. Clips already sent are safe.") }
        }
    }

    private func closed(_ m: Match) -> Match { var m = m; m.phase = .finished; return m }
}
