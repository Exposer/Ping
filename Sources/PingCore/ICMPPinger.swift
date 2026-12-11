#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

// RFC 3542 constants: <netinet6/in6.h> hides these behind __APPLE_USE_RFC_3542,
// which SwiftPM does not define, so Swift cannot see them. Values from the macOS SDK.
private let ipv6RecvHopLimitOpt: Int32 = 37  // IPV6_RECVHOPLIMIT
private let ipv6HopLimitCmsg: Int32 = 47     // IPV6_3542HOPLIMIT (IPV6_HOPLIMIT)

public struct PingReply {
    public let sequence: Int
    public let bytes: Int
    /// Hop limit / TTL of the reply, if the kernel reported it.
    /// IPv4 always reports it; IPv6 reports it only when the hop-limit
    /// ancillary data arrives, otherwise this is nil and the UI omits it.
    public let ttl: Int?
    /// Round-trip time in milliseconds.
    public let rtt: Double
}

public enum PingError: LocalizedError {
    case resolveFailed(String)
    case socketFailed(Int32)
    case sendFailed(Int32)
    case sendPartial(sent: Int, expected: Int)
    case receiveFailed(Int32)
    case timeout
    case timeExceeded(from: String)
    case unreachable(from: String, code: UInt8)
    case packetTooBig(from: String, mtu: UInt32?)
    case payloadTooLarge(max: Int)

    public var errorDescription: String? {
        message(in: .current)
    }

    public func message(in language: Language) -> String {
        let t = language.pick
        switch self {
        case .resolveFailed(let host):
            return t("无法解析主机：\(host)", "Cannot resolve host: \(host)")
        case .socketFailed(let code):
            return t("创建 ICMP socket 失败：", "Failed to create ICMP socket: ") + String(cString: strerror(code))
        case .sendFailed(let code):
            return t("发送失败：", "Send failed: ") + String(cString: strerror(code))
        case .sendPartial(let sent, let expected):
            return t("只发送了 \(sent)/\(expected) 字节", "Only sent \(sent) of \(expected) bytes")
        case .receiveFailed(let code):
            return t("接收失败：", "Receive failed: ") + String(cString: strerror(code))
        case .timeout:
            return t("请求超时", "Request timeout")
        case .timeExceeded(let from):
            return t("TTL 耗尽（来自 \(from)）", "Time to live exceeded (from \(from))")
        case .unreachable(let from, let code):
            return t("目标不可达（来自 \(from)，code \(code)）", "Destination unreachable (from \(from), code \(code))")
        case .packetTooBig(let from, let mtu):
            if let mtu {
                return t("数据包过大（来自 \(from)，MTU \(mtu)）", "Packet too big (from \(from), MTU \(mtu))")
            }
            return t("数据包过大（来自 \(from)）", "Packet too big (from \(from))")
        case .payloadTooLarge(let max):
            return t("包大小超过该地址族上限 \(max) 字节", "Payload exceeds this address family's limit of \(max) bytes")
        }
    }
}

/// One resolved address, IPv4 or IPv6. `getaddrinfo` can return several;
/// the pinger tries them in order until one yields a working socket.
enum ResolvedAddress {
    case v4(sockaddr_in)
    case v6(sockaddr_in6)

    var family: Int32 {
        switch self {
        case .v4: return AF_INET
        case .v6: return AF_INET6
        }
    }

    var isIPv6: Bool {
        if case .v6 = self { return true }
        return false
    }
}

/// Sends ICMP Echo Requests over an unprivileged SOCK_DGRAM socket.
/// IPv4 uses IPPROTO_ICMP, IPv6 uses IPPROTO_ICMPV6, so no root and no
/// extra permissions are needed for either family.
/// `ping` blocks, so call it off the main thread. Its request and receive
/// buffers are reused in place, so a pinger must be used by one ping at a time.
/// Cancelling the task it runs in makes it throw `CancellationError` promptly.
public final class ICMPPinger: @unchecked Sendable {
    /// Largest payload an IPv4 datagram can carry after the 20-byte IP and 8-byte ICMP headers.
    public static let maxPayloadSize = 65_507
    /// Largest payload an IPv6 datagram can carry: the 16-bit IPv6 payload
    /// length caps the whole packet at 65,535 bytes, minus the 40-byte IPv6
    /// header and the 8-byte ICMPv6 header.
    public static let maxPayloadSizeIPv6 = 65_487
    /// Longest single wait for a reply, in milliseconds, before checking for cancellation again.
    private static let cancellationCheckInterval: Int32 = 100

    public let host: String
    public let ipAddress: String
    public var isIPv6: Bool { resolved.isIPv6 }

    private let resolved: ResolvedAddress
    private let fd: Int32
    // Internal (not private) so @testable tests can build fake replies
    // with this pinger's identifier and inject them into `receiveBuffer`.
    let identifier = UInt16.random(in: 1...UInt16.max)
    /// Echo request with the payload filled in; each ping only rewrites the
    /// sequence bytes and checksum instead of rebuilding the whole packet.
    /// For IPv6 the checksum stays zero: the kernel fills the ICMPv6
    /// pseudo-header checksum for SOCK_DGRAM sockets.
    var request: [UInt8]
    /// Sum of all 16-bit words of `request` with sequence zeroed and the
    /// checksum field zeroed, computed once at init (zero for IPv6, whose
    /// checksum the kernel fills in). Only the sequence word changes between
    /// pings of a run, so each IPv4 checksum is an O(1) adjustment of this
    /// sum instead of re-summing up to 64KB of payload per packet.
    private var baseSum: UInt32
    /// Reused receive buffer: largest reply plus room for the IP header.
    var receiveBuffer: [UInt8]

    public init(host: String, ttl: Int, payloadSize: Int) throws {
        self.host = host
        let candidates = try Self.resolveAll(host)
        var lastErrno: Int32 = ENOENT
        var chosen: ResolvedAddress?
        var chosenFd: Int32 = -1
        var skippedIPv6ForPayload = false

        for candidate in candidates {
            // A too-large payload only rules out IPv6 candidates; a later
            // IPv4 candidate may still work, so skip instead of throwing.
            if candidate.isIPv6, payloadSize > Self.maxPayloadSizeIPv6 {
                skippedIPv6ForPayload = true
                continue
            }
            let proto: Int32 = candidate.isIPv6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP
            let fd = socket(candidate.family, SOCK_DGRAM, proto)
            guard fd >= 0 else { lastErrno = errno; continue }

            var ok = true
            if candidate.isIPv6 {
                var hops = Int32(ttl)
                if setsockopt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, &hops,
                              socklen_t(MemoryLayout<Int32>.size)) != 0 { ok = false }
                // Ask for the hop limit as ancillary data, so replies can
                // report it. Best effort: failure here must not kill the socket.
                if ok {
                    var recvHops: Int32 = 1
                    setsockopt(fd, IPPROTO_IPV6, ipv6RecvHopLimitOpt, &recvHops,
                               socklen_t(MemoryLayout<Int32>.size))
                }
            } else {
                var ttlValue = Int32(ttl)
                if setsockopt(fd, IPPROTO_IP, IP_TTL, &ttlValue,
                              socklen_t(MemoryLayout<Int32>.size)) != 0 { ok = false }
            }
            guard ok else { lastErrno = errno; close(fd); continue }

            // Buffer sizes are pure optimization: a refused request must not kill
            // an otherwise working socket.
            var bufferSize = Int32(Self.maxPayloadSize + 8 + 60)
            setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &bufferSize, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &bufferSize, socklen_t(MemoryLayout<Int32>.size))

            chosen = candidate
            chosenFd = fd
            break
        }

        guard let chosen, chosenFd >= 0 else {
            if skippedIPv6ForPayload, !candidates.contains(where: { !$0.isIPv6 }) {
                throw PingError.payloadTooLarge(max: Self.maxPayloadSizeIPv6)
            }
            throw PingError.socketFailed(lastErrno)
        }
        self.resolved = chosen
        self.fd = chosenFd
        self.ipAddress = Self.string(from: chosen)

        let built = Self.makeEchoRequest(identifier: identifier, sequence: 0,
                                         payloadSize: payloadSize, isIPv6: chosen.isIPv6)
        request = built.packet
        baseSum = built.baseSum
        receiveBuffer = [UInt8](repeating: 0, count: 8 + payloadSize + 60)
    }

    deinit {
        close(fd)
    }

    public func ping(sequence: UInt16, timeout: TimeInterval) throws -> PingReply {
        if resolved.isIPv6 {
            // Checksum stays zero for IPv6 (see the property comment above).
            request[6] = UInt8(sequence >> 8)
            request[7] = UInt8(sequence & 0xFF)
        } else {
            request[2] = 0
            request[3] = 0 // The checksum field must be zero while summing.
            request[6] = UInt8(sequence >> 8)
            request[7] = UInt8(sequence & 0xFF)
            let sum = Self.fold(baseSum &+ UInt32(sequence))
            request[2] = UInt8(sum >> 8)
            request[3] = UInt8(sum & 0xFF)
        }

        let start = DispatchTime.now()

        let sent: Int = {
            switch resolved {
            case .v4(var target):
                return withUnsafePointer(to: &target) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, request, request.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            case .v6(var target):
                return withUnsafePointer(to: &target) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, request, request.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                    }
                }
            }
        }()
        // Distinguish a failed send (-1, errno is meaningful) from a partial
        // send (0..<count, errno may be stale or 0, so it must not be reported
        // as the cause).
        if sent < 0 { throw PingError.sendFailed(errno) }
        guard sent == request.count else {
            throw PingError.sendPartial(sent: sent, expected: request.count)
        }

        let deadline = start.uptimeNanoseconds + UInt64(timeout * 1_000_000_000)

        while true {
            // Cancellation can't interrupt poll, so wait in short slices and check in between.
            if Task.isCancelled { throw CancellationError() }

            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { throw PingError.timeout }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remaining = Int32((deadline - now) / 1_000_000) + 1
            let ready = poll(&pfd, 1, min(remaining, Self.cancellationCheckInterval))
            if ready < 0 {
                if errno == EINTR { continue }
                throw PingError.receiveFailed(errno)
            }
            if ready == 0 { continue }

            let count: Int
            var sourceString = ""
            var hopLimit: Int?
            if resolved.isIPv6 {
                let received = receiveIPv6()
                count = received.count
                sourceString = received.sourceString
                hopLimit = received.hopLimit
                if count < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    throw PingError.receiveFailed(errno)
                }
            } else {
                var source = sockaddr_in()
                var sourceLength = socklen_t(MemoryLayout<sockaddr_in>.size)
                count = receiveBuffer.withUnsafeMutableBufferPointer { receive in
                    withUnsafeMutablePointer(to: &source) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            recvfrom(fd, receive.baseAddress, receive.count, 0, $0, &sourceLength)
                        }
                    }
                }
                if count < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    throw PingError.receiveFailed(errno)
                }
                sourceString = Self.string(from: source.sin_addr)
            }

            if resolved.isIPv6 {
                guard let reply = parseIPv6(count: count, hopLimit: hopLimit,
                                            sourceString: sourceString,
                                            sequence: sequence, start: start) else { continue }
                switch reply {
                case .reply(let value): return value
                case .error(let error): throw error
                case .ignore: continue
                }
            } else {
                guard let reply = parseIPv4(count: count, sourceString: sourceString,
                                            sequence: sequence, start: start) else { continue }
                switch reply {
                case .reply(let value): return value
                case .error(let error): throw error
                case .ignore: continue
                }
            }
        }
    }

    // MARK: - Parsing (internal so tests can exercise it via @testable)

    enum ParseOutcome {
        case reply(PingReply)
        case error(PingError)
        case ignore
    }

    /// Parses one received datagram for IPv4. Returns nil when the packet is
    /// not ours / not parseable and the loop should keep waiting.
    func parseIPv4(count: Int, sourceString: String, sequence: UInt16,
                   start: DispatchTime) -> ParseOutcome? {
        // macOS delivers the IPv4 header in front of the ICMP message.
        var offset = 0
        var ttl = 0
        if count >= 20, receiveBuffer[0] >> 4 == 4 {
            let headerLength = Int(receiveBuffer[0] & 0x0F) * 4
            // An IHL below the 20-byte minimum header is malformed; ignore
            // the packet instead of parsing ICMP at the wrong offset.
            guard headerLength >= 20 else { return .ignore }
            offset = headerLength
            ttl = Int(receiveBuffer[8])
        }
        guard count - offset >= 8 else { return .ignore }

        let type = receiveBuffer[offset]
        switch type {
        case 0: // Echo Reply
            // Concurrent pingers pick identifiers at random and two can
            // collide; only accept replies that actually came from the host
            // we pinged.
            guard receiveBuffer[offset + 1] == 0,
                  sourceString == ipAddress,
                  readID(receiveBuffer, at: offset),
                  readSequence(receiveBuffer, at: offset) == sequence else { return .ignore }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
            return .reply(PingReply(
                sequence: Int(sequence),
                bytes: count - offset,
                ttl: ttl,
                rtt: Double(elapsed) / 1_000_000
            ))

        case 3, 11: // Destination Unreachable, Time Exceeded
            // These quote the original IP header plus the first 8 bytes of our request.
            let inner = offset + 8
            guard count >= inner + 20, receiveBuffer[inner] >> 4 == 4 else { return .ignore }
            let innerHeaderLength = Int(receiveBuffer[inner] & 0x0F) * 4
            guard innerHeaderLength >= 20,
                  count >= inner + innerHeaderLength + 8,
                  receiveBuffer[inner + 9] == 1, // ICMP
                  isIPv4Target(at: inner + 16)
            else { return .ignore }

            let quoted = inner + innerHeaderLength
            guard receiveBuffer[quoted] == 8, receiveBuffer[quoted + 1] == 0,
                  readID(receiveBuffer, at: quoted), readSequence(receiveBuffer, at: quoted) == sequence
            else { return .ignore }

            if type == 11 { return .error(.timeExceeded(from: sourceString)) }
            return .error(.unreachable(from: sourceString, code: receiveBuffer[offset + 1]))

        default:
            return .ignore
        }
    }

    /// Parses one received datagram for IPv6. Unlike IPv4, the kernel does
    /// not prepend an IPv6 header: the buffer starts at the ICMPv6 message.
    func parseIPv6(count: Int, hopLimit: Int?, sourceString: String,
                   sequence: UInt16, start: DispatchTime) -> ParseOutcome? {
        guard count >= 8 else { return .ignore }
        let offset = 0
        let type = receiveBuffer[offset]
        switch type {
        case 129: // Echo Reply
            guard receiveBuffer[offset + 1] == 0,
                  sourceString == ipAddress,
                  readID(receiveBuffer, at: offset),
                  readSequence(receiveBuffer, at: offset) == sequence else { return .ignore }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
            return .reply(PingReply(
                sequence: Int(sequence),
                bytes: count - offset,
                ttl: hopLimit,
                rtt: Double(elapsed) / 1_000_000
            ))

        case 1, 2, 3: // Destination Unreachable, Packet Too Big, Time Exceeded
            // These quote the original IPv6 header (40 bytes) plus the first
            // 8 bytes of our request.
            let inner = offset + 8
            guard count >= inner + 40, receiveBuffer[inner] >> 4 == 6 else { return .ignore }
            guard receiveBuffer[inner + 6] == 58, // Next Header: ICMPv6
                  isIPv6Target(at: inner + 24)
            else { return .ignore }

            let quoted = inner + 40
            guard count >= quoted + 8,
                  receiveBuffer[quoted] == 128, receiveBuffer[quoted + 1] == 0,
                  readID(receiveBuffer, at: quoted), readSequence(receiveBuffer, at: quoted) == sequence
            else { return .ignore }

            if type == 3 { return .error(.timeExceeded(from: sourceString)) }
            if type == 2 {
                let mtu = count >= offset + 8
                    ? (UInt32(receiveBuffer[offset + 4]) << 24
                        | UInt32(receiveBuffer[offset + 5]) << 16
                        | UInt32(receiveBuffer[offset + 6]) << 8
                        | UInt32(receiveBuffer[offset + 7]))
                    : nil
                return .error(.packetTooBig(from: sourceString, mtu: mtu))
            }
            return .error(.unreachable(from: sourceString, code: receiveBuffer[offset + 1]))

        default:
            return .ignore
        }
    }

    private func isIPv4Target(at offset: Int) -> Bool {
        guard case .v4(let target) = resolved else { return false }
        return readIPv4Address(receiveBuffer, at: offset) == UInt32(bigEndian: target.sin_addr.s_addr)
    }

    private func isIPv6Target(at offset: Int) -> Bool {
        guard case .v6(let target) = resolved else { return false }
        let targetBytes = Self.ipv6AddressBytes(target.sin6_addr)
        for i in 0..<16 {
            guard offset + i < receiveBuffer.count,
                  receiveBuffer[offset + i] == targetBytes[i] else { return false }
        }
        return true
    }

    /// Receives one IPv6 datagram with `recvmsg`, so the hop limit can be
    /// read from ancillary data. Returns the byte count (negative on error),
    /// the source as a string, and the hop limit when the kernel supplied it.
    private func receiveIPv6() -> (count: Int, sourceString: String, hopLimit: Int?) {
        var source = sockaddr_in6()
        var hopLimit: Int? = nil
        var control = [UInt8](repeating: 0, count: 64)
        let count = receiveBuffer.withUnsafeMutableBufferPointer { receive in
            control.withUnsafeMutableBufferPointer { controlPtr in
                var iov = iovec(iov_base: receive.baseAddress, iov_len: receive.count)
                return withUnsafeMutablePointer(to: &iov) { iovPtr in
                    withUnsafeMutablePointer(to: &source) { sourcePtr in
                        var msg = msghdr()
                        msg.msg_name = UnsafeMutableRawPointer(sourcePtr)
                        msg.msg_namelen = socklen_t(MemoryLayout<sockaddr_in6>.size)
                        msg.msg_iov = iovPtr
                        msg.msg_iovlen = 1
                        msg.msg_control = controlPtr.baseAddress.map { UnsafeMutableRawPointer($0) }
                        msg.msg_controllen = socklen_t(controlPtr.count)
                        msg.msg_flags = 0
                        let n = recvmsg(fd, &msg, 0)
                        if n >= 0 {
                            hopLimit = Self.hopLimit(from: controlPtr, length: Int(msg.msg_controllen))
                        }
                        return n
                    }
                }
            }
        }
        let sourceString = count >= 0 ? Self.string(from: source.sin6_addr) : ""
        return (count, sourceString, hopLimit)
    }

    /// Extracts IPV6_HOPLIMIT from a `recvmsg` control buffer, if present.
    /// Best effort: any malformed control data simply yields nil.
    static func hopLimit(from control: UnsafeMutableBufferPointer<UInt8>, length: Int) -> Int? {
        var offset = 0
        while offset + MemoryLayout<cmsghdr>.size <= length {
            let header = control.withUnsafeBytes { $0.load(fromByteOffset: offset, as: cmsghdr.self) }
            let len = Int(header.cmsg_len)
            guard len >= MemoryLayout<cmsghdr>.size, offset + len <= length else { break }
            if header.cmsg_level == IPPROTO_IPV6 && header.cmsg_type == ipv6HopLimitCmsg {
                let dataOffset = offset + ((MemoryLayout<cmsghdr>.size + 7) & ~7)
                guard dataOffset + MemoryLayout<Int32>.size <= offset + len else { return nil }
                let value = control.withUnsafeBytes { $0.load(fromByteOffset: dataOffset, as: Int32.self) }
                return Int(value)
            }
            offset += (len + 7) & ~7
        }
        return nil
    }

    // MARK: - Helpers (internal so tests can exercise them via @testable)

    func readID(_ buffer: [UInt8], at offset: Int) -> Bool {
        (UInt16(buffer[offset + 4]) << 8 | UInt16(buffer[offset + 5])) == identifier
    }

    func readSequence(_ buffer: [UInt8], at offset: Int) -> UInt16 {
        UInt16(buffer[offset + 6]) << 8 | UInt16(buffer[offset + 7])
    }

    func readIPv4Address(_ buffer: [UInt8], at offset: Int) -> UInt32 {
        UInt32(buffer[offset]) << 24
            | UInt32(buffer[offset + 1]) << 16
            | UInt32(buffer[offset + 2]) << 8
            | UInt32(buffer[offset + 3])
    }

    static func makeEchoRequest(identifier: UInt16, sequence: UInt16,
                                 payloadSize: Int, isIPv6: Bool = false) -> (packet: [UInt8], baseSum: UInt32) {
        var packet = [UInt8](repeating: 0, count: 8 + payloadSize)
        packet[0] = isIPv6 ? 128 : 8 // Echo Request
        packet[4] = UInt8(identifier >> 8)
        packet[5] = UInt8(identifier & 0xFF)
        packet[6] = UInt8(sequence >> 8)
        packet[7] = UInt8(sequence & 0xFF)
        for i in 0..<payloadSize {
            packet[8 + i] = UInt8(truncatingIfNeeded: i)
        }
        if isIPv6 {
            // Checksum stays zero; the kernel fills it (see above).
            return (packet, 0)
        }
        // Summed before the checksum field is written, which is what lets
        // `ping` adjust it by the sequence word alone later on.
        let baseSum = Self.wordSum(packet)
        let sum = Self.fold(baseSum)
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(sum & 0xFF)
        return (packet, baseSum)
    }

    /// Unfolded sum of all 16-bit big-endian words of `data`.
    static func wordSum(_ data: [UInt8]) -> UInt32 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < data.count {
            sum += UInt32(data[i]) << 8 | UInt32(data[i + 1])
            i += 2
        }
        if i < data.count {
            sum += UInt32(data[i]) << 8
        }
        return sum
    }

    /// Folds a word sum into the final ones-complement checksum.
    static func fold(_ value: UInt32) -> UInt16 {
        var sum = value
        while sum >> 16 != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return ~UInt16(sum)
    }

    static func checksum(_ data: [UInt8]) -> UInt16 {
        fold(wordSum(data))
    }

    static func string(from address: in_addr) -> String {
        var addr = address
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &addr, &buffer, socklen_t(buffer.count))
        return String(cString: buffer)
    }

    static func string(from address: in6_addr) -> String {
        var addr = address
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        inet_ntop(AF_INET6, &addr, &buffer, socklen_t(buffer.count))
        return String(cString: buffer)
    }

    static func string(from resolved: ResolvedAddress) -> String {
        switch resolved {
        case .v4(let addr): return string(from: addr.sin_addr)
        case .v6(let addr): return string(from: addr.sin6_addr)
        }
    }

    static func ipv6AddressBytes(_ address: in6_addr) -> [UInt8] {
        withUnsafeBytes(of: address) { Array($0) }
    }

    /// Resolves a host to every address `getaddrinfo` returns, IPv4 and
    /// IPv6, in the order the system returns them. Callers try each in turn.
    static func resolveAll(_ host: String) throws -> [ResolvedAddress] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM

        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let info = result else {
            throw PingError.resolveFailed(host)
        }
        defer { freeaddrinfo(info) }

        var out: [ResolvedAddress] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = info
        while let node = cursor {
            if let addr = node.pointee.ai_addr {
                switch node.pointee.ai_family {
                case AF_INET:
                    let v4 = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    out.append(.v4(v4))
                case AF_INET6:
                    let v6 = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                    out.append(.v6(v6))
                default:
                    break
                }
            }
            cursor = node.pointee.ai_next
        }
        guard !out.isEmpty else { throw PingError.resolveFailed(host) }
        return out
    }
}
