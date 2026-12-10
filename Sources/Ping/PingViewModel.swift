import Combine
import Foundation

struct PingLine: Identifiable {
    enum Kind {
        case info, reply, failure
    }

    let id = UUID()
    let kind: Kind
    /// Wall-clock time of the event, captured when the line is created.
    let date = Date()
    /// Rendered at display time, so switching language also updates existing lines.
    let text: (Language) -> String

    /// The line with a timestamp prefix, for logs and clipboard export.
    func renderedText(language: Language) -> String {
        "[\(PingLine.timestampFormatter.string(from: date))] " + text(language)
    }

    /// Shared formatter so exported lines use the same timestamp format.
    static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
}

struct PingOptions {
    static let payloadSizeRange = 0...ICMPPinger.maxPayloadSize
    static let ttlRange = 1...255
    static let timeoutRange: ClosedRange<Double> = 0.1...60
    static let intervalRange: ClosedRange<Double> = 0.1...60

    /// ICMP payload bytes, excluding the 8-byte ICMP header (same as `ping -s`).
    var payloadSize = 56
    var ttl = 64
    var timeout: TimeInterval = 2
    var interval: TimeInterval = 1
    /// Fire a system notification once loss reaches this percentage; 0 disables alerts.
    var alertLossPercent: Double = 0

    var clamped: PingOptions {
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
struct PingStats {
    private(set) var sent = 0
    private(set) var received = 0
    private(set) var min = Double.infinity
    private(set) var max = 0.0
    private var sum = 0.0
    private var sumOfSquares = 0.0

    var lost: Int { sent - received }

    /// Packet loss as a percentage, nil before anything is sent.
    var lossPercent: Double? {
        sent > 0 ? Double(lost) / Double(sent) * 100 : nil
    }

    /// Round-trip times in milliseconds, nil until a reply arrives.
    var rtt: (min: Double, avg: Double, max: Double, stddev: Double)? {
        guard received > 0 else { return nil }
        let n = Double(received)
        let avg = sum / n
        let variance = Swift.max(0, sumOfSquares / n - avg * avg)
        return (min, avg, max, variance.squareRoot())
    }

    mutating func addReply(_ rtt: Double) {
        sent += 1
        received += 1
        min = Swift.min(min, rtt)
        max = Swift.max(max, rtt)
        sum += rtt
        sumOfSquares += rtt * rtt
    }

    mutating func addLoss() {
        sent += 1
    }
}

/// Owns the tabs: one `PingSession` per target, all started and stopped together.
@MainActor
final class PingViewModel: ObservableObject {
    /// Upper bound so a runaway tab list can't exhaust resources.
    static let maxSessions = 16

    @Published private(set) var sessions: [PingSession] = []
    /// TabView selection binding; the methods below keep it consistent.
    @Published var selectedID: PingSession.ID?

    @Published var count = 4
    @Published var isContinuous = false
    @Published var options = PingOptions()
    @Published private(set) var isRunning = false
    /// Bumped by every start and stop. A session start queued for an older run
    /// must not begin pinging once Stop has been pressed.
    private var runToken = 0
    /// Forwards each session's target edits to this model. The window reads
    /// `target` for the tab titles and the Start button, but only observes the
    /// view model, so without this those would not refresh while typing.
    private var targetSubscriptions: [PingSession.ID: AnyCancellable] = [:]

    init() {
        addSession()
    }

    var canAddSession: Bool { !isRunning && sessions.count < Self.maxSessions }
    var canRemoveSession: Bool { sessions.count > 1 }
    var hasAnyTarget: Bool {
        sessions.contains { !$0.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func addSession() {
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

    func removeSession(_ id: PingSession.ID) {
        guard canRemoveSession,
              let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].stop()
        targetSubscriptions[id] = nil
        sessions.remove(at: index)
        if selectedID == id {
            selectedID = sessions[min(index, sessions.count - 1)].id
        }
    }

    func start() {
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

    func stop() {
        runToken += 1
        for session in sessions {
            session.stop()
        }
    }

    func clear() {
        guard !isRunning else { return }
        for session in sessions {
            session.clear()
        }
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}