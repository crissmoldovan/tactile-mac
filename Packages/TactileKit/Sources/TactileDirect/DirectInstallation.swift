import AppKit
import CoreServices
import Darwin
import Security
import TactileUpdates

public enum DirectInstallError: Error, Equatable, LocalizedError {
    case occupied, unavailable, download, verification, destination, launch

    public var errorDescription: String? {
        switch self {
        case .occupied: return "An app is already there. Check the existing copy of Tactile."
        case .unavailable: return "There’s no compatible Tactile release for this Mac yet."
        case .download: return "Couldn’t download Tactile. Check your connection and try again."
        case .verification: return "Couldn’t verify the official Tactile release. Nothing was opened."
        case .destination: return "Can’t install in ~/Applications. Check available disk space and folder access."
        case .launch: return "Open Tactile in Finder, then try again. New installs are in ~/Applications."
        }
    }
}

/// Installation and authorization are separate. Discovery makes no network requests.
public enum DirectInstallation: Equatable, Sendable {
    case missing, untrusted, update, ready
    public enum Stage: Sendable { case checking, downloading, verifying, installing, opening }

    package static let identifier = OfficialBuild.bundleIdentifier
    static let minimum = ReleaseVersion(major: 0, minor: 8, patch: 0)
    static let signature = SecurityCodeSignatureCheck(
        requirement: SecurityCodeSignatureCheck.developerIDRequirement + " and notarized")

    static func classify(version: String?, verified: Bool) -> Self {
        guard verified, let version, let parsed = ReleaseVersion(version) else { return .untrusted }
        return parsed >= minimum ? .ready : .update
    }

    private static var applications: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    }

    @MainActor public static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty
    }

    @MainActor private static func locate() -> URL? {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
            return running.bundleURL
        }
        let files = FileManager.default
        for parent in [applications, URL(fileURLWithPath: "/Applications")] {
            let url = parent.appendingPathComponent(UpdateVerifier.appName, isDirectory: true)
            if files.fileExists(atPath: url.path) { return url }
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
    }

    private static func inspect(_ url: URL) async -> Self {
        guard url.isFileURL, !InstallLocation.pathLooksTranslocated(url),
              signature.check(url) == errSecSuccess, let info = BundleInfo.read(app: url),
              info.identifier == identifier else { return .untrusted }
        return classify(version: info.version, verified: true)
    }

    @MainActor public static func check() async -> Self {
        guard let app = locate() else { return .missing }
        return await inspect(app)
    }

    /// The caller must describe the destination and get an explicit Install press.
    /// No replacement, elevation, Tactile grant or macOS permission change.
    @MainActor public static func downloadAndInstall(
        progress: @escaping @MainActor @Sendable (Stage) -> Void
    ) async throws {
        guard locate() == nil else { throw DirectInstallError.occupied }
        let installer = FirstInstall(network: URLSessionUpdateNetwork(), verifier: UpdateVerifier(
            trust: .production, unpacker: DittoUnpacker(), codeSignature: signature))
        let app = try await installer.run(in: applications, progress: progress)
        progress(.opening)
        try await launch(app)
    }

    /// Open an official copy, including an older one with its own updater.
    @MainActor public static func open() async throws {
        guard let url = locate() else { throw DirectInstallError.launch }
        try await launch(url)
    }

    @MainActor private static func launch(_ url: URL) async throws {
        let state = await inspect(url)
        guard state == .ready || state == .update else { throw DirectInstallError.verification }
        try Task.checkCancellation()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        } catch { throw DirectInstallError.launch }
    }
}

// Keep staging on the target volume for the atomic move, but out of Applications
// in case the receiver quits unexpectedly. Never sweep another install's files.
struct FirstInstall: Sendable {
    let network: UpdateNetwork
    let verifier: UpdateVerifier

    func run(in parent: URL, progress: @escaping @MainActor @Sendable (DirectInstallation.Stage) -> Void)
        async throws -> URL {
        let files = FileManager.default
        let target = parent.appendingPathComponent(UpdateVerifier.appName)
        if files.fileExists(atPath: target.path) { throw DirectInstallError.occupied }
        try Task.checkCancellation()
        await progress(.checking)
        let site = UpdateSite.builtIn
        let absent = RunningApp(version: "0.0.0", build: "0", bundleURL: target, processID: 0,
                                systemVersion: SystemVersion(ProcessInfo.processInfo.operatingSystemVersion))
        let result = await UpdateChecker(site: site, network: network, running: absent).check()
        try Task.checkCancellation()
        if case .failure = result { throw DirectInstallError.download }
        guard case .success(.newer(let offer)) = result, offer.version >= DirectInstallation.minimum
        else { throw DirectInstallError.unavailable }
        guard site.isOnSite(offer.archive.url) else { throw DirectInstallError.download }

        if !files.fileExists(atPath: parent.path), mkdir(parent.path, 0o700) != 0 {
            throw DirectInstallError.destination
        }
        var folder = stat()
        guard lstat(parent.path, &folder) == 0, folder.st_mode & S_IFMT == S_IFDIR,
              folder.st_uid == geteuid() else {
            throw DirectInstallError.destination
        }
        let temporary: URL
        do {
            temporary = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: parent, create: true)
        } catch { throw DirectInstallError.destination }
        defer { try? files.removeItem(at: temporary) }
        let staging = temporary.appendingPathComponent("payload", isDirectory: true)
        guard mkdir(staging.path, 0o700) == 0 else { throw DirectInstallError.destination }
        let zip = staging.appendingPathComponent("release.zip")
        await progress(.downloading)
        let response: HTTPResult
        do {
            response = try await network.download(offer.archive.url, to: zip,
                                                   allowingRedirect: { site.allowsDownload(from: $0) })
        } catch {
            try Task.checkCancellation()
            let failure = error as NSError
            if (failure.domain == NSCocoaErrorDomain && failure.code == CocoaError.fileWriteOutOfSpace.rawValue) ||
                (failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOSPC)) ||
                (failure.domain == NSURLErrorDomain && failure.code == URLError.cannotWriteToFile.rawValue) {
                throw DirectInstallError.destination
            }
            throw DirectInstallError.download
        }
        try Task.checkCancellation()
        guard response.status == 200, let url = response.url, site.allowsDownload(from: url)
        else { throw DirectInstallError.download }
        await progress(.verifying)
        let checked = await verifier.verify(zip, offer: offer, running: absent.versionAndBuild,
                                            unpackingInto: staging.appendingPathComponent("unpacked"))
        try Task.checkCancellation()
        if case .failure(.couldNotPrepare) = checked { throw DirectInstallError.destination }
        guard case .success(let update) = checked, update.info.identifier == DirectInstallation.identifier
        else { throw DirectInstallError.verification }
        let quarantine: [String: Any] = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
            kLSQuarantineOriginURLKey as String: site.base,
            kLSQuarantineDataURLKey as String: offer.archive.url
        ]
        do {
            try (update.app as NSURL).setResourceValue(quarantine, forKey: .quarantinePropertiesKey)
        } catch { throw DirectInstallError.verification }
        await progress(.installing)
        try Task.checkCancellation()
        guard renamex_np(update.app.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? DirectInstallError.occupied : DirectInstallError.destination
        }
        return target
    }
}
