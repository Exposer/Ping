import SwiftUI
#if SWIFT_PACKAGE
import PingCore
#endif

/// Live counters and round-trip statistics shown along the bottom of the window.
struct StatusBar: View {
    let stats: PingStats
    let language: Language

    var body: some View {
        let t = language.pick
        let rtt = stats.rtt

        // Long round-trip times (slow links, long timeouts) can make one row
        // wider than the smallest window. Stack the round-trip statistics under
        // the counters then, rather than clipping the last one.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                counters(t)
                Divider()
                    .frame(height: 12)
                roundTrips(rtt, t)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 14) {
                    counters(t)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 14) {
                    roundTrips(rtt, t)
                    Spacer(minLength: 0)
                }
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder
    private func counters(_ t: (String, String) -> String) -> some View {
        item(t("发送", "Sent"), "\(stats.sent)")
        item(t("接收", "Received"), "\(stats.received)")
        item(t("丢失", "Lost"), "\(stats.lost)", highlight: stats.lost > 0)
        item(t("丢包率", "Loss"), stats.lossPercent.map { String(format: "%.1f%%", $0) } ?? "—",
             highlight: stats.lost > 0)
    }

    @ViewBuilder
    private func roundTrips(_ rtt: (min: Double, avg: Double, max: Double, stddev: Double)?,
                            _ t: (String, String) -> String) -> some View {
        item(t("最小", "Min"), milliseconds(rtt?.min))
        item(t("平均", "Avg"), milliseconds(rtt?.avg))
        item(t("最大", "Max"), milliseconds(rtt?.max))
        item(t("标准差", "StdDev"), milliseconds(rtt?.stddev))
    }

    private func item(_ title: String, _ value: String, highlight: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
                .monospacedDigit()
                .foregroundStyle(highlight ? Color.red : Color.primary)
        }
    }

    private func milliseconds(_ value: Double?) -> String {
        value.map { String(format: "%.2f ms", $0) } ?? "—"
    }
}
