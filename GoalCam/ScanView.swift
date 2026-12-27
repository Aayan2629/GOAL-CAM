import ARKit
import SwiftUI

/// Walk round the pitch, marking each corner and then each camera, to measure where everything is.
struct ScanView: View {
    @State var pitch: PitchMap
    let save: (PitchMap) -> Void
    @StateObject private var scan = Scanner()
    @Environment(\.dismiss) private var dismiss
    @State private var typing = !ARWorldTrackingConfiguration.isSupported

    private let corners = ["Left goal end, top sideline", "Right goal end, top sideline", "Right goal end, bottom sideline", "Left goal end, bottom sideline"]

    var body: some View {
        ZStack {
            if typing { form } else { live }
        }
        .buttonStyle(Press())
        .onDisappear { scan.stop() }
    }

    private var live: some View {
        ZStack {
            ScanScreen(scan: scan).ignoresSafeArea()
            if scan.corners.count < 4 {
                Image(systemName: "plus").font(.system(size: 34, weight: .light)).foregroundStyle(.white).shadow(radius: 3)
            }
            VStack {
                HStack(alignment: .top) {
                    Button { dismiss() } label: { Pill(title: "Cancel") }
                    Button { typing = true } label: { Pill(title: "Type the size") }
                    Spacer()
                    map.frame(width: 180).padding(8)
                }
                Spacer()
                VStack(spacing: 10) {
                    Text(prompt).font(.callout.weight(.semibold)).multilineTextAlignment(.center)
                    HStack {
                        if !scan.corners.isEmpty { Button { scan.back() } label: { Pill(title: "Back", icon: "arrow.uturn.left") } }
                        if scan.corners.count < 4 {
                            Button { scan.markCorner() } label: { Pill(title: "Mark corner", icon: "scope", tint: .person) }.disabled(!scan.canMark)
                        } else {
                            if scan.cameras.count < Settings.maxCameras {
                                Button { scan.markCamera() } label: { Pill(title: "Mark camera \(scan.cameras.count + 1)", icon: "video", tint: .ball) }.disabled(!scan.steady)
                            }
                            Button { finish() } label: { Pill(title: "Done", icon: "checkmark", tint: .person) }.disabled(measured == nil)
                        }
                    }
                }
                .padding(16).glass(RoundedRectangle(cornerRadius: 26, style: .continuous))
            }
            .padding(.vertical, 14)
        }
    }

    private var prompt: String {
        if !scan.steady { return "Move the phone slowly so it can see the floor" }
        if scan.corners.count < 4 { return "Walk to the corner: \(corners[scan.corners.count]).\nPoint the cross at it on the floor." }
        guard let m = measured else { return "Those corners don't make a pitch. Go back and mark them again." }
        let size = "\(m.length.formatted(.number.precision(.fractionLength(1)))) by \(m.width.formatted(.number.precision(.fractionLength(1)))) metres."
        return scan.cameras.count < Settings.maxCameras ? "\(size)\nHold this phone beside camera \(scan.cameras.count + 1) and mark it, or tap Done." : size
    }

    private var measured: PitchMap? { scan.map() }

    private var map: some View {
        PitchView(pitch: measured ?? PitchMap(), seats: scan.cameras.indices.map { .init(id: "\($0)", name: "", spot: $0 + 1) })
            .overlay {
                GeometryReader { g in
                    ForEach(0..<4, id: \.self) { i in
                        Circle().fill(i < scan.corners.count ? Color.person : i == scan.corners.count ? .ball : .clear).frame(width: 16, height: 16)
                            .position(x: i == 0 || i == 3 ? 4 : g.size.width - 4, y: i < 2 ? 4 : g.size.height - 4)
                    }
                }
            }
    }

    private func finish() { if let m = measured { save(m); dismiss() } }

    private var form: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("Length: \(pitch.length.formatted()) m", value: $pitch.length, in: 15...50, step: 1)
                    Stepper("Width: \(pitch.width.formatted()) m", value: $pitch.width, in: 10...30, step: 1)
                } footer: { Text("A standard futsal pitch is 40 by 20 metres.") }
            }
            .buttonStyle(.automatic)
            .navigationTitle("Pitch size").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(PitchMap(length: max(pitch.length, pitch.width), width: min(pitch.length, pitch.width))); dismiss() }
                }
            }
        }
    }
}

@MainActor final class Scanner: NSObject, ObservableObject, ARSessionDelegate {
    @Published private(set) var corners: [SIMD3<Float>] = []
    @Published private(set) var cameras: [SIMD3<Float>] = []
    @Published private(set) var canMark = false
    @Published private(set) var steady = false
    let view = ARSCNView()
    private var aim: SIMD3<Float>?
    private var markers: [SCNNode] = []

    func start() {
        view.session.delegate = self
        view.automaticallyUpdatesLighting = true
        let c = ARWorldTrackingConfiguration()
        c.planeDetection = .horizontal
        view.session.run(c)
    }
    func stop() { view.session.pause() }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let normal: Bool = { if case .normal = frame.camera.trackingState { return true }; return false }()
        MainActor.assumeIsolated {
            if steady != normal { steady = normal }
            guard corners.count < 4 else { return }
            let centre = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            aim = view.raycastQuery(from: centre, allowing: .estimatedPlane, alignment: .horizontal)
                .flatMap { session.raycast($0).first }.map { SIMD3($0.worldTransform.columns.3.x, $0.worldTransform.columns.3.y, $0.worldTransform.columns.3.z) }
            let ok = normal && aim != nil
            if canMark != ok { canMark = ok }
        }
    }

    func markCorner() { if let aim, corners.count < 4 { corners.append(aim); pin(aim, .systemGreen) } }
    func markCamera() {
        guard let t = view.session.currentFrame?.camera.transform.columns.3 else { return }
        cameras.append(SIMD3(t.x, t.y, t.z))
    }
    func back() {
        if !cameras.isEmpty { cameras.removeLast() }
        else if !corners.isEmpty { corners.removeLast(); markers.popLast()?.removeFromParentNode() }
    }

    private func pin(_ p: SIMD3<Float>, _ color: UIColor) {
        let shape = SCNCylinder(radius: 0.05, height: 1)
        shape.firstMaterial?.diffuse.contents = color
        let n = SCNNode(geometry: shape)
        n.simdPosition = p + SIMD3(0, 0.5, 0)
        view.scene.rootNode.addChildNode(n)
        markers.append(n)
    }

    func map() -> PitchMap? { Self.map(corners: corners, cameras: cameras) }

    /// Corners run left-top, right-top, right-bottom, left-bottom.
    nonisolated static func map(corners c: [SIMD3<Float>], cameras: [SIMD3<Float>]) -> PitchMap? {
        guard c.count == 4 else { return nil }
        let floor = c.map(\.y).reduce(0, +) / 4
        let flat = c.map { SIMD2($0.x, $0.z) }
        let across = ((flat[1] - flat[0]) + (flat[2] - flat[3])) / 2, down = ((flat[3] - flat[0]) + (flat[2] - flat[1])) / 2
        let length = simd_length(across), width = simd_length(down)
        guard length > 10, width > 5, length > width, abs(simd_dot(across / length, down / width)) < 0.3 else { return nil }
        let x = across / length
        var y = SIMD2(-x.y, x.x)
        if simd_dot(y, down) < 0 { y = -y }
        let centre = flat.reduce(SIMD2<Float>(), +) / 4
        var m = PitchMap(length: Double(length), width: Double(width), scanned: true)
        for (i, p) in cameras.enumerated() {
            let d = SIMD2(p.x, p.z) - centre
            m.cameras[i + 1] = .init(x: Double(simd_dot(d, x) + length / 2), y: Double(simd_dot(d, y) + width / 2), height: Double(p.y - floor))
        }
        return m
    }
}

struct ScanScreen: UIViewRepresentable {
    let scan: Scanner
    func makeUIView(context: Context) -> ARSCNView { scan.start(); return scan.view }
    func updateUIView(_ v: ARSCNView, context: Context) {}
}
