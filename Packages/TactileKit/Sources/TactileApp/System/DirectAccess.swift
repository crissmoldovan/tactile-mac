import AppKit
import Darwin
import ApplicationServices
import UniformTypeIdentifiers
import Observation
import os
import TactileDirect
import TactileScreens

enum DirectHandoff: Equatable {
    case waiting, ready, refused(DirectEnd)

    @MainActor static func evaluate(idle: Bool, elapsed: TimeInterval, automatic: Bool = false,
                                    check: () -> DirectEnd?) -> Self {
        // Only before registration. A tap can outlive mouse-up, and the window
        // server can still list an overlay for one turn after orderOut.
        // A foreground tap can turn into a drag while the receiver is
        // becoming active. Let the desktop finish it before a silent return.
        let expired = elapsed >= (automatic ? 4 : 1)
        guard idle else { return expired ? .refused(.busy) : .waiting }
        if let reason = check() {
            if reason == .covered && !expired { return .waiting }
            return .refused(reason)
        }
        guard !expired else { return .refused(.busy) }
        return .ready
    }
}

/// One active connection. Approval is never copied with settings.
/// The client must also explicitly register its currently key window.
@MainActor @Observable
final class DirectAccess {
    static let shared = DirectAccess()
    @ObservationIgnored weak var model: TactileModel?
    private(set) var selected: TouchscreenID?
    private(set) var approved: DirectApproval?
    private(set) var app = ""
    private(set) var message = ""
    @ObservationIgnored private var listener: DirectListener?
    @ObservationIgnored private var link: DirectChannel?
    @ObservationIgnored private var registration: UUID?
    @ObservationIgnored var onStop: (() -> Void)?
    @ObservationIgnored private var expiry: DispatchWorkItem?

    @ObservationIgnored private var requestBegan: TimeInterval?
    @ObservationIgnored private var obstruction: WindowObstruction?
    @ObservationIgnored private var coverageHint: String?
    @ObservationIgnored private var grantActivity: NSObjectProtocol?
    @ObservationIgnored private let beginActivity: (ProcessInfo.ActivityOptions) -> NSObjectProtocol
    @ObservationIgnored private let endActivity: (NSObjectProtocol) -> Void

    init(beginActivity: @escaping (ProcessInfo.ActivityOptions) -> NSObjectProtocol = {
        ProcessInfo.processInfo.beginActivity(options: $0, reason: "Maintaining a direct touch session")
    }, endActivity: @escaping (NSObjectProtocol) -> Void = { ProcessInfo.processInfo.endActivity($0) }) {
        self.beginActivity = beginActivity
        self.endActivity = endActivity
    }

    func beginGrant(for id: TouchscreenID) {
        guard selected == nil else { return }
        // The touch ticker stops between groups. The listener and channel still
        // need timely callbacks even when Settings is closed and the glass is idle.
        grantActivity = beginActivity(.userInitiatedAllowingIdleSystemSleep)
        selected = id
    }

    func choose(_ id: TouchscreenID) {
        directLog.notice("Choose app action received")
        if selected == nil, model?.needsFirstDirectTouch(id) == true {
            directLog.notice("Grant unavailable: waiting for first touch report")
            message = "Tap this touchscreen once, lift your finger, then choose an app again."
            return
        }
        guard selected == nil, model?.directPipeline(for: id) != nil else {
            directLog.notice("Grant unavailable: selection busy or touchscreen not ready")
            message = "Use a paired, unmirrored multi-touch display with exclusive access. Touch and lift once if its input is unknown."
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.prompt = "Allow for one session"
        panel.message = "Choose a signed app to receive individual touches on this display while its window is active."
        message = ""
        directLog.notice("Requesting one-session grant")
        guard panel.runModal() == .OK, let url = panel.url else {
            directLog.notice("App chooser cancelled")
            return
        }
        directLog.notice("App chooser returned a selection")
        do {
            let identity = try AppIdentity(application: url)
            guard selected == nil, let pipeline = model?.directPipeline(for: id) else { throw DirectEnd.device }
            let mapping = pipeline.driving
            listener = try DirectListener(identity: identity) { [weak self, weak pipeline] channel in
                guard let self, self.selected == id, let pipeline,
                      self.model?.directPipeline(for: id) === pipeline, pipeline.driving == mapping else {
                    channel.finish(.device)
                    self?.stop(.device)
                    return
                }
                self.accept(channel, id: id, pipeline: pipeline)
            }
            beginGrant(for: id)
            app = identity.label.map { "\($0.name) by \($0.publisher)" }
                ?? url.deletingPathExtension().lastPathComponent
            directLog.notice("Grant issued, one minute to register")
            message = "Waiting for the app. Move Settings clear of the controls, then connect in the app within one minute."
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.stop(.timeout) }
            }
            expiry = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
        } catch {
            let reason = error as? DirectEnd ?? .invalid
            directLog.error("Grant failed: \(reason.rawValue, privacy: .public)")
            message = "Could not enable direct touches. Choose a Developer ID signed app and check the display."
        }
    }

    func approve(_ channel: DirectChannel, scope: DirectApproval, pipeline: TouchPipeline,
                 expected: DirectSurface) {
        guard selected == nil, scope.panel == pipeline.id, scope.signature == channel.signature,
              scope.identifier == channel.identity.identifier, scope.team == channel.identity.team,
              scope.display == pipeline.driving.mapping.display.uuid else { channel.finish(.invalid); return }
        beginGrant(for: scope.panel)
        approved = scope
        app = scope.displayName
        message = "Waiting for the approved window to return to the front."
        accept(channel, id: scope.panel, pipeline: pipeline, expected: expected)
        let began = ProcessInfo.processInfo.systemUptime
        channel.onTick = { [weak channel] in
            if ProcessInfo.processInfo.systemUptime - began > 6 { channel?.finish(.timeout) }
        }
        if !channel.send(.approved) { channel.finish(.transport) }
    }

    private func accept(_ channel: DirectChannel, id: TouchscreenID, pipeline: TouchPipeline,
                        expected: DirectSurface? = nil) {
        link = channel
        listener = nil
        let mapping = pipeline.driving
        channel.onEnd = { [weak self] reason in self?.stop(reason) }
        channel.onMessage = { [weak self, weak channel, weak pipeline] packet in
            let start = ProcessInfo.processInfo.systemUptime
            self?.requestBegan = start
            guard let self, let channel, let pipeline,
                  case .request(let surface) = packet,
                  surface.valid, expected == nil || surface == expected, surface.screen == mapping.displayFrame,
                  surface.display == mapping.displayID else {
                channel?.finish(.invalid)
                return
            }
            // One authenticated request, including while its tap settles.
            channel.onMessage = { [weak channel] _ in channel?.finish(.invalid) }
            let pid = channel.pid
            channel.onTick = { [weak self, weak channel, weak pipeline] in
                guard let self, let channel, self.link === channel, let pipeline,
                      let model = self.model,
                      model.directPipeline(for: id) === pipeline, pipeline.driving == mapping,
                      AXIsProcessTrusted() else {
                    channel?.finish(.device)
                    return
                }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    channel.finish(.focus)
                    return
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                self.attemptRegistration(channel, model: model, pipeline: pipeline,
                                         surface: surface, elapsed: elapsed)
            }
            channel.onTick?()
        }
    }

    private func attemptRegistration(_ channel: DirectChannel, model: TactileModel,
                                     pipeline: TouchPipeline, surface: DirectSurface,
                                     elapsed: TimeInterval) {
        let id = pipeline.id
        let pid = channel.pid
        let mapping = pipeline.driving
        let check: ([CGPoint]) -> DirectEnd? = { [weak self, weak model, weak pipeline] points in
            guard let self, let model, let pipeline, model.directPipeline(for: id) === pipeline,
                  pipeline.driving == mapping, AXIsProcessTrusted() else { return .device }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return .focus }
            let indicator = model.clearDirectOverlay(on: surface.display)
            return WindowEligibility.live(surface, pid: pid, points: points, hiddenIndicator: indicator) { block in
                if self.obstruction != block {
                    self.obstruction = block
                    self.coverageHint = block.describe(client: pid, overlay: indicator)
                }
            }
        }
        let decision = DirectHandoff.evaluate(idle: pipeline.canStartDirect, elapsed: elapsed,
                                              automatic: approved != nil) {
            return check([])
        }
        switch decision {
        case .refused(let reason):
            channel.finish(reason)
            return
        case .waiting:
            message = coverageHint ?? "Waiting for the tap to finish. Lift all fingers."
            return
        case .ready:
            obstruction = nil
            coverageHint = nil
        }
        let source = DirectSource(touchscreen: UUID(), display: surface.display)
        let router = model.direct
        registration = source.session
        router.register(id, source: source, check: check, send: { [weak channel] frame in
            guard let channel else { return false }
            let age = ProcessInfo.processInfo.systemUptime - frame.time
            guard (0...0.1).contains(age) else {
                directLog.notice("Timeout before sending: frame age ms \(age * 1000, privacy: .public)")
                channel.finish(.timeout)
                return false
            }
            return channel.send(.frame(frame))
        }, end: { [weak channel] reason in channel?.finish(reason) },
           interrupt: { [weak channel] reason in channel?.send(.interrupted(reason)) == true })
        guard self.link === channel else { return }
        channel.onMessage = { [weak router, weak channel] message in
            guard let channel, let router, case .availability(let available, _) = message else {
                channel?.finish(.invalid)
                return
            }
            if !available { router.setAvailable(source.session, false) }
            if !channel.sendAvailability(available, echo: true) { channel.finish(.transport) }
        }
        channel.onResumed = { [weak router] in
            router?.setAvailable(source.session, true)
        }
        channel.onTick = { [weak model, weak pipeline, weak channel] in
            guard let model, let pipeline, model.directPipeline(for: id) === pipeline,
                  pipeline.driving == mapping, AXIsProcessTrusted() else {
                channel?.finish(.device)
                return
            }
            model.direct.checkWindow(registration: source.session)
        }
        guard channel.send(.ready(source)) else { channel.finish(.transport); return }
        self.expiry?.cancel()
        self.expiry = nil
        let milliseconds = Int((ProcessInfo.processInfo.systemUptime - (requestBegan ?? ProcessInfo.processInfo.systemUptime)) * 1000)
        requestBegan = nil
        directLog.notice("Service session open after \(milliseconds, privacy: .public) ms")
        self.message = "Direct touches active"
    }

    func stop(_ reason: DirectEnd = .stopped) {
        guard selected != nil else { return }
        selected = nil
        approved = nil
        if let grantActivity {
            self.grantActivity = nil
            endActivity(grantActivity)
        }
        if let began = requestBegan {
            let milliseconds = Int((ProcessInfo.processInfo.systemUptime - began) * 1000)
            directLog.notice("Registration ended: \(reason.rawValue, privacy: .public) after \(milliseconds, privacy: .public) ms")
            requestBegan = nil
        }
        expiry?.cancel()
        expiry = nil
        listener?.stop(reason: reason)
        listener = nil
        if let registration { model?.direct.unregister(registration, reason) }
        registration = nil
        link?.finish(reason)
        link = nil
        app = ""
        if reason == .covered, let coverageHint {
            message = coverageHint
        } else if reason == .busy {
            message = "Lift any remaining fingers to finish the current gesture."
        } else if reason == .device {
            message = "Check the display, touch settings and Accessibility access before choosing the app again."
        } else {
            message = Self.endHint(reason)
        }
        obstruction = nil
        coverageHint = nil
        onStop?()
        onStop = nil
    }

    static func endHint(_ reason: DirectEnd) -> String {
        switch reason {
        case .geometry: "Move the entire control window onto the paired display."
        case .outside: "A touch started outside the controls. Return to the app to reconnect."
        case .leftControls: "A finger left the controls. Lift your fingers before the next drag."
        case .focus: "Saved access works when the app is in front."
        case .stopped: "Direct touches are off."
        case .covered: "Move overlapping windows away from the controls."
        case .firstTouch: "Tap the touchscreen once and lift your finger."
        case .device: "Check the paired display and touchscreen settings."
        case .panelReady: "Checking saved access…"
        case .rejected: "Touch interrupted. Lift your fingers and try again."
        case .invalid: "Tactile couldn’t verify the app or its control window."
        case .busy: "Lift all fingers before trying again."
        case .timeout, .transport: "Connection interrupted. Return to the app to reconnect."
        }
    }
}

/// Metadata about the first obstruction stays in Tactile. The app only sees
/// .covered, never information about another process or its windows.
struct WindowObstruction: Equatable {
    enum Kind: String { case settings, overlay, service, receiver, other }

    let pid: pid_t?
    let window: Int?
    let layer: Int32?
    let bounds: CGRect?

    init(row: [String: Any], bounds: CGRect?) {
        pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
        window = (row[kCGWindowNumber as String] as? NSNumber)?.intValue
        layer = (row[kCGWindowLayer as String] as? NSNumber)?.int32Value
        self.bounds = bounds
    }

    func kind(service: pid_t, settings: Int?, overlay: Int?, client: pid_t) -> Kind {
        if pid == service {
            if let window, window == settings { return .settings }
            if let window, window == overlay { return .overlay }
            return .service
        }
        return pid == client ? .receiver : .other
    }

    @MainActor func describe(client: pid_t, overlay: Int?) -> String {
        let kind = kind(service: getpid(), settings: SettingsWindow.window?.windowNumber,
                        overlay: overlay, client: client)
        let rect = bounds.map { NSStringFromRect($0) } ?? "unreadable"
        directLog.notice("Control area blocked: \(kind.rawValue, privacy: .public), owner PID \(pid ?? -1, privacy: .public), layer \(layer ?? -1, privacy: .public), bounds \(rect, privacy: .public)")
        guard bounds != nil else { return "Tactile couldn’t verify the visible area. Bring the control window to the front." }
        switch kind {
        case .settings: return "Move the Settings window away from the controls."
        case .overlay: return "Tactile’s touch indicator is still covering the controls."
        case .service: return "Move the other Tactile window away from the controls."
        case .receiver: return "Close the receiving app’s other window over the controls."
        case .other:
            if let pid, let name = NSRunningApplication(processIdentifier: pid)?.localizedName {
                return "Move the \(name) window away from the controls."
            }
            return "Move overlapping windows away from the controls."
        }
    }
}

/// Window numbers are meaningful only with the authenticated process and
/// display. Even another window of that process can obscure the controls.
enum WindowEligibility {
    // proc_pidpath can report the versioned path behind Resources. Resolve
    // only the trusted system path, once. Never follow a caller's symlink.
    private static let serverPaths: Set<String> = {
        let systemPath = "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"
        let resolved = URL(fileURLWithPath: systemPath).resolvingSymlinksInPath().path
        return [systemPath, resolved]
    }()

    // A window name, shape or level alone can't identify the system pointer.
    // If the process path isn't available, keep treating the row as coverage.
    static func isSystemServer(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        return serverPaths.contains(String(cString: path))
    }

    @MainActor static func live(_ surface: DirectSurface, pid: pid_t, points: [CGPoint],
                                hiddenIndicator: Int?,
                                blocked: (WindowObstruction) -> Void) -> DirectEnd? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return .focus }
        guard CGDisplayIsOnline(surface.display) != 0, CGDisplayIsInMirrorSet(surface.display) == 0,
              CGDisplayBounds(surface.display) == surface.screen,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return .geometry }
        return evaluate(surface, pid: pid, points: points, hiddenIndicator: hiddenIndicator,
                        isWindowServer: isSystemServer, windows: windows, blocked: blocked)
    }

    static func evaluate(_ surface: DirectSurface, pid: pid_t, points: [CGPoint],
                         hiddenIndicator: Int? = nil, isWindowServer: (pid_t) -> Bool = { _ in false },
                         windows: [[String: Any]], blocked: (WindowObstruction) -> Void = { _ in }) -> DirectEnd? {
        guard surface.valid, pid > 0 else { return .invalid }
        let desktop = points.map { point in
            CGPoint(x: surface.screen.minX + point.x * surface.screen.width,
                    y: surface.screen.minY + point.y * surface.screen.height)
        }
        for row in windows {
            if (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 0 { continue }
            guard let dict = row[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary) else {
                blocked(WindowObstruction(row: row, bounds: nil))
                return .covered
            }
            let owner = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            let layer = (row[kCGWindowLayer as String] as? NSNumber)?.int32Value
            let number = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value
            if number == surface.window {
                guard owner == pid, layer == 0, rect == surface.bounds else { return .geometry }
                // An owned drag is always drained. Fresh desktop touches stay with macOS.
                if !desktop.isEmpty && desktop.allSatisfy({ !surface.bounds.contains($0) }) { return .focus }
                for point in points {
                    let local = surface.relative(point)
                    guard (0...1).contains(local.x), (0...1).contains(local.y) else { return .outside }
                }
                return nil
            }
            if rect.intersects(surface.region) || desktop.contains(where: { rect.contains($0) }) {
                if let hiddenIndicator, let number, number > 0, Int(number) == hiddenIndicator,
                   owner == getpid(), layer == CGWindowLevelForKey(.assistiveTechHighWindow) { continue }
                if layer == CGWindowLevelForKey(.cursorWindow), let owner, isWindowServer(owner) { continue }
                blocked(WindowObstruction(row: row, bounds: rect))
                return .covered
            }
            // Even a non-overlapping sibling can now be the key window.
            if owner == pid, layer == 0 { return .focus }
        }
        return .focus
    }
}
