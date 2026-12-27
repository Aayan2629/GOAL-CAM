import SwiftUI

@main struct GoalCamApp: App {
    var body: some Scene { WindowGroup { HomeView().tint(.primary).preferredColorScheme(.light) } }
}

extension Color {
    static let person = Color(red: 0.16, green: 0.70, blue: 0.36)
    static let goalArea = Color(red: 0.90, green: 0.20, blue: 0.20)
    static let ball = Color(red: 0.05, green: 0.14, blue: 0.45)
    static let backdrop = Color(red: 0.945, green: 0.95, blue: 0.96)
}

extension View {
    /// Liquid Glass where the phone has it, frosted material where it doesn't.
    @ViewBuilder func glass<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(), in: shape)
        } else {
            background(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.regularMaterial), in: shape)
                .overlay(shape.stroke(.white.opacity(0.5), lineWidth: 1))
                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
        }
    }
}

/// Responds the moment it's touched.
struct Press: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(enabled ? 1 : 0.35)
            .animation(.spring(response: 0.25, dampingFraction: 1), value: configuration.isPressed)
    }
}

struct Pill: View {
    var title: String
    var icon: String?
    var tint: Color?
    var body: some View {
        HStack(spacing: 7) {
            if let icon { Image(systemName: icon) }
            Text(title).lineLimit(1)
        }
        .font(.callout.weight(.semibold))
        .foregroundStyle(tint == nil ? Color.primary : .white)
        .padding(.horizontal, 16).frame(minHeight: 44)
        .glass(Capsule(), tint: tint)
    }
}

struct HomeView: View {
    enum Screen: Identifiable {
        case game(GameHost), camera(CameraNode), library, privacy
        var id: Int { switch self { case .game: 0; case .camera: 1; case .library: 2; case .privacy: 3 } }
    }
    @State private var screen: Screen?
    @State private var unfinished: Match?

    var body: some View {
        ZStack {
            Color.backdrop.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("GOAL-CAM").font(.title2.weight(.bold))
                    Spacer()
                    Button { screen = .library } label: { Pill(title: "Past games", icon: "play.rectangle.on.rectangle") }
                }
                Spacer(minLength: 12)
                HStack(spacing: 16) {
                    choice("Connect", "Use this phone as a camera", "video.fill", .ball) {
                        screen = .camera(CameraNode(source: Self.source(), name: UIDevice.current.name, id: Self.phoneID))
                    }
                    choice("New game", "Use this as the main phone", "sportscourt.fill", .person) { screen = .game(GameHost()) }
                }
                Spacer(minLength: 12)
                HStack {
                    if let unfinished {
                        Button { screen = .game(GameHost(resuming: unfinished)) } label: { Pill(title: "Go back to your game", icon: "arrow.uturn.left", tint: .person) }
                    }
                    Button { screen = .game(GameHost(practice: true)) } label: { Pill(title: "Practice game", icon: "figure.indoor.soccer") }
                    Spacer()
                    Text("Keep Wi-Fi on. No network needed.").font(.footnote).foregroundStyle(.secondary)
                    Button { screen = .privacy } label: { Text("Privacy").font(.footnote.weight(.semibold)).frame(minWidth: 44, minHeight: 44) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 16)
        }
        .buttonStyle(Press())
        .fullScreenCover(item: $screen, onDismiss: check) { s in
            Group {
                switch s {
                case .game(let host): GameView(host: host)
                case .camera(let node): CameraView(node: node)
                case .library: LibraryView()
                case .privacy: PrivacyView()
                }
            }
            .tint(.primary).preferredColorScheme(.light)
        }
        .onAppear {
            check()
            let a = ProcessInfo.processInfo.arguments
            if a.contains("-practice") { screen = .game(GameHost(practice: true)) }
            if a.contains("-host") { screen = .game(GameHost()) }
            if a.contains("-camera") { screen = .camera(CameraNode(source: Self.source(), name: UIDevice.current.name, id: Self.phoneID)) }
        }
    }

    private func check() { unfinished = Library.unfinished() }

    private func choice(_ title: String, _ detail: String, _ icon: String, _ color: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: icon).font(.system(size: 30, weight: .semibold))
                Spacer()
                Text(title).font(.largeTitle.weight(.bold))
                Text(detail).font(.callout).opacity(0.9)
            }
            .foregroundStyle(.white)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: 210, alignment: .leading)
            .background(color, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
    }

    static func source() -> FrameSource {
        #if targetEnvironment(simulator)
        PracticeSource()
        #else
        CameraSource()
        #endif
    }
    static var phoneID: String {
        if let id = UserDefaults.standard.string(forKey: "phoneID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "phoneID")
        return id
    }
}
