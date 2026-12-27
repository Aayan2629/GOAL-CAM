import SwiftUI

/// Shows PRIVACY.md, the same policy as on the web.
struct PrivacyView: View {
    @Environment(\.dismiss) private var dismiss
    private let lines: [String] = {
        guard let url = Bundle.main.url(forResource: "PRIVACY", withExtension: "md"), let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.components(separatedBy: "\n").filter { !$0.isEmpty && !$0.hasPrefix("# ") }
    }()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(lines.indices, id: \.self) { i in
                        let line = lines[i]
                        if line.hasPrefix("## ") {
                            Text(line.dropFirst(3)).font(.headline).padding(.top, 10).accessibilityAddTraits(.isHeader)
                        } else {
                            Text(LocalizedStringKey(line.hasPrefix("- ") ? "\u{2022} " + line.dropFirst(2) : line))
                        }
                    }
                }
                .frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity).padding()
            }
            .navigationTitle("Privacy policy").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(.blue)
    }
}
