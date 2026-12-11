@testable import PingCore
import XCTest

final class PingCoreTests: XCTestCase {

    // MARK: - Checksum

    func testChecksumKnownVectors() {
        // Echo request header + "abcd", checksum field zeroed.
        XCTAssertEqual(ICMPPinger.checksum([8, 0, 0, 0, 0x12, 0x34, 0, 1, 0x61, 0x62, 0x63, 0x64]), 0x2104)
        // Odd length: the last byte is padded on the low end.
        XCTAssertEqual(ICMPPinger.checksum([0x00, 0x01, 0xF2]), 0x0DFE)
        XCTAssertEqual(ICMPPinger.checksum([0x00, 0x01, 0xF2, 0x03, 0xF4, 0xF5, 0xF6, 0xF7]), 0x220D)
        // Empty input: the one's complement of zero.
        XCTAssertEqual(ICMPPinger.checksum([]), 0xFFFF)
    }

    func testChecksumOfValidPacketIsZero() {
        let packet = ICMPPinger.makeEchoRequest(identifier: 0x1234, sequence: 1, payloadSize: 4).packet
        XCTAssertEqual(ICMPPinger.checksum(packet), 0)
    }

    // MARK: - Echo request building

    func testMakeEchoRequestIPv4() {
        let packet = ICMPPinger.makeEchoRequest(identifier: 0x1234, sequence: 0x0007, payloadSize: 4).packet
        XCTAssertEqual(packet.count, 12)
        XCTAssertEqual(packet[0], 8) // Echo Request
        XCTAssertEqual(packet[1], 0)
        XCTAssertEqual(packet[4], 0x12)
        XCTAssertEqual(packet[5], 0x34)
        XCTAssertEqual(packet[6], 0x00)
        XCTAssertEqual(packet[7], 0x07)
        XCTAssertEqual(Array(packet[8...]), [0, 1, 2, 3])
        XCTAssertEqual(ICMPPinger.checksum(packet), 0)
    }

    func testMakeEchoRequestIPv6LeavesChecksumZero() {
        let packet = ICMPPinger.makeEchoRequest(identifier: 0x1234, sequence: 1, payloadSize: 4, isIPv6: true).packet
        XCTAssertEqual(packet[0], 128) // ICMPv6 Echo Request
        XCTAssertEqual(packet[2], 0)
        XCTAssertEqual(packet[3], 0)
    }

    func testReadSequence() throws {
        let pinger = try ICMPPinger(host: "127.0.0.1", ttl: 64, payloadSize: 56)
        let packet = ICMPPinger.makeEchoRequest(identifier: 1, sequence: 0xABCD, payloadSize: 0).packet
        XCTAssertEqual(pinger.readSequence(packet, at: 0), 0xABCD)
    }

    // MARK: - PingStats

    func testPingStatsEmpty() {
        var stats = PingStats()
        XCTAssertNil(stats.lossPercent)
        XCTAssertNil(stats.rtt)
        XCTAssertEqual(stats.lost, 0)
    }

    func testPingStatsReplies() throws {
        var stats = PingStats()
        stats.addReply(10)
        stats.addReply(20)
        stats.addReply(30)
        XCTAssertEqual(stats.sent, 3)
        XCTAssertEqual(stats.received, 3)
        XCTAssertEqual(stats.lossPercent ?? -1, 0, accuracy: 0.001)
        let rtt = try XCTUnwrap(stats.rtt)
        XCTAssertEqual(rtt.min, 10, accuracy: 0.001)
        XCTAssertEqual(rtt.avg, 20, accuracy: 0.001)
        XCTAssertEqual(rtt.max, 30, accuracy: 0.001)
        // Population stddev: sqrt(((10-20)^2 + 0 + (30-20)^2) / 3).
        XCTAssertEqual(rtt.stddev, 8.16496580927726, accuracy: 0.001)
    }

    func testPingStatsLoss() {
        var stats = PingStats()
        stats.addReply(10)
        stats.addLoss()
        stats.addLoss()
        stats.addLoss()
        XCTAssertEqual(stats.sent, 4)
        XCTAssertEqual(stats.received, 1)
        XCTAssertEqual(stats.lost, 3)
        XCTAssertEqual(stats.lossPercent ?? -1, 75, accuracy: 0.001)
    }

    // MARK: - PingOptions clamping

    func testPingOptionsClamped() {
        let options = PingOptions(payloadSize: 99_999, ttl: 0, timeout: 0.01, interval: 100, alertLossPercent: 150).clamped
        XCTAssertEqual(options.payloadSize, ICMPPinger.maxPayloadSize)
        XCTAssertEqual(options.ttl, 1)
        XCTAssertEqual(options.timeout, 0.1, accuracy: 0.001)
        XCTAssertEqual(options.interval, 60, accuracy: 0.001)
        XCTAssertEqual(options.alertLossPercent, 100, accuracy: 0.001)
    }

    // MARK: - IPv4 parsing

    func testParseIPv4EchoReply() throws {
        let pinger = try ICMPPinger(host: "127.0.0.1", ttl: 64, payloadSize: 4)
        let id = pinger.identifier
        // IPv4 header (20 bytes): version/IHL 0x45, TTL 64 at byte 8.
        var buffer: [UInt8] = [0x45, 0, 0, 32, 0, 0, 0, 0, 64, 1, 0, 0,
                               127, 0, 0, 1, 127, 0, 0, 1]
        // ICMP Echo Reply, id/seq matching, payload "abcd".
        buffer += [0, 0, 0, 0, UInt8(id >> 8), UInt8(id & 0xFF), 0, 7, 0x61, 0x62, 0x63, 0x64]
        pinger.receiveBuffer = buffer
        let outcome = try XCTUnwrap(pinger.parseIPv4(count: buffer.count, sourceString: "127.0.0.1",
                                                      sequence: 7, start: DispatchTime.now()))
        guard case .reply(let reply) = outcome else {
            return XCTFail("expected a reply, got \(outcome)")
        }
        XCTAssertEqual(reply.sequence, 7)
        XCTAssertEqual(reply.bytes, 12)
        XCTAssertEqual(reply.ttl, Optional(64))
    }

    func testParseIPv4IgnoresWrongSourceAndSequence() throws {
        let pinger = try ICMPPinger(host: "127.0.0.1", ttl: 64, payloadSize: 0)
        let id = pinger.identifier
        var buffer: [UInt8] = [0x45, 0, 0, 28, 0, 0, 0, 0, 64, 1, 0, 0,
                               127, 0, 0, 1, 127, 0, 0, 1]
        buffer += [0, 0, 0, 0, UInt8(id >> 8), UInt8(id & 0xFF), 0, 7]
        pinger.receiveBuffer = buffer

        // Wrong source address.
        let wrongSource = pinger.parseIPv4(count: buffer.count, sourceString: "8.8.8.8",
                                           sequence: 7, start: DispatchTime.now())
        guard case .ignore = try XCTUnwrap(wrongSource) else {
            return XCTFail("wrong source should be ignored")
        }
        // Wrong sequence.
        let wrongSeq = pinger.parseIPv4(count: buffer.count, sourceString: "127.0.0.1",
                                        sequence: 8, start: DispatchTime.now())
        guard case .ignore = try XCTUnwrap(wrongSeq) else {
            return XCTFail("wrong sequence should be ignored")
        }
    }

    func testParseIPv4DestinationUnreachable() throws {
        let pinger = try ICMPPinger(host: "127.0.0.1", ttl: 64, payloadSize: 0)
        let id = pinger.identifier
        // Outer IPv4 header.
        var buffer: [UInt8] = [0x45, 0, 0, 56, 0, 0, 0, 0, 64, 1, 0, 0,
                               127, 0, 0, 1, 127, 0, 0, 1]
        // ICMP Destination Unreachable, code 3 (port unreachable).
        buffer += [3, 3, 0, 0, 0, 0, 0, 0]
        // Quoted original IPv4 header: protocol 1 (ICMP), dest 127.0.0.1.
        buffer += [0x45, 0, 0, 28, 0, 0, 0, 0, 64, 1, 0, 0,
                   127, 0, 0, 1, 127, 0, 0, 1]
        // Quoted Echo Request with matching id/seq.
        buffer += [8, 0, 0, 0, UInt8(id >> 8), UInt8(id & 0xFF), 0, 7]
        pinger.receiveBuffer = buffer
        let outcome = try XCTUnwrap(pinger.parseIPv4(count: buffer.count, sourceString: "127.0.0.1",
                                                      sequence: 7, start: DispatchTime.now()))
        guard case .error(let error) = outcome,
              case .unreachable(let from, let code) = error else {
            return XCTFail("expected an unreachable error, got \(outcome)")
        }
        XCTAssertEqual(from, "127.0.0.1")
        XCTAssertEqual(code, 3)
    }

    // MARK: - IPv6 parsing

    func testParseIPv6EchoReply() throws {
        let pinger = try ICMPPinger(host: "::1", ttl: 64, payloadSize: 4)
        XCTAssertTrue(pinger.isIPv6)
        let id = pinger.identifier
        // No IPv6 header is delivered: the buffer starts at the ICMPv6 message.
        let buffer: [UInt8] = [129, 0, 0, 0, UInt8(id >> 8), UInt8(id & 0xFF), 0, 3,
                               0x61, 0x62, 0x63, 0x64]
        pinger.receiveBuffer = buffer
        let outcome = try XCTUnwrap(pinger.parseIPv6(count: buffer.count, hopLimit: 64,
                                                      sourceString: "::1", sequence: 3, start: DispatchTime.now()))
        guard case .reply(let reply) = outcome else {
            return XCTFail("expected a reply, got \(outcome)")
        }
        XCTAssertEqual(reply.sequence, 3)
        XCTAssertEqual(reply.bytes, 12)
        XCTAssertEqual(reply.ttl, Optional(64))
    }

    func testParseIPv6PacketTooBig() throws {
        let pinger = try ICMPPinger(host: "::1", ttl: 64, payloadSize: 0)
        let id = pinger.identifier
        // ICMPv6 Packet Too Big, MTU 1280 in bytes 4...7.
        var buffer: [UInt8] = [2, 0, 0, 0, 0x00, 0x00, 0x05, 0x00]
        // Quoted IPv6 header (40 bytes): version 6, next header 58 (ICMPv6),
        // destination ::1 in bytes 24...39.
        var inner: [UInt8] = [0x60, 0, 0, 0, 0, 0, 58, 64]
        inner += [UInt8](repeating: 0, count: 16) // source
        inner += [UInt8](repeating: 0, count: 15) + [1] // destination ::1
        buffer += inner
        // Quoted Echo Request with matching id/seq.
        buffer += [128, 0, 0, 0, UInt8(id >> 8), UInt8(id & 0xFF), 0, 5]
        pinger.receiveBuffer = buffer
        let outcome = try XCTUnwrap(pinger.parseIPv6(count: buffer.count, hopLimit: nil,
                                                      sourceString: "::1", sequence: 5, start: DispatchTime.now()))
        guard case .error(let error) = outcome,
              case .packetTooBig(let from, let mtu) = error else {
            return XCTFail("expected a packet-too-big error, got \(outcome)")
        }
        XCTAssertEqual(from, "::1")
        XCTAssertEqual(mtu, Optional(1280))
    }

    func testResolveAllReturnsIPv4AndIPv6() throws {
        let addresses = try ICMPPinger.resolveAll("localhost")
        XCTAssertFalse(addresses.isEmpty)
        // localhost should resolve to at least 127.0.0.1 on macOS.
        XCTAssertTrue(addresses.contains { !$0.isIPv6 })
    }

    // MARK: - Version / timestamps

    func testAppVersionIsSingleSource() {
        XCTAssertEqual(AppVersion.marketing, "1.3.0")
        XCTAssertEqual(AppVersion.build, "4")
        XCTAssertFalse(AppVersion.bundleIdentifier.isEmpty)
    }

    func testTimestampStringFormat() {
        let text = PingLine.timestampString(from: Date(timeIntervalSince1970: 0))
        // "HH:mm:ss.SSS" is 12 characters.
        XCTAssertEqual(text.count, 12)
        XCTAssertEqual(text[2], ":")
    }
}

private extension String {
    subscript(index: Int) -> Character {
        self[self.index(startIndex, offsetBy: index)]
    }
}
