import AVFoundation
import SwiftUI

struct CameraView: View {
    @StateObject var node: CameraNode
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var dark = false
    @State private var touched = Date.now
    @State private var leaving = false
    @State private var marking = false

    init(node: CameraNode) { _node = StateObject(wrappedValue: node) }

    var body: some View {
        ZStack {
            Color(white: 0.12).ignoresSafeArea()
            if let camera = node.camera { Preview(source: camera).ignoresSafeArea() }
            if marking {
                MarkView(landmarks: node.pitch.landmarks(node.spot), points: node.points) { node.points = $0 ?? node.points; marking = false }
                    .environment(\.colorScheme, .dark)
            } else {
                controls.environment(\.colorScheme, .dark)
            }
            if dark {
                Color.black.ignoresSafeArea()
                    .overlay(Text("Filming. Tap to see the picture.").font(.footnote).foregroundStyle(Color(white: 0.35)))
                    .onTapGesture { dark = false; touched = .now }
                    .accessibilityAddTraits(.isButton)
            }
        }
        .statusBarHidden().persistentSystemOverlays(.hidden)
        .buttonStyle(Press())
        .onAppear { node.start(); UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: scene) { if scene == .active { node.wake() } }
        .onChange(of: node.filming) { touched = .now; dark = false; marking = false }
        // A dark screen saves battery and heat over a long match.
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if node.filming, !dark, Date.now.timeIntervalSince(touched) > 20 { dark = true }
        }
        .alert("Stop filming?", isPresented: $leaving) {
            Button("Stop and leave", role: .destructive) { node.leave(); dismiss() }
            Button("Keep filming", role: .cancel) {}
        } message: { Text("The game is still going. What this phone has filmed stays on it.") }
    }

    private var controls: some View {
        VStack {
            HStack(alignment: .top) {
                Button { node.filming ? (leaving = true) : { node.leave(); dismiss() }() } label: { Pill(title: "Leave", icon: "xmark") }
                Spacer()
                if node.connection == .connected {
                    PitchView(pitch: node.pitch, seats: [.init(id: "me", name: "", spot: node.spot)])
                        .frame(width: 170).padding(10)
                        .accessibilityLabel("This phone is camera \(node.spot)")
                }
            }
            Spacer()
            if node.connection != .connected { searching }
            Spacer()
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    if !node.filming, node.connection == .connected, node.spot < 3 || node.trackingNote != nil {
                        Pill(title: node.points.isEmpty && node.spot < 3 ? "Fit the whole goal and the floor inside it, then mark the pitch"
                             : node.trackingNote ?? "Ready to spot goals", icon: "viewfinder")
                    }
                    if let p = node.problem { Pill(title: p, icon: "exclamationmark.triangle") }
                    if node.connection == .connected { Pill(title: status, icon: node.filming ? "record.circle" : "checkmark", tint: node.filming ? .goalArea : .person) }
                    else if node.filming { Pill(title: "Still filming", icon: "record.circle", tint: .goalArea) }
                }
                Spacer()
                if !node.filming {
                    if Tracking.available, node.connection == .connected {
                        Button { marking = true } label: { Pill(title: node.points.isEmpty ? "Mark the pitch" : "Pitch marked", icon: "scope") }
                    }
                    if CameraSource.hasWide, node.camera != nil {
                        Button { node.use(wide: !node.wide) } label: { Pill(title: node.wide ? "0.5×" : "1×") }
                            .accessibilityLabel(node.wide ? "Wide view" : "Normal view")
                    }
                }
            }
        }
        .padding(.vertical, 16)
    }

    private var status: String {
        if node.sending > 0 { return "Filming and sending a clip" }
        switch node.phase {
        case .waiting: return "Camera \(node.spot) is ready"
        case .playing: return "Camera \(node.spot) is filming"
        case .finished: return "Game over"
        }
    }

    private var searching: some View {
        VStack(spacing: 12) {
            if node.found.count > 1, node.connection == .searching {
                Text("Which game?").font(.headline)
                ForEach(node.found) { g in Button { node.choose(g) } label: { Pill(title: g.name, icon: "sportscourt") } }
            } else {
                ProgressView().controlSize(.large)
                Text(node.connection == .connecting ? "Connecting" : "Looking for the main phone").font(.headline)
                Text("Open GOAL-CAM on it and tap New game.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(24).glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

struct Preview: UIViewRepresentable {
    let source: CameraSource
    final class Screen: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var source: CameraSource?
        override func layoutSubviews() {
            super.layoutSubviews()
            turn()
        }
        /// The app is always sideways, so the picture is either upright or upside down.
        func turn() {
            let angle: CGFloat = window?.windowScene?.interfaceOrientation == .landscapeLeft ? 180 : 0
            if let c = preview.connection, c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
            source?.setRotation(angle)
        }
    }
    func makeUIView(context: Context) -> Screen {
        let v = Screen()
        v.source = source
        v.preview.session = source.session
        v.preview.videoGravity = .resizeAspect
        NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { [weak v] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { v?.turn() }
        }
        NotificationCenter.default.addObserver(forName: AVCaptureSession.didStartRunningNotification, object: source.session, queue: .main) { [weak v] _ in v?.turn() }
        return v
    }
    func updateUIView(_ v: Screen, context: Context) { v.turn() }
}

/// One marker at a time is dragged onto a known point, so tracking knows where the picture is on the pitch.
struct MarkView: View {
    let landmarks: [PitchMap.Landmark]
    let points: [PitchPoint]
    let done: ([PitchPoint]?) -> Void
    @State private var places: [CGPoint] = []
    @State private var step = 0
    @State private var grab: CGPoint?

    var body: some View {
        GeometryReader { geo in
            // The picture keeps its 16 by 9 shape inside the screen.
            let w = min(geo.size.width, geo.size.height * 16 / 9), h = w * 9 / 16
            let box = CGRect(x: (geo.size.width - w) / 2, y: (geo.size.height - h) / 2, width: w, height: h)
            let at = { (i: Int) in CGPoint(x: box.minX + places[i].x * w, y: box.minY + places[i].y * h) }
            ZStack {
                Color.clear.contentShape(Rectangle())
                    // Dragging anywhere moves the marker, so a finger never hides the spot.
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { d in
                            guard places.indices.contains(step) else { return }
                            let start = grab ?? places[step]
                            grab = start
                            places[step] = CGPoint(x: min(1, max(0, start.x + d.translation.width / w)), y: min(1, max(0, start.y + d.translation.height / h)))
                        }
                        .onEnded { _ in grab = nil })
                ForEach(places.indices, id: \.self) { i in
                    Group {
                        if i == step {
                            Image(systemName: "plus.circle").font(.system(size: 44, weight: .light)).foregroundStyle(.white)
                        } else if i < step {
                            Circle().fill(Color.person).frame(width: 12, height: 12).overlay(Circle().stroke(.white, lineWidth: 2))
                        }
                    }
                    .shadow(radius: 3).position(at(i)).allowsHitTesting(false)
                }
                VStack {
                    HStack {
                        Button { done(nil) } label: { Pill(title: "Cancel") }
                        Spacer()
                        Pill(title: landmarks[min(step, landmarks.count - 1)].name, icon: "\(step + 1).circle.fill")
                        Spacer()
                        Button { next() } label: { Pill(title: step == landmarks.count - 1 ? "Done" : "Next", tint: .person) }
                    }
                    Spacer()
                    HStack {
                        if step > 0 { Button { step -= 1 } label: { Pill(title: "Back", icon: "arrow.uturn.left") } }
                        Spacer()
                        Text("Drag anywhere to move the marker").font(.footnote).foregroundStyle(.white).shadow(radius: 2)
                    }
                }
                .padding(.vertical, 16).padding(.horizontal, 60)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            places = points.count == landmarks.count ? points.map { CGPoint(x: $0.u, y: $0.v) }
                : landmarks.count == 6 ? [.init(x: 0.35, y: 0.75), .init(x: 0.35, y: 0.5), .init(x: 0.65, y: 0.5), .init(x: 0.65, y: 0.75), .init(x: 0.15, y: 0.4), .init(x: 0.85, y: 0.4)]
                : [.init(x: 0.3, y: 0.4), .init(x: 0.3, y: 0.6), .init(x: 0.6, y: 0.55), .init(x: 0.6, y: 0.4)]
        }
    }

    private func next() {
        guard step == landmarks.count - 1 else { step += 1; return }
        done(zip(places, landmarks).map { .init(u: $0.x, v: $0.y, x: $1.x, y: $1.y, z: $1.z) })
    }
}
