import Foundation
@preconcurrency import UserNotifications

/// One target's ping run: its own socket, output lines, and statistics.
@MainActor
final class PingSession: ObservableObject, Identifiable {
    let id = UUID()

    @Published var target = ""
    @Published private(set) var lines: [PingLine] = []
    @Published private(set) var isRunning = false
    /// Live statistics for the current (or last) run.
    @Published private(set) var stats = PingStats()

    /// Oldest lines are dropped beyond this, so continuous mode stays responsive.
    private let maxLines = 1000
    private var task: Task<Void, Never>?

    /// Pings `limit` times, or until stopped when `limit` is nil.
    /// Returns immediately (without touching state) when the target is empty
    /// or this session is already running.
    func start(options: PingOptions, limit: Int?) async {
        let host = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isRunning, !host.isEmpty else { return }

        lines = []
        stats = PingStats()
        isRunning = true

        let task = Task {
            await run(host: host, limit: limit, options: options)
        }
        self.task = task
        await task.value
        self.task = nil
        isRunning = false
    }

    func stop() {
        task?.cancel()
    }

    func clear() {
        guard !isRunning else { return }
        lines = []
        stats = PingStats()
    }

    // MARK: - Private

    private func run(host: String, limit: Int?, options: PingOptions) async {
        let pinger: ICMPPinger
        do {
            pinger = try await Task.detached {
                try ICMPPinger(host: host, ttl: options.ttl, payloadSize: options.payloadSize)
            }.value
        } catch {
            append(.failure) { describe(error, in: $0) }
            return
        }

        // Resolving a hostname can block for seconds and ignore cancellation; if Stop
        // arrived while that was happening, don't print a PING header for a run that
        // never sent anything.
        if Task.isCancelled { return }

        append(.info, "PING \(host) (\(pinger.ipAddress)): \(options.payloadSize) data bytes, ttl \(options.ttl)")

        var seq = 0
        // Fire the loss notification at most once per run.
        var alerted = false

        func checkAlert() {
            guard !alerted, options.alertLossPercent > 0,
                  let loss = stats.lossPercent, loss >= options.alertLossPercent else { return }
            alerted = true
            notifyLoss(host: host, loss: loss)
        }

        while limit.map({ seq < $0 }) ?? true {
            if Task.isCancelled { break }

            let sequence = UInt16(truncatingIfNeeded: seq)
            let started = DispatchTime.now()
            let ping = Task.detached {
                Result {
                    try pinger.ping(sequence: sequence, timeout: options.timeout)
                }
            }
            // A detached task doesn't inherit cancellation, so pass Stop on to it.
            let result = await withTaskCancellationHandler {
                await ping.value
            } onCancel: {
                ping.cancel()
            }

            // Stopped while waiting for this reply: don't count it as lost.
            if case .failure(let error) = result, error is CancellationError { break }

            switch result {
            case .success(let reply):
                stats.addReply(reply.rtt)
                append(.reply, String(
                    format: "%d bytes from %@: icmp_seq=%d ttl=%d time=%.3f ms",
                    reply.bytes, pinger.ipAddress, Int(sequence), reply.ttl, reply.rtt
                ))
            case .failure(let error):
                stats.addLoss()
                // Show the sequence actually on the wire (UInt16), not the unbounded counter.
                append(.failure) { "icmp_seq=\(sequence)\($0.pick("：", ": "))\(describe(error, in: $0))" }
                checkAlert()
            }

            seq += 1
            if limit.map({ seq < $0 }) ?? true {
                // Errors such as "no route" or "TTL exceeded" return almost at once,
                // so pace by the time this ping really took, not by the timeout.
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000_000
                let wait = max(0, options.interval - elapsed)
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }

        appendSummary(host: host)
    }

    private func appendSummary(host: String) {
        guard let loss = stats.lossPercent else { return }
        append(.info, "--- \(host) ping statistics ---")
        append(.info, String(
            format: "%d packets transmitted, %d packets received, %.1f%% packet loss",
            stats.sent, stats.received, loss
        ))

        guard let rtt = stats.rtt else { return }
        append(.info, String(
            format: "round-trip min/avg/max/stddev = %.3f/%.3f/%.3f/%.3f ms",
            rtt.min, rtt.avg, rtt.max, rtt.stddev
        ))
    }

    /// Appends a line that reads the same in every language (ping-style output).
    private func append(_ kind: PingLine.Kind, _ text: String) {
        append(kind) { _ in text }
    }

    private func append(_ kind: PingLine.Kind, _ text: @escaping (Language) -> String) {
        lines.append(PingLine(kind: kind, text: text))
        if lines.count > maxLines {
            lines.removeFirst(lines.count - maxLines)
        }
    }

    /// Posts a system notification when loss crosses the configured threshold.
    /// Authorization is requested on first use; a denied prompt simply stays silent.
    private func notifyLoss(host: String, loss: Double) {
        let t = Language.current.pick
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = t("Ping 告警", "Ping alert")
            content.body = "\(host): " + String(format: t("%.1f%% 丢包", "%.1f%% packet loss"), loss)
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
        }
    }
}

private func describe(_ error: Error, in language: Language) -> String {
    (error as? PingError)?.message(in: language) ?? error.localizedDescription
}