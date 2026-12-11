import Combine
import Foundation

public struct PingLine: Identifiable {
    public enum Kind {
        case info, reply, failure
    }

    public let id = UUID()
    public let kind: Kind
    /// Wall-clock time of the event, captured when the line is created.
    public let date = Date()
    /// Rendered at display time, so switching language also updates existing lines.
    public let text: (Language) -> String

    /// The line with a timestamp prefix, for logs and clipboard export.
    public func renderedText(language: Language) -> String {
        "[\(PingLine.timestampString(from: date))] " + text(language)
    }

    /// Formats a timestamp with the shared formatter. `DateFormatter` is
    /// not thread-safe, so every use goes through this lock; `renderedText`
    /// can be called from export paths that are not on the main actor.
    public static func timestampString(from date: Date) -> String {
        timestampFormatterLock.lock()
        defer { timestampFormatterLock.unlock() }
        return timestampFormatter.string(from: date)
    }

    private static let timestampFormatterLock = NSLock()
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
}

public struct PingOptions: Sendable {
    public static let payloadSizeRange = 0...ICMPPinger.maxPayloadSize
    public static let ttlRange = 1...255
    public static let timeoutRange: ClosedRange<Double> = 0.1...60
    public static let intervalRange: ClosedRange<Double> = 0.1...60

    /// ICMP payload bytes, excluding the 8-byte ICMP header (same as `ping -s`).
    public var payloadSize = 56
    public var ttl = 64
    public var timeout: TimeInterval = 2
    public var interval: TimeInterval = 1
    /// Fire a system notification once loss reaches this percentage; 0 disables alerts.
    /// The alert also waits for at least 10 packets (see PingSession).
    public var alertLossPercent: Double = 0

    public init() {}

    public init(payloadSize: Int, ttl: Int, timeout: TimeInterval, interval: TimeInterval, alertLossPercent: Double) {
        self.payloadSize = payloadSize
        self.ttl = ttl
        self.timeout = timeout
        self.interval = interval
        self.alertLossPercent = alertLossPercent
    }

    public var clamped: PingOptions {
        PingOptions(
            payloadSize: payloadSize.clamped(to: Self.payloadSizeRange),
            ttl: ttl.clamped(to: Self.ttlRange),
            timeout: timeout.clamped(to: Self.timeoutRange),
            interval: interval.clamped(to: Self.intervalRange),
            alertLossPercent: alertLossPercent.clamped(to: 0...100)
        )
    }
}

/// Running round-trip statistics, so continuous mode doesn't keep every reply around.
public struct PingStats {
    public private(set) var sent = 0
    public private(set) var received = 0
    public private(set) var min = Double.infinity
    public private(set) var max = 0.0
    /// Running mean, maintained by Welford's method.
    private var mean = 0.0
    /// Welford's M2 accumulator: sum of squared deviations from the running
    /// mean. Kept instead of a sum of squares, whose difference of two large
    /// numbers loses precision over long continuous runs.
    private var m2 = 0.0

    public init() {}

    public var lost: Int { sent - received }

    /// Packet loss as a percentage, nil before anything is sent.
    public var lossPercent: Double? {
        sent > 0 ? Double(lost) / Double(sent) * 100 : nil
    }

    /// Round-trip times in milliseconds, nil until a reply arrives.
    /// `stddev` is the *population* standard deviation (variance divides by
    /// n, not n-1), matching the `stddev` column printed by the system
    /// `ping`. Do not compare it directly with a sample standard deviation.
    public var rtt: (min: Double, avg: Double, max: Double, stddev: Double)? {
        guard received > 0 else { return nil }
        let variance = Swift.max(0, m2 / Double(received))
        return (min, mean, max, variance.squareRoot())
    }

    public mutating func addReply(_ rtt: Double) {
        sent += 1
        received += 1
        min = Swift.min(min, rtt)
        max = Swift.max(max, rtt)
        let delta = rtt - mean
        mean += delta / Double(received)
        m2 += delta * (rtt - mean)
    }

    public mutating func addLoss() {
        sent += 1
    }
}

/// Owns the tabs: one `PingSession` per target, all started and stopped together.
@MainActor
public final class PingViewModel: ObservableObject {
    /// Upper bound so a runaway tab list can't exhaust resources.
    public static let maxSessions = 16

    @Published public private(set) var sessions: [PingSession] = []
    /// TabView selection binding; the methods below keep it consistent.
    @Published public var selectedID: PingSession.ID?

    @Published public var count = 4
    @Published public var isContinuous = false
    @Published public var options = PingOptions()
    @Published public private(set) var isRunning = false
    /// Bumped by every start and stop. A session start queued for an older run
    /// must not begin pinging once Stop has been pressed.
    private var runToken = 0
    /// Forwards each session's target edits to this model. The window reads
    /// `target` for the tab titles and the Start button, but only observes the
    /// view model, so without this those would not refresh while typing.
    private var targetSubscriptions: [PingSession.ID: AnyCancellable] = [:]

    public init() {
        addSession()
    }

    public var canAddSession: Bool { !isRunning && sessions.count < Self.maxSessions }
    /// Removing a tab is also disabled while running, matching add: a tab
    /// removed mid-run would stop its session while the run group is still
    /// waiting for it, and the selected-tab bookkeeping would race the run.
    public var canRemoveSession: Bool { !isRunning && sessions.count > 1 }
    public var hasAnyTarget: Bool {
        sessions.contains { !$0.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public func addSession() {
        guard canAddSession else { return }
        let session = PingSession()
        // Only `target`, not the whole session: forwarding every output line
        // would re-render the window (and every tab) for each ping.
        targetSubscriptions[session.id] = session.$target
            .dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
        sessions.append(session)
        selectedID = session.id
    }

    public func removeSession(_ id: PingSession.ID) {
        guard canRemoveSession,
              let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].stop()
        targetSubscriptions[id] = nil
        sessions.remove(at: index)
        if selectedID == id {
            selectedID = sessions[min(index, sessions.count - 1)].id
        }
    }

    public func start() {
        guard !isRunning, hasAnyTarget else { return }

        options = options.clamped
        let limit = isContinuous ? nil : count
        let options = self.options
        isRunning = true
        runToken += 1
        let token = runToken

        Task {
            await withTaskGroup(of: Void.self) { group in
                for session in sessions {
                    group.addTask {
                        await self.runSession(session, options: options, limit: limit, token: token)
                    }
                }
            }
            isRunning = false
        }
    }

    /// Starts a session for the run identified by `token`, unless that run has
    /// already been stopped or the session has been removed meanwhile: the
    /// group's tasks can begin after the user pressed Stop or closed a tab.
    private func runSession(_ session: PingSession, options: PingOptions, limit: Int?,
                            token: Int) async {
        guard runToken == token, sessions.contains(where: { $0 === session }) else { return }
        await session.start(options: options, limit: limit)
    }

    public func stop() {
        runToken += 1
        for session in sessions {
            session.stop()
        }
    }

    public func clear() {
        guard !isRunning else { return }
        for session in sessions {
            session.clear()
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
