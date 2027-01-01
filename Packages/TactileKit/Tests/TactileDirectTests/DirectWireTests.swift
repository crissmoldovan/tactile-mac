import CoreGraphics
import Darwin
import DirectPeer
import XCTest
@testable import TactileDirect

final class DirectWireTests: XCTestCase {
    func testWaitingAndWakeStayOrderedAcrossSplitReads() throws {
        var wire = Wire()
        let waiting = try Wire.encode(.waitingForPanel)
        let wake = try Wire.encode(.end(.panelReady))
        XCTAssertTrue(try wire.append(Data(waiting.dropLast())).isEmpty)
        let messages = try wire.append(Data(waiting.suffix(1)) + wake)
        XCTAssertEqual(messages.count, 2)
        guard case .waitingForPanel = messages.first, case .end(.panelReady) = messages.last else {
            return XCTFail("The subscription must precede the wake")
        }
    }

    func testUnavailableWindowSlowsBothEndsAndWakesBetweenTicks() {
        var client = DirectHeartbeat(setup: false, now: 0)
        var service = client
        let foreground = client
        for i in 0..<50 {
            let t = Double(i) * 2
            XCTAssertEqual(service.intervalMS, 100)
            XCTAssertTrue(service.receiveAvailability(false, sent: t, at: t + 0.01))
            XCTAssertEqual(client.intervalMS, 100, "Client must wait for the echo")
            XCTAssertTrue(client.receiveAvailability(false, sent: t + 0.01, at: t + 0.02))
            for peer in [service, client] {
                XCTAssertEqual(peer.intervalMS, 1000)
                XCTAssertEqual(peer.tolerance, 3)
                XCTAssertFalse(peer.current(at: t + 3.1))
            }
            XCTAssertTrue(service.receive(t + 1, at: t + 1.05))
            XCTAssertTrue(client.receive(t + 1, at: t + 1.06))
            client.requestedReturn()
            XCTAssertTrue(client.awaitingEcho)
            XCTAssertTrue(service.receiveAvailability(true, sent: t + 1.8, at: t + 1.81))
            XCTAssertTrue(client.receiveAvailability(true, sent: t + 1.81, at: t + 1.82))
            XCTAssertFalse(client.awaitingEcho)
            XCTAssertFalse(service.canCarryFrames)
            XCTAssertFalse(client.canCarryFrames)
            XCTAssertTrue(service.receive(t + 1.82, at: t + 1.83))
            XCTAssertTrue(client.receive(t + 1.83, at: t + 1.84))
            for peer in [service, client, foreground] {
                XCTAssertTrue(peer.canCarryFrames)
                XCTAssertEqual(peer.intervalMS, 100)
                XCTAssertEqual(peer.tolerance, 0.3)
                XCTAssertFalse(peer.current(at: t + 2.15))
            }
        }
    }

    func testDelayedRedrawWaitsForFreshPulseBeforeDelivering() {
        for delay in [0.24, 0.45, 1.2] {
            var service = DirectHeartbeat(setup: false, now: 0)
            var client = service
            XCTAssertTrue(service.receiveAvailability(false, sent: 0, at: 0.01))
            XCTAssertTrue(client.receiveAvailability(false, sent: 0.01, at: 0.02))
            client.requestedReturn()
            let accepted = 0.1 + delay
            let drawn = accepted + delay
            XCTAssertTrue(service.receiveAvailability(true, sent: 0.1, at: accepted))
            XCTAssertTrue(service.current(at: drawn))
            XCTAssertFalse(service.canCarryFrames)
            XCTAssertTrue(client.awaitingEcho)
            XCTAssertTrue(client.receiveAvailability(true, sent: accepted, at: drawn))
            XCTAssertFalse(client.awaitingEcho)
            XCTAssertTrue(client.receive(accepted, at: drawn))
            XCTAssertFalse(client.canCarryFrames)
            XCTAssertTrue(service.receive(drawn, at: drawn + 0.01))
            XCTAssertTrue(service.canCarryFrames)
            XCTAssertTrue(client.receive(drawn + 0.01, at: drawn + 0.02))
            XCTAssertTrue(client.canCarryFrames)
            XCTAssertFalse(service.current(at: drawn + 0.32))
            XCTAssertFalse(client.current(at: drawn + 0.33))
        }
    }

    func testSecondWithdrawalWhileReturningAndUnansweredReturn() {
        var client = DirectHeartbeat(setup: false, now: 0)
        client.requestedReturn()
        client.requestedReturn()
        XCTAssertTrue(client.receiveAvailability(false, sent: 0, at: 0.01))
        XCTAssertTrue(client.receiveAvailability(true, sent: 0.02, at: 0.03))
        XCTAssertTrue(client.awaitingEcho)
        XCTAssertTrue(client.receiveAvailability(false, sent: 0.04, at: 0.05))
        XCTAssertFalse(client.returning)
        XCTAssertFalse(client.canCarryFrames)
        XCTAssertTrue(client.receiveAvailability(true, sent: 0.06, at: 0.07))
        XCTAssertFalse(client.awaitingEcho)
        XCTAssertTrue(client.receive(0.08, at: 1.1))
        XCTAssertFalse(client.canCarryFrames)
        XCTAssertFalse(client.current(at: 3.08))
    }

    func testInvalidReturnCannotEnableDeliveryOrExtendADeadSession() {
        var beat = DirectHeartbeat(setup: true, now: 1)
        XCTAssertFalse(beat.receiveAvailability(false, sent: 1, at: 1))
        beat.registering()
        XCTAssertFalse(beat.receiveAvailability(true, sent: 1, at: 1))
        XCTAssertTrue(beat.receiveAvailability(false, sent: 1, at: 1.01))
        XCTAssertFalse(beat.receiveAvailability(false, sent: 1.1, at: 1.11))
        XCTAssertFalse(beat.receiveAvailability(true, sent: 0.2, at: 3.5))
        XCTAssertFalse(beat.receiveAvailability(true, sent: 2.1, at: 2))
        XCTAssertFalse(beat.receiveAvailability(true, sent: 4.1, at: 4.11))
        XCTAssertTrue(beat.unavailable)
    }

    @MainActor
    func testFinalReasonsRemainVerifiableAfterSenderStopsReading() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(String(UUID().uuidString.prefix(12)), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("s").path
        let listener = TDOpen(path, 1)
        guard listener >= 0 else { return XCTFail("Could not open private test listener") }
        defer { TDUnlink(path, listener); close(listener) }
        var closed: [XCTestExpectation] = []
        var watchers: [DispatchSourceRead] = []
        defer { for watcher in watchers { watcher.cancel() } }
        for reason in [DirectEnd.firstTouch, .rejected, .busy, .focus, .stopped] {
            let data = try Wire.encode(.end(reason))
            let client = TDOpen(path, 0)
            guard client >= 0 else { return XCTFail("Could not connect local test socket") }
            let watcher = DispatchSource.makeReadSource(fileDescriptor: client, queue: .main)
            watcher.setCancelHandler { close(client) }
            watchers.append(watcher)
            defer { watcher.resume() }
            let server = TDAccept(listener)
            guard server >= 0 else { return XCTFail("Could not accept local test socket") }
            let closer = DirectSocketClose()
            var token = audit_token_t()
            XCTAssertEqual(TDPeer(client, &token), getpid())
            let before = withUnsafeBytes(of: token) { Data($0) }
            let sent = data.withUnsafeBytes { Darwin.send(server, $0.baseAddress, $0.count, 0) == $0.count }
            let setup = reason == .firstTouch || reason == .rejected
            if sent { closer.closeDelay = DirectHeartbeat(setup: setup, now: 0).tolerance }
            closer.readerCancelled(server)
            XCTAssertTrue(sent)

            var bytes = [UInt8](repeating: 0, count: data.count)
            let count = Darwin.recv(client, &bytes, bytes.count, 0)
            XCTAssertEqual(count, data.count)
            XCTAssertEqual(TDPeer(client, &token), getpid())
            XCTAssertEqual(withUnsafeBytes(of: token) { Data($0) }, before)
            var wire = Wire()
            let messages = try wire.append(Data(bytes))
            guard case .end(let received) = messages.first else { return XCTFail("Lost final reason") }
            XCTAssertEqual(received, reason)
            let eof = expectation(description: "Peer closes after sending \(reason)")
            closed.append(eof)
            watcher.setEventHandler {
                watcher.cancel()
                var byte: UInt8 = 0
                XCTAssertEqual(Darwin.recv(client, &byte, 1, 0), 0)
                eof.fulfill()
            }
        }
        await fulfillment(of: closed, timeout: 5)
    }

    @MainActor
    func testUnsentEndDoesNotDelayDescriptorClose() {
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { return XCTFail("socketpair") }
        defer { close(sockets[1]) }
        DirectSocketClose().readerCancelled(sockets[0])
        var byte: UInt8 = 0
        XCTAssertEqual(Darwin.recv(sockets[1], &byte, 1, MSG_DONTWAIT), 0)
    }

    func testUnknownEndReasonTerminatesWithoutLosingPrecedingPacket() throws {
        let envelope = Data(#"{"version":1,"message":{"end":{"_0":"futureReason"}}}"#.utf8)
        var wire = Wire()
        var data = try Wire.encode(.heartbeat(7))
        data.append(contentsOf: [0, 0, 0, UInt8(envelope.count)])
        data.append(envelope)
        let messages = try wire.append(data)
        guard messages.count == 2, case .heartbeat(7) = messages[0],
              case .end(.invalid) = messages[1] else { return XCTFail("Unknown end reason") }
        XCTAssertThrowsError(try JSONDecoder().decode(DirectEnd.self, from: Data("7".utf8)))
    }

    func testApprovalStallAllowanceEndsBeforeContacts() {
        var beat = DirectHeartbeat(setup: true, now: 1)
        XCTAssertEqual(beat.tolerance, 2)
        XCTAssertTrue(beat.receive(1.1, at: 1.85))
        XCTAssertFalse(beat.receive(2.1, at: 2))
        XCTAssertFalse(beat.current(at: 3.9))
        beat.registering()
        XCTAssertEqual(beat.tolerance, 0.3)
        XCTAssertTrue(beat.current(at: 2))
        XCTAssertFalse(beat.receive(1.5, at: 2))
        XCTAssertFalse(beat.current(at: 2.16))
        XCTAssertFalse(DirectHeartbeat(setup: false, now: 1).current(at: 1.31))
    }

    func testLocalTestProcessCannotImpersonateTheService() throws {
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { return XCTFail("socketpair") }
        defer {
            close(sockets[0])
            close(sockets[1])
        }
        let expected = try AppIdentity.tactile()
        XCTAssertThrowsError(try expected.authenticate(sockets[0]))
    }

    func testSplitAndJoinedMessages() throws {
        let first = try Wire.encode(.heartbeat(2))
        let second = try Wire.encode(.end(.focus))
        for cut in 0..<first.count {
            var parser = Wire()
            XCTAssertTrue(try parser.append(first.prefix(cut)).isEmpty)
            let messages = try parser.append(first.dropFirst(cut) + second)
            guard messages.count == 2, case .heartbeat(2) = messages[0],
                  case .end(.focus) = messages[1] else { return XCTFail("Framing lost") }
        }
    }

    func testMalformedSizeVersionAndContents() throws {
        let payload = try JSONEncoder().encode(Wire.Envelope(version: 2, message: .heartbeat(0)))
        for bytes in [Data([0,0,0,0]), Data([0,1,0,1]), Data([0,0,0,1,0]),
                      Data([0,0,0,UInt8(payload.count)]) + payload] {
            var parser = Wire()
            XCTAssertThrowsError(try parser.append(bytes))
        }
    }

    func testSessionAndLocationChecks() throws {
        let a = DirectSource(touchscreen: UUID(), display: 1)
        let b = DirectSource(touchscreen: a.touchscreen, display: 1)
        var r = DirectReceiver(source: a)
        for (source, x) in [(a, -0.5), (a, 1.1), (a, Double.nan), (b, 0.1)] {
            let frame = DirectFrame(source: source, number: 1, time: 1,
                                    points: [DirectPoint(id: 1, position: CGPoint(x: x, y: 0))])
            XCTAssertThrowsError(try r.receive(frame, now: 1))
        }
    }
}
