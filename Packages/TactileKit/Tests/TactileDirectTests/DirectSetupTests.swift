import XCTest
import CryptoKit
import Security
import TactileUpdates
@testable import TactileDirect

final class DirectSetupTests: XCTestCase {
    func testEarlyKeyWindowWaitsForVisibilityAndFrontmostApp() {
        var activation = DirectActivation()
        XCTAssertEqual(activation.check(elapsed: 0.002, active: true, key: true,
                                         visible: false, frontmost: true), .wait)
        XCTAssertEqual(activation.check(elapsed: 0.025, active: true, key: true,
                                         visible: true, frontmost: false), .wait)
        XCTAssertEqual(activation.check(elapsed: 0.050, active: true, key: true,
                                         visible: true, frontmost: true), .wait)
        XCTAssertEqual(activation.check(elapsed: 0.099, active: true, key: true,
                                         visible: true, frontmost: true), .wait)
        XCTAssertEqual(activation.check(elapsed: 0.101, active: true, key: true,
                                         visible: true, frontmost: true), .connect)
        XCTAssertEqual(activation.check(elapsed: 0.125, active: true, key: true,
                                         visible: true, frontmost: true), .cancel)
    }

    func testEveryReadinessSignalMustStayStableBeforeResume() {
        for missing in 0..<3 {
            var activation = DirectActivation()
            XCTAssertEqual(activation.check(elapsed: 0, active: true, key: true,
                                             visible: true, frontmost: true), .wait)
            XCTAssertEqual(activation.check(elapsed: 0.04, active: true, key: missing != 0,
                                             visible: missing != 1, frontmost: missing != 2), .wait)
            XCTAssertEqual(activation.check(elapsed: 0.07, active: true, key: true,
                                             visible: true, frontmost: true), .wait)
            XCTAssertEqual(activation.check(elapsed: 0.13, active: true, key: true,
                                             visible: true, frontmost: true), .connect)
        }
    }

    func testActivationStopsAtDeadlineOrOnResignEvenIfFocusReturns() {
        for end in [0.08, 1.5] {
            var activation = DirectActivation()
            XCTAssertEqual(activation.check(elapsed: 0, active: true, key: true,
                                             visible: true, frontmost: true), .wait)
            XCTAssertEqual(activation.check(elapsed: end, active: end == 1.5, key: true,
                                             visible: true, frontmost: true), .cancel)
            XCTAssertEqual(activation.check(elapsed: end + 0.01, active: true, key: true,
                                             visible: true, frontmost: true), .cancel)
        }
    }

    func testLateWorkspaceActivationCanStillReturnOnce() {
        var activation = DirectActivation()
        for ms in stride(from: 0, through: 1200, by: 25) {
            XCTAssertEqual(activation.check(elapsed: Double(ms) / 1000, active: true, key: true,
                                             visible: true, frontmost: ms >= 1200), .wait)
        }
        XCTAssertEqual(activation.check(elapsed: 1.26, active: true, key: true, visible: true, frontmost: true), .connect)
        XCTAssertEqual(activation.check(elapsed: 1.3, active: true, key: true, visible: true, frontmost: true), .cancel)
    }

    func testNotarizedReleaseRequirementCompiles() {
        let clause = DirectInstallation.signature.requirement
        XCTAssertTrue(clause.hasSuffix(" and notarized"))
        var requirement: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(clause as CFString, [], &requirement), errSecSuccess)
    }

    func testSetupMessagesRoundTripWithNoClientSuppliedIdentity() throws {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
        let surface = DirectSurface(window: 8, display: 3, screen: bounds, bounds: bounds,
                                    region: bounds, scale: 1)
        for flag in [true, false] {
            var input = Wire()
            let bytes = try Wire.encode(.setup(surface, interactive: flag)) + Wire.encode(.approved)
            let messages = try input.append(bytes)
            guard messages.count == 2, case .setup(let decoded, let interactive) = messages[0],
                  case .approved = messages[1] else { return XCTFail("Setup framing") }
            XCTAssertEqual(decoded, surface)
            XCTAssertEqual(interactive, flag)
        }
    }

    func testDiscoveryNeverLaunchesOrReplacesAnUnverifiedCopy() {
        XCTAssertEqual(DirectInstallation.classify(version: "0.8.0", verified: true), .ready)
        XCTAssertEqual(DirectInstallation.classify(version: "0.7.4", verified: true), .update)
        XCTAssertEqual(DirectInstallation.classify(version: "0.9.0", verified: false), .untrusted)
        XCTAssertEqual(DirectInstallation.classify(version: nil, verified: true), .untrusted)
    }

    func testFirstInstallVerifiesAndDoesNotReplaceExistingCopy() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let url = try await fixture.install()
        XCTAssertEqual(url.lastPathComponent, "Tactile.app")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path), ["Tactile.app"])
        do { _ = try await fixture.install(); XCTFail("Replaced an existing app") }
        catch { XCTAssertEqual(error as? DirectInstallError, .occupied) }
        XCTAssertEqual(BundleInfo.read(app: url)?.version, "0.8.0")
    }

    func testCancellingBeforePlacementRemovesStagingAndLeavesNoApp() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let task = Task { try await fixture.install(cancelAfterDownload: true) }
        do {
            _ = try await task.value
            XCTFail("Installed after cancellation")
        } catch is CancellationError {}
        let staged = await fixture.staging.location
        let directory = try XCTUnwrap(staged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.target.path))
    }

    func testRefusesBadArchiveWrongDeveloperOldFeedAndForeignRedirect() async throws {
        for failure in [Failure.signature, .developer, .old, .redirect, .race, .interrupted, .diskFull] {
            let fixture = try Fixture(failure)
            defer { fixture.clean() }
            do { _ = try await fixture.install(); XCTFail("Installed an invalid release") }
            catch {
                XCTAssertEqual(error as? DirectInstallError, failure.expected)
                let names = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path)
                XCTAssertEqual(names, failure == .race ? ["Tactile.app"] : [])
                if failure == .race {
                    XCTAssertEqual(try Data(contentsOf: fixture.target), Data([42]))
                }
            }
        }
    }
}

private actor Staging {
    private(set) var location: URL?
    func record(_ zip: URL) { location = zip.deletingLastPathComponent().deletingLastPathComponent() }
}

private enum Failure {
    case signature, developer, old, redirect, race, interrupted, diskFull
    var expected: DirectInstallError {
        switch self {
        case .signature, .developer: return .verification
        case .old: return .unavailable
        case .redirect, .interrupted: return .download
        case .race: return .occupied
        case .diskFull: return .destination
        }
    }
}

// Exercise the real feed decoder and verifier with a throwaway test key. No app is run.
private struct Fixture: UpdateNetwork, ArchiveUnpacking, CodeSignatureChecking {
    let staging = Staging()
    let failure: Failure?
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = Curve25519.Signing.PrivateKey()
    let archive = Data("fixture".utf8)
    var target: URL { folder.appendingPathComponent("Tactile.app") }

    init(_ failure: Failure? = nil) throws {
        self.failure = failure
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    func clean() { try? FileManager.default.removeItem(at: folder) }

    func install(cancelAfterDownload: Bool = false) async throws -> URL {
        let verifier = UpdateVerifier(trust: UpdateTrust(keys: ["fixture": key.publicKey]),
                                      unpacker: self, codeSignature: self)
        return try await FirstInstall(network: self, verifier: verifier).run(in: folder) { stage in
            if cancelAfterDownload, case .installing = stage {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
    }

    func fetch(_ url: URL, allowingRedirect: @escaping @Sendable (URL) -> Bool) async throws -> (Data, HTTPResult) {
        let signature = try key.signature(for: failure == .signature ? Data() : archive)
        let answer: [String: Any] = [
            "version": failure == .old ? "0.7.4" : "0.8.0", "build": 700, "minimumSystemVersion": "14.0",
            "notes": "", "publishedAt": "2025-02-01T10:00:00Z",
            "archive": ["size": archive.count, "url": "https://tactilemac.com/app.zip",
                        "sha256": UpdateVerifier.sha256(archive), "keyId": "fixture",
                        "signature": signature.base64EncodedString()] as [String: Any]
        ]
        return (try JSONSerialization.data(withJSONObject: answer), HTTPResult(status: 200, url: url))
    }

    func download(_ url: URL, to destination: URL,
                  allowingRedirect: @escaping @Sendable (URL) -> Bool) async throws -> HTTPResult {
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        await staging.record(destination)
        if failure == .diskFull { throw CocoaError(.fileWriteOutOfSpace) }
        try archive.write(to: destination)
        if failure == .interrupted { throw URLError(.networkConnectionLost) }
        let foreign = URL(string: "https://example.org/app.zip")!
        XCTAssertFalse(allowingRedirect(foreign))
        return HTTPResult(status: 200, url: failure == .redirect ? foreign : url)
    }

    func unpack(_ archive: URL, into folder: URL) async -> Bool {
        let contents = folder.appendingPathComponent("Tactile.app/Contents")
        do {
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            if failure == .race { try Data([42]).write(to: target) }
            let info = ["CFBundleIdentifier": "com.crissmoldovan.tactile", "CFBundleShortVersionString": "0.8.0",
                        "CFBundleVersion": "700", "CFBundleExecutable": "Tactile"]
            try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
            return true
        } catch { return false }
    }

    func isValid(_ app: URL) -> Bool { failure != .developer }
}
