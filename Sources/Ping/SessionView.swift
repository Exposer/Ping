import SwiftUI
import AppKit
import UniformTypeIdentifiers
#if SWIFT_PACKAGE
import PingCore
#endif

/// One target tab: target field, output lines, and its own statistics bar.
struct SessionView: View {
    @ObservedObject var session: PingSession
    let language: Language
    let presets: [String]
    /// True while any tab is running. A tab whose target was empty when the run
    /// started isn't part of it, so a target entered there would sit idle.
    let isLocked: Bool
    /// Called when the target field is submitted (Return), same as the Start button.
    let onSubmit: () -> Void

    @State private var copied = false
    /// Identifies the latest copy, so an earlier copy's reset timer can't
    /// clear a newer copy's checkmark early.
    @State private var copyToken = UUID()
    /// Whether to keep scrolling to the latest line. The bottom sentinel
    /// below sets this: it is visible only while the user is at the bottom,
    /// so scrolling up to read history pauses auto-scroll, and scrolling
    /// back down (or tapping "回到最新") resumes it.
    @State private var followLatest = true

    var body: some View {
        let t = language.pick

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField(t("IP 或域名", "IP or hostname"), text: $session.target)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(onSubmit)
                    .disabled(isLocked || session.isRunning)

                Menu(t("常用", "Presets")) {
                    ForEach(presets, id: \.self) { preset in
                        Button(preset) { session.target = preset }
                    }
                }
                .fixedSize()
                .disabled(isLocked || session.isRunning)

                Button(action: copyAll) {
                    Label(t("复制全部", "Copy all"),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .help(t("把本标签页的全部输出复制到剪贴板", "Copy all output of this tab to the clipboard"))
                .disabled(session.lines.isEmpty)

                Button(action: saveLog) {
                    Label(t("保存", "Save"), systemImage: "square.and.arrow.down")
                }
                .help(t("把本标签页的全部输出保存为文本文件", "Save all output of this tab to a text file"))
                .disabled(session.lines.isEmpty)
            }

            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    List {
                        ForEach(session.lines) { line in
                            Text(line.text(language))
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(color(for: line.kind))
                                .textSelection(.enabled)
                                .id(line.id)
                        }
                        // Bottom sentinel: visible only at the bottom of the
                        // list, so its appearance tracks whether the user is
                        // following the latest output.
                        Color.clear
                            .frame(height: 1)
                            .id("bottom")
                            .onAppear { followLatest = true }
                            .onDisappear { followLatest = false }
                    }
                    // Observe the last line's id, not the count: once `lines` hits its
                    // cap the count stops changing, so a count-based trigger would stop
                    // auto-scrolling in long continuous runs.
                    .onChange(of: session.lines.last?.id) { _ in
                        guard followLatest, !session.lines.isEmpty else { return }
                        // 滚到最后一行下方的底部标记。滚到最后一行本身会把标记留在可见区域外,
                        // 标记消失后 followLatest 变成 false,之后的输出就不再跟随。
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }

                    if !followLatest, !session.lines.isEmpty {
                        Button(t("回到最新", "Jump to latest")) {
                            followLatest = true
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.bar)
                        .clipShape(Capsule())
                        .padding(12)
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

    // MARK: - Export

    /// All output lines rendered in the current language, one per line.
    /// Each line carries a timestamp: the on-screen text omits times, so an
    /// exported log would otherwise have no timing information.
    private var plainText: String {
        session.lines.map { $0.renderedText(language: language) }.joined(separator: "\n")
    }

    private func copyAll() {
        let text = plainText
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        copied = true
        copyToken = UUID()
        let token = copyToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if token == copyToken { copied = false }
        }
    }

    private func saveLog() {
        let t = language.pick
        let text = plainText
        guard !text.isEmpty else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.plainText]
        panel.nameFieldStringValue = "ping-\(safeFileName(session.target)).txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            let alert = NSAlert()
            alert.messageText = t("保存失败", "Save failed")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// Target text made safe for a filename (macOS forbids `:` and `/`, and
    /// control characters would corrupt the name).
    private func safeFileName(_ target: String) -> String {
        let scalars = target.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && scalar != ":" && scalar != "/"
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Cap the length: a pasted target longer than the filesystem's
        // filename limit would make the save fail outright.
        let capped = String(cleaned.prefix(50))
        return capped.isEmpty ? "log" : capped
    }

    private func color(for kind: PingLine.Kind) -> Color {
        switch kind {
        case .info: return .primary
        case .reply: return .green
        case .failure: return .red
        }
    }
}