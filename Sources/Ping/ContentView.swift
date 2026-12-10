import SwiftUI
#if SWIFT_PACKAGE
import PingCore
#endif

struct ContentView: View {
    @StateObject private var viewModel = PingViewModel()
    @AppStorage("appearance") private var appearance: Appearance = .system
    @AppStorage(Language.storageKey) private var language: Language = .systemDefault

    private let presets = ["1.1.1.1", "8.8.8.8", "apple.com", "google.com", "127.0.0.1", "::1"]

    var body: some View {
        let t = language.pick

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Stepper(
                    t("次数：", "Count: ") + (viewModel.isContinuous ? "∞" : "\(viewModel.count)"),
                    value: $viewModel.count,
                    in: 1...100
                )
                .disabled(viewModel.isRunning || viewModel.isContinuous)

                Toggle(t("持续", "Continuous"), isOn: $viewModel.isContinuous)
                    .toggleStyle(.checkbox)
                    .disabled(viewModel.isRunning)

                Spacer()

                Button(t("清空", "Clear")) { viewModel.clear() }
                    .disabled(viewModel.isRunning)

                if viewModel.isRunning {
                    Button(t("停止", "Stop")) { viewModel.stop() }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button(t("开始", "Start")) { viewModel.start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!viewModel.hasAnyTarget)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    optionField(t("包大小", "Size"), value: $viewModel.options.payloadSize,
                                in: PingOptions.payloadSizeRange, step: 8, unit: t("字节", "bytes"),
                                help: t("ICMP 数据部分的字节数，不含 8 字节 ICMP 头（同 ping -s）",
                                        "ICMP payload bytes, excluding the 8-byte ICMP header (same as ping -s)"))
                    optionField("TTL", value: $viewModel.options.ttl,
                                in: PingOptions.ttlRange, step: 1, unit: t("跳", "hops"),
                                help: t("IP 生存时间，经过这么多跳路由后丢弃",
                                        "IP time to live: the packet is dropped after this many router hops"))
                }
                GridRow {
                    optionField(t("超时", "Timeout"), value: $viewModel.options.timeout,
                                in: PingOptions.timeoutRange, step: 0.5, unit: t("秒", "s"),
                                help: t("等待单个回复的最长时间", "How long to wait for each reply"))
                    optionField(t("间隔", "Interval"), value: $viewModel.options.interval,
                                in: PingOptions.intervalRange, step: 0.5, unit: t("秒", "s"),
                                help: t("两次发送之间的间隔", "Time between sending packets"))
                    Button(t("恢复默认", "Reset")) { viewModel.options = PingOptions() }
                }
                GridRow {
                    optionField(t("告警丢包率", "Alert loss"), value: $viewModel.options.alertLossPercent,
                                in: 0...100, step: 5, unit: "%",
                                help: t("丢包率达到此百分比时发送系统通知（每次运行最多一次，至少发满 10 个包后才判断），0 表示关闭",
                                        "Send a system notification when loss reaches this percentage (once per run, only after at least 10 packets); 0 disables alerts"))
                    Spacer()
                }
            }
            .disabled(viewModel.isRunning)

            TabView(selection: $viewModel.selectedID) {
                ForEach(Array(viewModel.sessions.enumerated()), id: \.element.id) { index, session in
                    SessionView(session: session, language: language, presets: presets,
                                isLocked: viewModel.isRunning) {
                        viewModel.start()
                    }
                        .tabItem {
                            Text(session.target.isEmpty
                                 ? t("目标 \(index + 1)", "Target \(index + 1)")
                                 : session.target)
                                .lineLimit(1)
                        }
                        .tag(session.id)
                }
            }
        }
        .padding()
        .frame(minWidth: 700, minHeight: 380)
        .toolbar {
            ToolbarItemGroup {
                Button {
                    viewModel.addSession()
                } label: {
                    Label(t("添加目标", "Add target"), systemImage: "plus")
                }
                .help(t("添加一个目标标签页", "Add a target tab"))
                .disabled(!viewModel.canAddSession)

                Button {
                    if let id = viewModel.selectedID {
                        viewModel.removeSession(id)
                    }
                } label: {
                    Label(t("移除目标", "Remove target"), systemImage: "minus")
                }
                .help(t("移除当前目标标签页", "Remove the current target tab"))
                .disabled(!viewModel.canRemoveSession)

                Picker(t("语言", "Language"), selection: $language) {
                    ForEach(Language.allCases) { option in
                        Text(option.name)
                    }
                }
                .pickerStyle(.segmented)
                .help(t("界面语言", "Interface language"))

                Picker(t("配色", "Appearance"), selection: $appearance) {
                    ForEach(Appearance.allCases) { option in
                        Label(option.title(in: language), systemImage: option.symbol)
                            .help(option.title(in: language))
                    }
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
            }
        }
        .onAppear { appearance.apply() }
        .onChange(of: appearance) { $0.apply() }
    }

    // Live clamping, without breaking typing: values above the maximum are
    // clamped as soon as they are typed (the final value can only be the
    // maximum anyway), while values below the minimum are clamped on submit.
    // Clamping the minimum live would break typing "0.5": the intermediate
    // "0" is below the 0.1 minimum and would be rewritten to "0.1" first.
    // `start()` still clamps everything as a final safety net.
    private func optionField(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>,
                             step: Int, unit: String, help: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .frame(width: 60, alignment: .leading)
            TextField(title, value: value, format: .number.grouping(.never))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 70)
                .onChange(of: value.wrappedValue) { newValue in
                    if newValue > range.upperBound { value.wrappedValue = range.upperBound }
                }
                .onSubmit { value.wrappedValue = min(max(value.wrappedValue, range.lowerBound), range.upperBound) }
            Stepper(title, value: value, in: range, step: step)
                .labelsHidden()
            Text(unit)
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
        }
        .help(help)
    }

    private func optionField(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>,
                             step: Double, unit: String, help: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .frame(width: 60, alignment: .leading)
            TextField(title, value: value, format: .number.precision(.fractionLength(0...2)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 70)
                .onChange(of: value.wrappedValue) { newValue in
                    if newValue > range.upperBound { value.wrappedValue = range.upperBound }
                }
                .onSubmit { value.wrappedValue = min(max(value.wrappedValue, range.lowerBound), range.upperBound) }
            Stepper(title, value: value, in: range, step: step)
                .labelsHidden()
            Text(unit)
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
        }
        .help(help)
    }
}