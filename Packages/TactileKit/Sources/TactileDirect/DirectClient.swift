import AppKit
import os

/// All rectangles are in Quartz desktop points (top left), never backing pixels.
package struct DirectSurface: Codable, Equatable, Sendable {
    package let window: UInt32
    package let display: UInt32
    package let screen: CGRect
    package let bounds: CGRect
    package let region: CGRect
    package let scale: CGFloat

    package init(window: UInt32, display: UInt32, screen: CGRect, bounds: CGRect,
                 region: CGRect, scale: CGFloat) {
        self.window = window
        self.display = display
        self.screen = screen
        self.bounds = bounds
        self.region = region
        self.scale = scale
    }

    package var valid: Bool {
        window > 0 && display > 0 && scale.isFinite && scale > 0
            && [screen, bounds, region].allSatisfy {
                !$0.isNull && !$0.isInfinite && $0.size.width > 0 && $0.size.height > 0
                    && $0.minX.isFinite && $0.minY.isFinite && $0.maxX.isFinite && $0.maxY.isFinite
            } && screen.contains(bounds) && bounds.contains(region)
    }

    package func relative(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (screen.minX + point.x * screen.width - region.minX) / region.width,
                y: (screen.minY + point.y * screen.height - region.minY) / region.height)
    }

    @MainActor package static func fullyVisible(_ view: NSView) -> Bool {
        // A non-clipping view can have a visibleRect larger than its own bounds.
        // Register only the control bounds, requiring every point to be visible.
        let bounds = view.bounds
        return !bounds.isEmpty && !bounds.isInfinite && !view.isHiddenOrHasHiddenAncestor
            && view.visibleRect.contains(bounds)
    }

    @MainActor static func read(_ view: NSView, logRefusal: Bool = true) throws -> Self {
        guard let w = view.window, NSApp.isActive, w.isKeyWindow, w.isVisible, !w.isMiniaturized,
              w.attachedSheet == nil, w.occlusionState.contains(.visible) else {
            if logRefusal { directLog.error("Window refused: inactive, hidden or covered") }
            throw DirectEnd.focus
        }
        guard fullyVisible(view) else {
            if logRefusal { directLog.error("Surface refused: hidden, empty or clipped") }
            throw DirectEnd.covered
        }
        guard let id = w.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let number = UInt32(exactly: w.windowNumber) else {
            directLog.error("Window refused: missing screen or window number")
            throw DirectEnd.geometry
        }
        let top = CGDisplayBounds(CGMainDisplayID()).maxY
        func quartz(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
        }
        let result = Self(window: number, display: id.uint32Value, screen: CGDisplayBounds(id.uint32Value),
                          bounds: quartz(w.frame), region: quartz(w.convertToScreen(view.convert(view.bounds, to: nil))),
                          scale: w.backingScaleFactor)
        guard result.valid else { throw DirectEnd.geometry }
        return result
    }
}

public enum DirectStatus: Equatable, Sendable {
    case connecting
    /// No input is routed until a fresh, fully checked registration succeeds.
    case waitingForPanel
    case ready(DirectSource)
    case ended(DirectEnd)
}

/// Only an explicit setup can hand focus to its authenticated peer. A saved
/// approval skips the panel entirely. Never steal focus from a third app.
struct ApprovalActivation {
    let interactive: Bool
    private var presented = false

    init(interactive: Bool) { self.interactive = interactive }

    mutating func shouldActivate(callerInFront: Bool, serviceInFront: Bool) throws -> Bool {
        guard interactive, !presented else { throw DirectEnd.invalid }
        presented = true
        if serviceInFront { return false }
        guard callerInFront else { throw DirectEnd.focus }
        return true
    }
}

/// AppKit can announce activation before occlusion and the workspace's
/// frontmost PID agree. Wait locally, without sending speculative requests.
struct DirectActivation {
    enum Decision: Equatable { case wait, connect, cancel }
    let automatic: Bool
    private var readySince: TimeInterval?
    private var sawActive = false
    private var holdingPointer = false
    private var deadline: TimeInterval = 1.5
    private var finished = false

    init(automatic: Bool = false) { self.automatic = automatic }

    mutating func check(elapsed: TimeInterval, active: Bool, key: Bool, visible: Bool,
                        frontmost: Bool, pointerDown: Bool = false) -> Decision {
        guard !finished, elapsed >= 0, elapsed < 30 else {
            finished = true
            return .cancel
        }
        // Only tolerate a late initial activation. A real resignation ends
        // this attempt immediately, even inside the first 100 ms.
        if !active && !sawActive && elapsed < 0.1 { return .wait }
        // A newly key window can precede the workspace's foreground PID by
        // several seconds. Keep waiting locally only on a silent return.
        // Never extend a held drag through focus loss or restart a deadline.
        if automatic, !holdingPointer, active, key, visible, !frontmost, elapsed < deadline {
            deadline = max(deadline, 5)
        }
        guard active, holdingPointer || elapsed < deadline else {
            finished = true
            return .cancel
        }
        sawActive = true
        // No move notification is guaranteed at mouse-up. Keep this same
        // unsent attempt alive during a foreground title-bar drag, then
        // require a new stable window after release. Never extend a lost key.
        if pointerDown && key && visible && frontmost {
            holdingPointer = true
            readySince = nil
            return .wait
        }
        if holdingPointer {
            holdingPointer = false
            guard key, frontmost, visible else {
                finished = true
                return .cancel
            }
            deadline = elapsed + 1.5
        }
        guard key, visible, frontmost, !pointerDown else {
            readySince = nil
            return .wait
        }
        guard let since = readySince else {
            readySince = elapsed
            return .wait
        }
        guard elapsed - since >= 0.05 else { return .wait }
        finished = true
        return .connect
    }
}

/// Retain one per receiving window. Only resume a remembered grant on activation.
/// Stop before replacing controls, changing modes or dismissing the surface.
@MainActor
public final class DirectClient {
    private weak var view: NSView?
    private var surface: DirectSurface?
    private var receiver: DirectReceiver?
    private var availability = DirectAvailability()
    private var activity: NSObjectProtocol?
    private var channel: DirectChannel?
    private var pendingResume: Task<Void, Never>?
    private var observations: [NSObjectProtocol] = []
    private let batch: (DirectBatch) -> Void
    private let status: (DirectStatus) -> Void

    public init(onBatch: @escaping (DirectBatch) -> Void, onStatus: @escaping (DirectStatus) -> Void) {
        batch = onBatch
        status = onStatus
    }

    public func start(in view: NSView) throws {
        guard channel == nil, pendingResume == nil else { throw DirectEnd.busy }
        let registration = try DirectSurface.read(view)
        directLog.notice("Client window and surface validated")
        let link = try DirectChannel.connect()
        try register(link, in: view, registration: registration)
    }

    /// Ask Tactile to present approval for the foreground control. Call from a user action.
    public func requestAccess(in view: NSView) throws {
        try awaitWindow(in: view, interactive: true)
    }

    /// Call once on foreground activation. Allow 1.5 seconds to settle,
    /// up to 5 seconds for delayed workspace activation, or 30 s for a held drag.
    /// Completion arrives through onStatus. Never prompts or installs.
    public func resumeIfAllowed(in view: NSView) throws {
        try awaitWindow(in: view, interactive: false)
    }

    private func awaitWindow(in view: NSView, interactive: Bool) throws {
        guard channel == nil, pendingResume == nil else { throw DirectEnd.busy }
        // An automatic activation notification may precede AppKit's state
        // update. Check it on the next main turn and on every sample below.
        guard let window = view.window, (!interactive || NSApp.isActive), !window.isMiniaturized,
              window.attachedSheet == nil else { throw DirectEnd.focus }
        let began = ProcessInfo.processInfo.systemUptime
        let center = NotificationCenter.default
        let invalidations: [(Notification.Name, NSWindow?)] = [
            (NSWindow.didResignKeyNotification, window), (NSWindow.willCloseNotification, window),
            (NSApplication.didResignActiveNotification, nil), (NSApplication.didChangeScreenParametersNotification, nil)
        ]
        for (name, object) in invalidations {
            observations.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endSession(.focus) }
            })
        }
        pendingResume = Task { [weak self, weak view, weak window] in
            var activation = DirectActivation(automatic: !interactive)
            while !Task.isCancelled {
                guard let window, let view, view.window === window,
                      !window.isMiniaturized, window.attachedSheet == nil else {
                    self?.endSession(.focus)
                    return
                }
                let decision = activation.check(
                    elapsed: ProcessInfo.processInfo.systemUptime - began,
                    active: NSApp.isActive, key: window.isKeyWindow,
                    visible: window.isVisible && window.occlusionState.contains(.visible),
                    frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(),
                    pointerDown: !interactive && NSEvent.pressedMouseButtons != 0)
                switch decision {
                case .wait:
                    do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                case .cancel:
                    let active = NSApp.isActive
                    let key = window.isKeyWindow
                    let visible = window.isVisible && window.occlusionState.contains(.visible)
                    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
                    directLog.notice("Setup cancelled before window readiness: active \(active, privacy: .public), key \(key, privacy: .public), visible \(visible, privacy: .public), frontmost \(front, privacy: .public)")
                    self?.endSession(.focus)
                    return
                case .connect:
                    guard let self, !Task.isCancelled else { return }
                    self.pendingResume = nil
                    // Only a deliberate setup can yield to Tactile's own panel.
                    if interactive { self.removeObservations() }
                    let elapsed = Int((ProcessInfo.processInfo.systemUptime - began) * 1000)
                    directLog.notice("Window ready after \(elapsed, privacy: .public) ms")
                    do { try self.setup(in: view, interactive: interactive) }
                    catch { self.ended(error as? DirectEnd ?? .transport) }
                    return
                }
            }
        }
        status(.connecting)
    }

    private func setup(in view: NSView, interactive: Bool) throws {
        guard channel == nil, pendingResume == nil else { throw DirectEnd.busy }
        let original = try DirectSurface.read(view)
        let link = try DirectChannel.connect(setup: true)
        channel = link
        let began = ProcessInfo.processInfo.systemUptime
        link.onEnd = { [weak self] reason in self?.ended(reason) }
        link.onTick = { [weak link, weak view] in
            if view?.window == nil || ProcessInfo.processInfo.systemUptime - began > 65 {
                link?.finish(.timeout)
            }
        }
        var activation = ApprovalActivation(interactive: interactive)
        link.onMessage = { [weak self, weak link, weak view] packet in
            guard let self, let link, let view else {
                link?.finish(.invalid)
                return
            }
            if case .waitingForPanel = packet {
                guard !interactive, let window = view.window else { link.finish(.invalid); return }
                // The original silent attempt still observes focus loss and close.
                // Moving these controls also invalidates the pending surface.
                for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                             NSWindow.didChangeScreenNotification, NSWindow.willBeginSheetNotification] {
                    self.observations.append(NotificationCenter.default.addObserver(
                        forName: name, object: window, queue: .main
                    ) { [weak link] _ in
                        MainActor.assumeIsolated { link?.finish(.focus) }
                    })
                }
                link.onMessage = nil
                link.onEnd = { [weak self, weak view] reason in
                    guard let self else { return }
                    // Only the service's device-change signal starts a new silent
                    // request. Stop, Forget, loss of focus and EOF are terminal.
                    guard reason == .panelReady else { self.ended(reason); return }
                    guard let view else { self.ended(.focus); return }
                    self.removeObservations()
                    self.channel = nil
                    do {
                        guard try DirectSurface.read(view) == original else { throw DirectEnd.focus }
                        try self.resumeIfAllowed(in: view)
                    } catch { self.ended(error as? DirectEnd ?? .transport) }
                }
                link.waitForPanel()
                self.status(.waitingForPanel)
                return
            }
            if case .presentingApproval = packet {
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                do {
                    guard try activation.shouldActivate(callerInFront: front == getpid(),
                                                        serviceInFront: front == link.pid) else { return }
                    guard try DirectSurface.read(view) == original,
                          let service = NSRunningApplication(processIdentifier: link.pid) else {
                        throw DirectEnd.focus
                    }
                    NSApp.yieldActivation(to: service)
                    service.activate(options: [])
                } catch { link.finish(error as? DirectEnd ?? .invalid) }
                return
            }
            guard case .approved = packet else { link.finish(.invalid); return }
            // Tactile can briefly take focus for its own approval panel. No
            // frames are accepted until the exact original view is key again.
            link.onMessage = { [weak link] _ in link?.finish(.invalid) }
            let approved = ProcessInfo.processInfo.systemUptime
            link.onTick = { [weak self, weak link, weak view] in
                guard let self, let link, let view,
                      ProcessInfo.processInfo.systemUptime - approved < 5 else {
                    link?.finish(.focus)
                    return
                }
                guard NSApp.isActive, view.window?.isKeyWindow == true else { return }
                do {
                    guard try DirectSurface.read(view) == original else { throw DirectEnd.geometry }
                    try self.register(link, in: view, registration: original)
                } catch { link.finish(error as? DirectEnd ?? .invalid) }
            }
            link.onTick?()
        }
        guard link.send(.setup(original, interactive: interactive)) else {
            link.finish(.transport, notify: false)
            // Both paths already reported the failure through onEnd.
            return
        }
        if interactive {
            directLog.notice("Interactive setup request sent")
        } else {
            directLog.notice("Automatic setup request sent after window readiness")
        }
    }

    private func register(_ link: DirectChannel, in view: NSView, registration: DirectSurface) throws {
        removeObservations()
        self.view = view
        surface = registration
        channel = link
        link.onEnd = { [weak self] reason in self?.ended(reason) }
        link.onMessage = { [weak self] message in self?.receive(message) }
        link.onTick = { [weak self] in self?.validate() }
        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification,
                     NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification] {
            observations.append(center.addObserver(forName: name, object: view.window, queue: .main) { [weak link] _ in
                MainActor.assumeIsolated { link?.finish(.focus) }
            })
        }
        for name in [NSApplication.didChangeScreenParametersNotification] {
            observations.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak link] _ in
                MainActor.assumeIsolated { link?.finish(.focus) }
            })
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSWindow.willBeginSheetNotification,
                     NSWindow.didEndSheetNotification, NSApplication.didBecomeActiveNotification,
                     NSApplication.didResignActiveNotification] {
            let appEvent = name == NSApplication.didBecomeActiveNotification || name == NSApplication.didResignActiveNotification
            let resign = name == NSApplication.didResignActiveNotification || name == NSWindow.didResignKeyNotification
                || name == NSWindow.willBeginSheetNotification
            observations.append(center.addObserver(forName: name, object: appEvent ? nil : view.window,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if resign { self?.setAvailable(false) }
                    else { self?.validate() }
                }
            })
        }
        guard link.send(.request(registration)) else {
            link.finish(.transport, notify: false)
            throw DirectEnd.transport
        }
        directLog.notice("Client registration sent")
        status(.connecting)
    }

    /// Convert a batch point to the registered view's 0...1 top-left space.
    public func position(inView point: DirectPoint) -> CGPoint? { surface?.relative(point.position) }

    public func stop() { endSession(.stopped) }

    private func endSession(_ reason: DirectEnd) {
        if let pendingResume {
            pendingResume.cancel()
            self.pendingResume = nil
            ended(reason)
        } else {
            channel?.finish(reason)
        }
    }

    deinit {
        pendingResume?.cancel()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        for token in observations { NotificationCenter.default.removeObserver(token) }
    }

    private func cancelCaptures(_ reason: DirectEnd) {
        if let changes = receiver?.interrupt(reason, now: ProcessInfo.processInfo.systemUptime),
           !changes.events.isEmpty { batch(changes) }
    }

    private func setAvailable(_ value: Bool) {
        guard let channel, receiver != nil, availability.change(to: value) else { return }
        guard channel.sendAvailability(value) else { channel.finish(.transport); return }
        if !value { cancelCaptures(.focus) }
    }

    private func validate() {
        guard let view, let surface, view.window != nil else { channel?.finish(.stopped); return }
        // A registered window being in the background is ordinary.
        guard let current = try? DirectSurface.read(view, logRefusal: false) else {
            setAvailable(false)
            return
        }
        guard current == surface else { channel?.finish(.geometry); return }
        setAvailable(true)
    }

    private func receive(_ message: DirectMessage) {
        guard let channel, let surface else { return }
        switch message {
        case .ready(let source) where receiver == nil && source.display == surface.display:
            receiver = DirectReceiver(source: source)
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Maintaining a registered touch window")
            validate()
            guard self.channel === channel else { return }
            directLog.notice("Client session open")
            status(.ready(source))
        case .availability(let value, _) where receiver != nil:
            guard availability.confirm(value) else { channel.finish(.invalid); return }
        case .interrupted(let reason) where receiver != nil:
            guard reason == .focus || reason == .covered || reason == .leftControls else {
                channel.finish(.invalid)
                return
            }
            cancelCaptures(reason)
        case .frame(let frame):
            validate()
            guard self.channel === channel else { return }
            let now = ProcessInfo.processInfo.systemUptime
            do {
                guard let changes = try receiver?.receive(frame, now: now, deliver: availability.canDeliver)
                else { throw DirectEnd.invalid }
                if availability.canDeliver { batch(changes) }
            } catch {
                let reason = error as? DirectEnd ?? .invalid
                if reason == .timeout {
                    directLog.notice("Timeout on receipt: frame age ms \((now - frame.time) * 1000, privacy: .public)")
                }
                channel.finish(reason)
            }
        default: channel.finish(.invalid)
        }
    }

    private func removeObservations() {
        for token in observations { NotificationCenter.default.removeObserver(token) }
        observations.removeAll()
    }

    private func ended(_ reason: DirectEnd) {
        removeObservations()
        if let changes = receiver?.cancel(reason, now: ProcessInfo.processInfo.systemUptime), !changes.events.isEmpty {
            batch(changes)
        }
        receiver = nil
        availability = DirectAvailability()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        channel = nil
        surface = nil
        view = nil
        status(.ended(reason))
    }
}
