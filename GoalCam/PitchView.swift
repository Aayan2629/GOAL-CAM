import SwiftUI

/// The pitch from above. Goal A is on the left, sideline 1 at the top.
struct PitchView: View {
    var pitch: PitchMap
    var frame: PositionFrame?
    var seats: [GameHost.Seat] = []
    var onCamera: ((Int) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let sx = size.width / pitch.length, sy = size.height / pitch.width
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white)
                    .shadow(color: .black.opacity(0.07), radius: 18, y: 6)
                lines(size)
                if let frame {
                    ForEach(frame.people) { p in
                        Circle().fill(Color.person.opacity(0.22)).frame(width: 44, height: 44)
                            .overlay(Circle().fill(Color.person.gradient).frame(width: 26, height: 26))
                            .position(x: p.x * sx, y: p.y * sy)
                            .transition(.opacity)
                    }
                    if let b = frame.ball {
                        Circle().fill(Color.ball).frame(width: 15, height: 15)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                            .position(x: b.x * sx, y: b.y * sy)
                            .transition(.opacity)
                    }
                }
                ForEach(1...Settings.maxCameras, id: \.self) { spot in
                    let c = pitch.camera(spot)
                    camera(spot).position(x: min(max(c.x, 0), pitch.length) * sx, y: min(max(c.y, 0), pitch.width) * sy)
                }
            }
            .animation(still ? nil : .linear(duration: 0.12), value: frame)
        }
        .aspectRatio(pitch.length / pitch.width, contentMode: .fit)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(frame.map { "Pitch, \($0.count) people" } ?? "Pitch")
    }

    private func lines(_ s: CGSize) -> some View {
        Canvas { g, _ in
            let sx = s.width / pitch.length, sy = s.height / pitch.width
            let line = GraphicsContext.Shading.color(Color(white: 0.80))
            var p = Path()
            p.move(to: CGPoint(x: s.width / 2, y: 0)); p.addLine(to: CGPoint(x: s.width / 2, y: s.height))
            p.addEllipse(in: CGRect(x: s.width / 2 - 3 * sx, y: s.height / 2 - 3 * sy, width: 6 * sx, height: 6 * sy))
            g.stroke(p, with: line, lineWidth: 2)
            g.fill(Path(ellipseIn: CGRect(x: s.width / 2 - 3, y: s.height / 2 - 3, width: 6, height: 6)), with: line)
            // The six metre goal areas, square at the goal line and round at the front.
            let w = min(6, pitch.length / 5) * sx, h = min(pitch.goalWidth + 12, pitch.width * 0.72) * sy
            let y = (s.height - h) / 2
            for left in [true, false] {
                let box = CGRect(x: left ? 0 : s.width - w, y: y, width: w, height: h)
                let r = min(w * 0.8, 60)
                let area = Path(roundedRect: box, cornerRadii: left ? .init(topLeading: 0, bottomLeading: 0, bottomTrailing: r, topTrailing: r)
                                                                   : .init(topLeading: r, bottomLeading: r, bottomTrailing: 0, topTrailing: 0))
                g.fill(area, with: .color(.goalArea.opacity(0.14)))
                g.stroke(area, with: .color(.goalArea.opacity(0.75)), lineWidth: 2)
                let m = pitch.goalWidth * sy
                g.fill(Path(roundedRect: CGRect(x: left ? 0 : s.width - 6, y: (s.height - m) / 2, width: 6, height: m), cornerRadius: 3), with: .color(.goalArea))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func camera(_ spot: Int) -> some View {
        let seat = seats.first { $0.spot == spot }
        let trouble = seat.map { !$0.online || $0.status.problem != nil } ?? false
        return Button { onCamera?(spot) } label: {
            HStack(spacing: 3) {
                Image(systemName: trouble ? "exclamationmark" : seat == nil ? "video" : "video.fill").font(.system(size: 11, weight: .bold))
                Text("\(spot)").font(.system(size: 12, weight: .bold))
            }
            .foregroundStyle(seat == nil ? Color(white: 0.45) : .white)
            .frame(width: 40, height: 26)
            .background(trouble ? Color.orange : seat == nil ? .white : Color(white: 0.17), in: Capsule())
            .overlay(Capsule().strokeBorder(seat == nil ? Color(white: 0.65) : .clear, style: .init(lineWidth: 1.5, dash: [3, 3])))
            .frame(width: 48, height: 44)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(seat != nil && onCamera != nil)
        .accessibilityLabel(seat == nil ? "Camera spot \(spot), empty" : trouble ? "Camera \(spot), needs attention" : "Camera \(spot), connected")
    }
}
