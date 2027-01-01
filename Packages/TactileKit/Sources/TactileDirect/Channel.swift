import AppKit
import Darwin
import DirectPeer
import Foundation
import Security
import os

// Lifecycle stages only. Never log contacts, app identities, paths or audit tokens.
package let directLog = Logger(subsystem: "TactileDirect", category: "connection")

/// Presentation only. Neither label is an identifier or a permission.
package struct DirectAppLabel: Codable {
    package let name: String
    package let publisher: String

    package init?(name: String?, commonName: String?, team: String) {
        let prefix = "Developer ID Application: "
        let suffix = " (\(team))"
        guard let name, let commonName, commonName.hasPrefix(prefix), commonName.hasSuffix(suffix)
        else { return nil }
        let publisher = String(commonName.dropFirst(prefix.count).dropLast(suffix.count))
        func readable(_ value: String) -> Bool {
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                value.unicodeScalars.allSatisfy {
                    !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
                }
        }
        guard readable(name), readable(publisher) else { return nil }
        self.name = name
        self.publisher = publisher
    }

    fileprivate init?(fields: [String: Any], team: String) {
        guard let plist = fields[kSecCodeInfoPList as String] as? [String: Any],
              let certificates = fields[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else { return nil }
        var commonName: CFString?
        guard SecCertificateCopyCommonName(leaf, &commonName) == errSecSuccess else { return nil }
        self.init(name: (plist["CFBundleDisplayName"] ?? plist["CFBundleName"]) as? String,
                  commonName: commonName as String?, team: team)
    }
}

/// Untrusted input never supplies a code requirement. Only identifiers extracted
/// from the selected, validated application are used to build the peer pin.
package struct AppIdentity {
    package let identifier: String
    package let team: String
    private let requirement: SecRequirement

    package private(set) var label: DirectAppLabel?

    private init(identifier: String, team: String) throws {
        guard identifier.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil,
              team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else {
            throw DirectEnd.invalid
        }
        let text = """
        anchor apple generic and identifier "\(identifier)" and \
        certificate 1[field.1.2.840.113635.100.6.2.6] exists and \
        certificate leaf[field.1.2.840.113635.100.6.1.13] exists and \
        certificate leaf[subject.OU] = "\(team)"
        """
        var compiled: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &compiled) == errSecSuccess,
              let compiled else { throw DirectEnd.invalid }
        self.identifier = identifier
        self.team = team
        requirement = compiled
    }

    package init(application url: URL) throws {
        var code: SecStaticCode?
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let details = info as? [String: Any],
              let identifier = details[kSecCodeInfoIdentifier as String] as? String,
              let team = details[kSecCodeInfoTeamIdentifier as String] as? String else {
            throw DirectEnd.invalid
        }
        try self.init(identifier: identifier, team: team)
        let strict = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, strict, requirement) == errSecSuccess else {
            throw DirectEnd.invalid
        }
        label = DirectAppLabel(fields: details, team: team)
    }

    static func tactile() throws -> Self {
        try Self(identifier: "com.crissmoldovan.tactile", team: "75K3LTUM8A")
    }

    func authenticate(_ fd: Int32) throws -> (pid_t, Data, Data, DirectAppLabel?) {
        var token = audit_token_t()
        let pid = TDPeer(fd, &token)
        let bytes = withUnsafeBytes(of: token) { Data($0) }
        var guest: SecCode?
        let attributes = [kSecGuestAttributeAudit as String: bytes] as CFDictionary
        guard pid > 0 else {
            directLog.error("Peer refused: missing audit identity or different login")
            throw DirectEnd.invalid
        }
        directLog.notice("Peer identity read")
        let lookup = SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest)
        guard lookup == errSecSuccess, let guest else {
            directLog.error("Peer refused: code lookup status \(lookup, privacy: .public)")
            throw DirectEnd.invalid
        }
        let status = SecCodeCheckValidity(guest, [], requirement)
        guard status == errSecSuccess else {
            directLog.error("Peer refused: signing requirement status \(status, privacy: .public)")
            throw DirectEnd.invalid
        }
        // Pin the running code, including its exact signed build. Do not use
        // a hash supplied by the receiver or by a replacement on disk.
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopyStaticCode(guest, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any],
              let hash = fields[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty
        else { throw DirectEnd.invalid }
        directLog.notice("Peer identity accepted")
        return (pid, bytes, hash, DirectAppLabel(fields: fields, team: team))
    }
}

package enum DirectMessage: Codable {
    case setup(DirectSurface, interactive: Bool)
    case waitingForPanel
    case presentingApproval
    case approved
    case request(DirectSurface)
    case ready(DirectSource)
    case frame(DirectFrame)
    case availability(Bool, sent: TimeInterval)
    case interrupted(DirectEnd)
    case heartbeat(TimeInterval)
    case end(DirectEnd)
}

/// Four-byte network-order length, then a versioned JSON envelope.
struct Wire {
    struct Envelope: Codable {
        let version: Int
        let message: DirectMessage
    }
    static let maximum = 65_536
    private var buffer = Data()

    static func encode(_ message: DirectMessage) throws -> Data {
        let payload = try JSONEncoder().encode(Envelope(version: 1, message: message))
        guard payload.count <= maximum else { throw DirectEnd.invalid }
        var size = UInt32(payload.count).bigEndian
        return withUnsafeBytes(of: &size) { Data($0) } + payload
    }

    mutating func append(_ bytes: Data) throws -> [DirectMessage] {
        buffer.append(bytes)
        var messages = [DirectMessage]()
        while buffer.count >= 4 {
            let count = buffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard (1...Self.maximum).contains(count) else { throw DirectEnd.invalid }
            if buffer.count < count + 4 { break }
            let payload = buffer.dropFirst(4).prefix(count)
            let envelope = try JSONDecoder().decode(Envelope.self, from: payload)
            guard envelope.version == 1 else { throw DirectEnd.invalid }
            messages.append(envelope.message)
            buffer.removeFirst(count + 4)
        }
        return messages
    }
}

private enum Endpoint {
    static func directory(setup: Bool = false) throws -> String {
        let name = setup ? "tactile-setup-v1" : "tactile-direct-v1"
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(name).path
        if mkdir(path, 0o700) != 0 && errno != EEXIST {
            directLog.error("Local socket directory unavailable")
            throw DirectEnd.transport
        }
        var s = stat()
        guard lstat(path, &s) == 0, s.st_uid == geteuid(),
              s.st_mode & S_IFMT == S_IFDIR, s.st_mode & 0o077 == 0 else {
            directLog.error("Local socket directory refused: type, owner or permissions")
            throw DirectEnd.invalid
        }
        return path
    }
}

@MainActor
package final class DirectListener {
    private let read: DispatchSourceRead
    private var stopped = false

    package convenience init(identity: AppIdentity, connected: @escaping @MainActor (DirectChannel) -> Void) throws {
        try self.init(pinned: identity, connected: connected)
    }

    package convenience init(setupRequest: @escaping @MainActor (DirectChannel) -> Void) throws {
        try self.init(pinned: nil, connected: setupRequest)
    }

    private init(pinned: AppIdentity?, connected: @escaping @MainActor (DirectChannel) -> Void) throws {
        let directory = try Endpoint.directory(setup: pinned == nil)
        let path = directory + "/stream"
        let lock = open(directory, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY)
        guard lock >= 0 else { throw DirectEnd.transport }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { close(lock); throw DirectEnd.busy }
        let fd = TDOpen(path, 1)
        guard fd >= 0 else { close(lock); throw DirectEnd.transport }
        read = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        read.setCancelHandler {
            TDUnlink(path, fd)
            close(fd)
            close(lock)
        }
        read.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.stopped else { return }
                let socket = TDAccept(fd)
                guard socket >= 0 else {
                    directLog.error("Listener could not accept a connection")
                    return
                }
                directLog.notice("Listener accepted connection")
                let identity: AppIdentity
                if let pinned {
                    identity = pinned
                } else {
                    var token = audit_token_t()
                    guard let app = NSWorkspace.shared.frontmostApplication,
                          TDPeer(socket, &token) == app.processIdentifier else {
                        directLog.notice("Setup refused before authentication: caller not frontmost")
                        close(socket)
                        return
                    }
                    guard let url = app.bundleURL, let caller = try? AppIdentity(application: url),
                          caller.identifier == app.bundleIdentifier else {
                        directLog.notice("Setup refused before authentication: app identity unavailable")
                        close(socket)
                        return
                    }
                    identity = caller
                }
                guard let channel = try? DirectChannel(fd: socket, identity: identity, setup: pinned == nil) else {
                    directLog.notice("Listener still waiting after refusal")
                    return
                }
                if pinned != nil { self.stop() }
                connected(channel)
            }
        }
        read.resume()
        directLog.notice("Listening for the selected app")
    }

    package func stop(reason: DirectEnd? = nil) {
        guard !stopped else { return }
        stopped = true
        read.cancel()
        directLog.notice("Listener closed: \(reason?.rawValue ?? "connected", privacy: .public)")
    }
    deinit { read.cancel() }
}

/// Opening an approval panel can stall the main thread on first use.
/// Setup and unavailable windows have extra time. Neither endpoint
/// may use those allowances for a session carrying actual contacts.
struct DirectHeartbeat {
    private(set) var setup: Bool
    private(set) var unavailable = false
    private(set) var returning = false
    private var returnRequests = 0
    private var last: TimeInterval
    private static let liveLimit: TimeInterval = 0.3

    init(setup: Bool, now: TimeInterval) {
        self.setup = setup
        last = now
    }

    var intervalMS: Int { unavailable ? 1000 : 100 }
    // A timer firing between the request and its echo must not be
    // mistaken for proof that the client has processed the echo.
    var awaitingEcho: Bool { returnRequests > 0 }
    mutating func requestedReturn() { returnRequests += 1 }
    var canCarryFrames: Bool { !setup && !unavailable && !returning }
    var tolerance: TimeInterval { setup ? 2 : (canCarryFrames ? Self.liveLimit : 3) }

    // Both endpoints switch on receipt, never speculatively on send.
    // On return, resume the fast timer but keep delivery off until a
    // fresh pulse. Redrawing a window can delay the echo on the main queue.
    mutating func receiveAvailability(_ value: Bool, sent: TimeInterval, at now: TimeInterval) -> Bool {
        guard !setup, unavailable == value, sent <= now, now - sent <= tolerance,
              current(at: now) else { return false }
        unavailable = !value
        returning = value
        if value && awaitingEcho { returnRequests -= 1 }
        last = now
        return true
    }

    func current(at now: TimeInterval) -> Bool {
        now >= last && now - last <= tolerance
    }

    func gap(at now: TimeInterval) -> TimeInterval { now - last }

    mutating func receive(_ sent: TimeInterval, at now: TimeInterval) -> Bool {
        guard current(at: now), sent <= now, now - sent <= tolerance else { return false }
        if returning {
            // Both processes use system uptime. Consume queued pulses, but
            // never let them renew the deadline or reopen delivery.
            guard sent >= last, now - sent <= Self.liveLimit else { return true }
            returning = false
        }
        last = now
        return true
    }

    mutating func registering() { setup = false }
}

/// The receiver checks the kernel peer token after recv. Closing immediately
/// after sending .end can make that check fail even with a complete packet.
/// The reader's cancellation handler owns the descriptor. Keep only the
/// descriptor alive for one heartbeat deadline, never the channel or callbacks.
@MainActor
final class DirectSocketClose {
    var closeDelay: TimeInterval?

    func readerCancelled(_ fd: Int32) {
        guard let closeDelay else {
            close(fd)
            return
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + closeDelay) {
            close(fd)
        }
    }
}

/// All socket calls on the contact path are non-blocking. A short write
/// terminates this connection instead of queuing stale movement or losing an edge.
@MainActor
package final class DirectChannel {
    package let pid: pid_t
    package let identity: AppIdentity
    package let signature: Data
    package let peerLabel: DirectAppLabel?
    private let token: Data
    private let fd: Int32
    private let reader: DispatchSourceRead
    private let timer: DispatchSourceTimer
    private let socketClose = DirectSocketClose()
    private var wire = Wire()
    private var stopped = false
    private var heartbeat: DirectHeartbeat
    private var waitingForPanel = false
    private var lastTick = ProcessInfo.processInfo.systemUptime
    package var onMessage: ((DirectMessage) -> Void)?
    package var onResumed: (() -> Void)?
    package var onEnd: ((DirectEnd) -> Void)?
    package var onTick: (() -> Void)?

    static func connect(setup: Bool = false) throws -> DirectChannel {
        let identity = try AppIdentity.tactile()
        let path = try Endpoint.directory(setup: setup) + "/stream"
        let fd = TDOpen(path, 0)
        guard fd >= 0 else {
            let code = errno
            directLog.error("Client could not connect to listener: errno \(code, privacy: .public)")
            throw DirectEnd.transport
        }
        directLog.notice("Client socket connected")
        return try DirectChannel(fd: fd, identity: identity, setup: setup)
    }

    fileprivate init(fd: Int32, identity: AppIdentity, setup: Bool) throws {
        self.identity = identity
        heartbeat = DirectHeartbeat(setup: setup, now: ProcessInfo.processInfo.systemUptime)
        do { (pid, token, signature, peerLabel) = try identity.authenticate(fd) }
        catch { close(fd); throw error }
        self.fd = fd
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        timer = DispatchSource.makeTimerSource(queue: .main)
        reader.setCancelHandler { [socketClose] in
            MainActor.assumeIsolated { socketClose.readerCancelled(fd) }
        }
        reader.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readAvailable() } }
        scheduleHeartbeat()
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        timer.resume()
        reader.resume()
    }

    deinit { reader.cancel(); timer.cancel() }

    private func scheduleHeartbeat() {
        let interval = DispatchTimeInterval.milliseconds(heartbeat.intervalMS)
        timer.schedule(deadline: .now() + interval, repeating: interval)
    }

    /// A one-shot readiness subscription on an authenticated setup stream.
    /// It can only end. A new stream must pass every check to carry input.
    package func waitForPanel() {
        guard !stopped, heartbeat.setup, !waitingForPanel else { finish(.invalid); return }
        waitingForPanel = true
        onTick = nil
        timer.schedule(deadline: .distantFuture)
    }

    package func sendAvailability(_ value: Bool, echo: Bool = false) -> Bool {
        if value && !echo { heartbeat.requestedReturn() }
        return send(.availability(value, sent: ProcessInfo.processInfo.systemUptime))
    }

    private func samePeer() -> Bool {
        var current = audit_token_t()
        return TDPeer(fd, &current) == pid && withUnsafeBytes(of: current) { token.elementsEqual($0) }
    }

    package func send(_ message: DirectMessage) -> Bool {
        if waitingForPanel {
            guard case .end = message else { return false }
        }
        if case .frame = message, !heartbeat.canCarryFrames { return false }
        guard !stopped, samePeer(), let data = try? Wire.encode(message) else { return false }
        if case .request = message { heartbeat.registering() }
        return data.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) == $0.count }
    }

    private func pulse() -> Bool {
        guard !stopped else { return false }
        if waitingForPanel { return true }
        if heartbeat.awaitingEcho { return true }
        guard send(.heartbeat(ProcessInfo.processInfo.systemUptime)) else {
            finish(.transport, notify: false)
            return false
        }
        return true
    }

    private func tick() {
        guard !stopped, !waitingForPanel else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard heartbeat.current(at: now) else { timedOut("timer", at: now); return }
        lastTick = now
        onTick?()
        _ = pulse()
    }

    private func readAvailable() {
        guard !stopped else { return }
        var bytes = [UInt8](repeating: 0, count: 8192)
        let count = Darwin.recv(fd, &bytes, bytes.count, 0)
        if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard count > 0 else {
            directLog.notice("Channel read ended: \(count == 0 ? "EOF" : "read failure", privacy: .public)")
            finish(.transport, notify: false)
            return
        }
        guard samePeer() else {
            directLog.notice("Peer no longer verifiable at read")
            finish(.transport, notify: false)
            return
        }
        do {
            for message in try wire.append(Data(bytes.prefix(count))) {
                if stopped { break }
                if waitingForPanel {
                    switch message {
                    case .heartbeat: continue // In flight before the peer saw the wait.
                    case .end(let reason): finish(reason, notify: false)
                    default: finish(.invalid)
                    }
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                if case .request = message { heartbeat.registering() }
                guard heartbeat.current(at: now) else { timedOut("read", at: now); break }
                switch message {
                case let .availability(value, sent):
                    guard heartbeat.receiveAvailability(value, sent: sent, at: now) else {
                        if now - sent > heartbeat.tolerance {
                            timedOut("availability timestamp", at: now, age: now - sent)
                        } else { finish(.invalid) }
                        return
                    }
                    scheduleHeartbeat()
                    onMessage?(message)
                    if value && !pulse() { return }
                case .frame where !heartbeat.canCarryFrames:
                    finish(.invalid)
                    return
                case let .heartbeat(time):
                    let wasReturning = heartbeat.returning
                    guard heartbeat.receive(time, at: now) else {
                        timedOut("heartbeat timestamp", at: now, age: now - time)
                        return
                    }
                    if wasReturning, !heartbeat.returning, let onResumed {
                        // On the service, put a fresh pulse ahead of any
                        // frame. The receiver can then leave its own wait.
                        guard pulse() else { return }
                        onResumed()
                    }
                case let .end(reason):
                    // A wake is only valid on the waiting stream handled above.
                    guard reason != .panelReady else { finish(.invalid, notify: false); return }
                    if reason == .timeout { directLog.notice("Timeout reported by peer") }
                    finish(reason, notify: false)
                default: onMessage?(message)
                }
            }
        } catch { finish(.invalid) }
    }

    private func timedOut(_ cause: String, at now: TimeInterval, age: TimeInterval? = nil) {
        let tickMS = (now - lastTick) * 1000
        let gapMS = heartbeat.gap(at: now) * 1000
        let ageMS = age.map { $0 * 1000 } ?? -1
        directLog.notice("Timeout: \(cause, privacy: .public), local tick ms \(tickMS, privacy: .public), peer gap ms \(gapMS, privacy: .public), heartbeat age ms \(ageMS, privacy: .public)")
        finish(.timeout)
    }

    package func finish(_ reason: DirectEnd, notify: Bool = true) {
        guard !stopped else { return }
        directLog.notice("Channel closing: \(reason.rawValue, privacy: .public)")
        if notify && send(.end(reason)) { socketClose.closeDelay = heartbeat.tolerance }
        stopped = true
        reader.cancel()
        timer.cancel()
        let ended = onEnd
        onEnd = nil
        onMessage = nil
        onResumed = nil
        onTick = nil
        ended?(reason)
    }
}
