import SwiftUI

/// One target tab: target field, output lines, and its own statistics bar.
struct SessionView: View {
    @ObservedObject var session: PingSession
    let language: Language
    let presets: [String]
    /// Called when the target field is submitted (Return), same as the Start button.
    let onSubmit: () -> Void

    var body: some View {
        let t = language.pick

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField(t("IP 或域名", "IP or hostname"), text: $session.target)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(onSubmit)
                    .disabled(session.isRunning)

                Menu(t("常用", "Presets")) {
                    ForEach(presets, id: \.self) { preset in
                        Button(preset) { session.target = preset }
                    }
                }
                .fixedSize()
                .disabled(session.isRunning)
            }

            ScrollViewReader { proxy in
                List(session.lines) { line in
                    Text(line.text(language))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(color(for: line.kind))
                        .textSelection(.enabled)
                        .id(line.id)
                }
                // Observe the last line's id, not the count: once `lines` hits its
                // cap the count stops changing, so a count-based trigger would stop
                // auto-scrolling in long continuous runs.
                .onChange(of: session.lines.last?.id) { _ in
                    if let last = session.lines.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            .overlay {
                if session.lines.isEmpty {
                    Text(t("输入目标后点击「开始」", "Enter a target and click Start"))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StatusBar(stats: session.stats, language: language)
        }
    }

    private func color(for kind: PingLine.Kind) -> Color {
        switch kind {
        case .info: return .primary
        case .reply: return .green
        case .failure: return .red
        }
    }
}