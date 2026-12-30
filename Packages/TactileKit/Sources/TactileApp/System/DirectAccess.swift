import AppKit
import ApplicationServices
import UniformTypeIdentifiers
import Observation
import os
import TactileDirect
import TactileScreens

/// One approval per launch, pairing and app. It is never copied with settings.
/// The client must also explicitly register its currently key window.
@MainActor @Observable
final class DirectAccess {
    static let shared = DirectAccess()
    @ObservationIgnored weak var model: TactileModel?
    private(set) var selected: TouchscreenID?
    private(set) var app = ""
    private(set) var message = ""
    @ObservationIgnored private var listener: DirectListener?
    @ObservationIgnored private var link: DirectChannel?
    @ObservationIgnored private var observation: NSObjectProtocol?
    @ObservationIgnored private var expiry: DispatchWorkItem?

    func choose(_ id: TouchscreenID) {
        directLog.notice("Choose app action received")
        guard selected == nil, model?.directPipeline(for: id) != nil else {
            directLog.notice("Grant unavailable: selection busy or touchscreen not ready")
            message = "Use a paired, unmirrored multi-touch display with exclusive access. Touch and lift once if its input is unknown."
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.prompt = "Allow for one session"
        panel.message = "Choose a signed app to receive individual touches on this display while its window is active."
        directLog.notice("Requesting one-session grant")
        guard panel.runModal() == .OK, let url = panel.url else {
            directLog.notice("App chooser cancelled")
            return
        }
        directLog.notice("App chooser returned a selection")
        do {
            let identity = try AppIdentity(application: url)
            guard let pipeline = model?.directPipeline(for: id) else { throw DirectEnd.device }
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
            selected = id
            app = identity.identifier + " (" + identity.team + ")"
            directLog.notice("Grant issued, one minute to register")
            message = "Waiting for the app. Start direct touches in its active window within one minute."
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

    private func accept(_ channel: DirectChannel, id: TouchscreenID, pipeline: TouchPipeline) {
        link = channel
        listener = nil
        channel.onEnd = { [weak self] reason in self?.stop(reason) }
        channel.onMessage = { [weak self, weak channel, weak pipeline] packet in
            guard let self, let channel, let pipeline, let model = self.model,
                  case .request(let surface) = packet, model.direct.target == nil,
                  surface.valid, surface.screen == pipeline.driving.displayFrame,
                  surface.display == pipeline.driving.displayID else {
                channel?.finish(.invalid)
                return
            }
            let pid = channel.pid
            let check: ([CGPoint]) -> DirectEnd? = { [weak model, weak pipeline] points in
                guard let model, let pipeline, model.directPipeline(for: id) === pipeline,
                      AXIsProcessTrusted() else { return .device }
                return WindowEligibility.live(surface, pid: pid, points: points)
            }
            guard pipeline.canStartDirect else { channel.finish(.busy); return }
            model.clearDirectOverlay(on: surface.display)
            if let reason = check([]) { channel.finish(reason); return }
            let source = DirectSource(touchscreen: UUID(), display: surface.display)
            model.direct.register(id, source: source, check: check, send: { [weak channel] frame in
                guard let channel else { return false }
                let age = ProcessInfo.processInfo.systemUptime - frame.time
                guard (0...0.1).contains(age) else { channel.finish(.timeout); return false }
                return channel.send(.frame(frame))
            }, end: { [weak channel] reason in channel?.finish(reason) })
            guard self.link === channel else { return }
            channel.onMessage = { [weak channel] _ in channel?.finish(.invalid) }
            channel.onTick = { [weak model] in model?.direct.checkWindow() }
            self.observation = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak channel] note in
                let current = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if current?.processIdentifier != pid {
                    MainActor.assumeIsolated { channel?.finish(.focus) }
                }
            }
            guard channel.send(.ready(source)) else { channel.finish(.transport); return }
            self.expiry?.cancel()
            self.expiry = nil
            directLog.notice("Service session open")
            self.message = "Direct touches active"
        }
    }

    func stop(_ reason: DirectEnd = .stopped) {
        guard let id = selected else { return }
        selected = nil
        expiry?.cancel()
        expiry = nil
        if let observation { NSWorkspace.shared.notificationCenter.removeObserver(observation) }
        observation = nil
        listener?.stop(reason: reason)
        listener = nil
        model?.direct.revoke(id, reason)
        link?.finish(reason)
        link = nil
        app = ""
        message = "Direct touches ended (\(reason.rawValue)). Lift all fingers before continuing."
    }
}

/// Window numbers are meaningful only with the authenticated process and
/// display. Even another window of that process can obscure the controls.
enum WindowEligibility {
    @MainActor static func live(_ surface: DirectSurface, pid: pid_t, points: [CGPoint]) -> DirectEnd? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return .focus }
        guard CGDisplayIsOnline(surface.display) != 0, CGDisplayIsInMirrorSet(surface.display) == 0,
              CGDisplayBounds(surface.display) == surface.screen,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return .geometry }
        return evaluate(surface, pid: pid, points: points, windows: windows)
    }

    static func evaluate(_ surface: DirectSurface, pid: pid_t, points: [CGPoint],
                         windows: [[String: Any]]) -> DirectEnd? {
        guard surface.valid, pid > 0 else { return .invalid }
        for point in points {
            let local = surface.relative(point)
            guard (0...1).contains(local.x), (0...1).contains(local.y) else { return .geometry }
        }
        for row in windows {
            if (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 0 { continue }
            guard let dict = row[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary) else { return .covered }
            if (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value == surface.window {
                guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                      (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                      rect == surface.bounds else { return .geometry }
                return nil
            }
            if rect.intersects(surface.region) { return .covered }
            // Even a non-overlapping sibling can now be the key window.
            if (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
               (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 { return .focus }
        }
        return .focus
    }
}
