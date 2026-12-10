import Foundation
@preconcurrency import UserNotifications

/// One target's ping run: its own socket, output lines, and statistics.
@MainActor
public final class PingSession: ObservableObject, Identifiable {
    public let id = UUID()

    @Published public var target = ""
    @Published public private(set) var lines: [PingLine] = []
    @Published public private(set) var isRunning = false
    /// Live statistics for the current (or last) run.
    @Published public private(set) var stats = PingStats()

    /// Oldest lines are dropped beyond this, so continuous mode stays responsive.
    private let maxLines = 1000
    /// Trim in chunks instead of one line at a time: `removeFirst` shifts
    /// the whole array, so trimming one line per ping is O(n) per ping.
    /// Trimming 256 lines at once, only after overshooting by that much,
    /// amortises the shift to O(n/256) per ping.
    private let trimChunk = 256
    private var task: Task<Void, Never>?

    public init() {}

    /// Pings `limit` times, or until stopped when `limit` is nil.
    /// Returns immediately (without touching state) when the target is empty
    /// or this session is already running.
    public func start(options: PingOptions, limit: Int?) async {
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

    public func stop() {
        task?.cancel()
    }

    public func clear() {
        guard !isRunning else { return }
        lines = []
        stats = PingStats()
    }

    // MARK: - Private

    private func run(host: String, limit: Int?, options: PingOptions) async {
        let pinger: ICMPPinger
        do {
            pinger = try await makePinger(host: host, options: options)
        } catch is CancellationError {
            // Stopped before anything was sent: no PING header, no summary.
            return
        } catch {
            append(.failure) { describe(error, in: $0) }
            return
        }

        if Task.isCancelled { return }

        // Ask for notification permission before the first alert can fire, not when
        // one does: the prompt would otherwise delay the alert, and a grant given
        // after the run ended would post it late.
        if options.alertLossPercent > 0 { LossNotifier.requestAuthorization() }

        append(.info, "PING \(host) (\(pinger.ipAddress)): \(options.payloadSize) data bytes, ttl \(options.ttl)")

        var seq = 0
        // Fire the loss notification at most once per run.
        var alerted = false
        var alertTask: Task<Void, Never>?

        func checkAlert() {
            // Require a minimum sample before alerting: 1 sent / 1 lost is
            // 100% loss, which would fire even a 50% threshold on the very
            // first packet. Waiting for 10 packets keeps the alert meaningful
            // without delaying it noticeably in continuous mode.
            guard !alerted, options.alertLossPercent > 0, stats.sent >= 10,
                  let loss = stats.lossPercent, loss >= options.alertLossPercent else { return }
            alerted = true
            alertTask = LossNotifier.post(host: host, loss: loss)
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

            // Stopped while waiting for this reply: the packet was already sent,
            // so it counts as lost, the way ping's own summary reports it.
            if case .failure(let error) = result, error is CancellationError {
                stats.addLoss()
                checkAlert()
                break
            }

            switch result {
            case .success(let reply):
                stats.addReply(reply.rtt)
                // IPv6 may not report a hop limit; omit the ttl segment
                // then instead of printing a misleading ttl=0.
                if let ttl = reply.ttl {
                    append(.reply, String(
                        format: "%d bytes from %@: icmp_seq=%d ttl=%d time=%.3f ms",
                        reply.bytes, pinger.ipAddress, Int(sequence), ttl, reply.rtt
                    ))
                } else {
                    append(.reply, String(
                        format: "%d bytes from %@: icmp_seq=%d time=%.3f ms",
                        reply.bytes, pinger.ipAddress, Int(sequence), reply.rtt
                    ))
                }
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

        alertTask?.cancel()
        appendSummary(host: host)
    }

    /// Creates the pinger off the main thread. Resolving a hostname
    /// (`getaddrinfo`) can block for many seconds and can't be interrupted, so
    /// on Stop this returns at once with `CancellationError` and lets the
    /// resolve finish in the background, its result discarded. Otherwise Stop
    /// would appear to do nothing until DNS gave up.
    private func makePinger(host: String, options: PingOptions) async throws -> ICMPPinger {
        let gate = ResumeOnce<ICMPPinger>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                DispatchQueue.global(qos: .userInitiated).async {
                    gate.resume(with: Result {
                        try ICMPPinger(host: host, ttl: options.ttl, payloadSize: options.payloadSize)
                    })
                }
            }
        } onCancel: {
            gate.resume(with: .failure(CancellationError()))
        }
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
        if lines.count > maxLines + trimChunk {
            lines.removeFirst(lines.count - maxLines)
        }
    }
}

/// Loss alert notifications.
@MainActor
private enum LossNotifier {
    private static var authorizationTask: Task<Bool, Never>?
    private static var isAuthorized: Bool?

    /// Asks for notification permission once, when a run with alerts enabled
    /// starts. A denied prompt simply stays silent. Unbundled runs (plain
    /// `swift run`) have no notification center and skip alerts entirely.
    static func requestAuthorization() {
        // A cached denial is re-checked on the next request (at the next run's
        // start, before any alert can fire): the user may have granted permission
        // in System Settings since. A cached grant is kept, so the fast path in
        // `post` stays synchronous; if it was revoked, delivery simply fails
        // silently, exactly like a denial.
        guard Bundle.main.bundleIdentifier != nil,
              authorizationTask == nil, isAuthorized != true else { return }
        isAuthorized = nil
        authorizationTask = Task {
            defer { authorizationTask = nil }
            do {
                let granted = try await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound])
                isAuthorized = granted
                return granted
            } catch {
                isAuthorized = false
                return false
            }
        }
    }

    static func post(host: String, loss: Double) -> Task<Void, Never>? {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        requestAuthorization()

        let t = Language.current.pick
        let content = UNMutableNotificationContent()
        content.title = t("Ping 告警", "Ping alert")
        content.body = "\(host): " + String(format: t("%.1f%% 丢包", "%.1f%% packet loss"), loss)
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()

        if let isAuthorized {
            if isAuthorized { center.add(request, withCompletionHandler: nil) }
            return nil
        }

        guard let authorizationTask else { return nil }
        return Task {
            guard await authorizationTask.value, !Task.isCancelled else { return }
            try? await center.add(request)
        }
    }
}

/// Resumes a continuation exactly once, whichever comes first: the result or a
/// cancellation. Cancellation can also arrive before the continuation exists
/// (the task was already cancelled); the result is then held until `install`.
private final class ResumeOnce<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var pending: Result<Value, Error>?
    private var finished = false

    func install(_ continuation: CheckedContinuation<Value, Error>) {
        lock.lock()
        if let pending {
            finished = true
            self.pending = nil
            lock.unlock()
            continuation.resume(with: pending)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(with result: Result<Value, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        guard let continuation else {
            // Not installed yet: keep the first outcome for `install`.
            if pending == nil { pending = result }
            lock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
    }
}

private func describe(_ error: Error, in language: Language) -> String {
    (error as? PingError)?.message(in: language) ?? error.localizedDescription
}