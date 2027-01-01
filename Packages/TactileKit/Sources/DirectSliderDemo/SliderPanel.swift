import AppKit
import TactileDirect
import os

/// A local instrument panel. Network access only for an explicit first install.
@MainActor
public final class SliderPanel: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private lazy var window = SliderWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
    private let tracks = Tracks()
    private let label = NSTextField(labelWithString: "Choose Set Up Multi-Touch to ask Tactile for access.")
    private(set) lazy var setupButton = NSButton(title: "Set Up Multi-Touch", target: self, action: #selector(setup))
    private var setupTask: Task<Void, Never>?
    private var requestOnReturn = false
    private var silent = false
    private var requestingApproval = false
    private var isTactile: (NSRunningApplication) -> Bool = { _ in false }
    private var runningAppsObservation: NSKeyValueObservation?
    private var launchObservation: NSKeyValueObservation?
    private var observedService: NSRunningApplication?
    private var launchHandled = false
    private var recovery = SliderRecovery()
    private let windowReturn = DirectWindowReturn()
    private(set) var scheduledReturn: DispatchWorkItem?
    // Standby keeps the operator's intent, never a background input channel.
    private enum Connection { case idle, standby, waitingToRetry, running }
    private var connection: Connection = .idle {
        didSet {
            toggle.title = connection == .idle ? Self.manualTitle : "Stop"
            toggle.toolTip = connection == .idle ? Self.manualHint : nil
            setupButton.isEnabled = connection == .idle && setupTask == nil
            setupButton.isHidden = connection != .idle
        }
    }
    var statusText: String { label.stringValue }
    private static let manualTitle = "Use Manual Grant"
    private(set) lazy var toggle: NSButton = ConnectButton(title: SliderPanel.manualTitle, target: self, action: #selector(connect))
    private lazy var client: DirectClient = DirectClient(onBatch: { [weak self] batch in
        guard let self else { return }
        self.tracks.bank.apply(batch) { self.client.position(inView: $0) }
        self.tracks.needsDisplay = true
        self.label.stringValue = self.tracks.bank.owners.isEmpty ? "Direct • Drag two or more tracks"
            : "Direct • \(self.tracks.bank.owners.count) captured"
    }, onStatus: { [weak self] status in
        guard let self else { return }
        // Remember placement only after Tactile has accepted this window.
        // A screen preference never grants access.
        if case .ready(let source) = status, let uuid = Self.screenUUID(source.display) {
            UserDefaults.standard.set(uuid, forKey: Self.lastScreen)
        }
        self.handle(status)
    })

    func handle(_ status: DirectStatus) {
        switch status {
        case .connecting:
            connection = .running
            if self.silent {
                if !recovery.awaitingFocus {
                    label.stringValue = "Checking saved access…"
                }
                return
            }
            self.label.stringValue = self.requestingApproval
                ? "Look for Tactile’s approval on this screen. Stay in these two apps."
                : "Connecting… Lift your fingers."
        case .waitingForPanel:
            label.stringValue = "Waiting for the paired touchscreen. Tap it once and lift."
        case .ready:
            windowReturn.cancel()
            self.recovery.connected()
            self.requestingApproval = false
            self.silent = false
            self.label.stringValue = "Direct • Drag two or more tracks"
        case .ended(let reason):
            self.tracks.bank.reset()
            self.tracks.needsDisplay = true
            let wasConnected = self.recovery.wasConnected
            self.recovery.ended(reason, silent: self.silent)
            connection = recovery.awaitingFocus ? .standby : .idle
            self.setupButton.title = self.recovery.button
            label.stringValue = silent ? Self.resumeHint(reason)
                : requestingApproval ? Self.setupHint(reason) : Self.endHint(reason, wasConnected: wasConnected)
            self.requestingApproval = false
            self.silent = false
            if recovery.awaitingFocus {
                // This window remains enabled while its delivery session is
                // gone. The SDK also handles a foreground event we just missed.
                scheduledReturn?.cancel()
                scheduledReturn = nil
                label.stringValue = reason == .covered ? "Move other windows off the sliders." : Self.endHint(.focus)
                windowReturn.arm(in: window) { [weak self] in
                    guard let self, self.connection == .standby, self.recovery.canReturn else { return }
                    self.scheduleReturn()
                }
            } else if reason == .device && wasConnected && recovery.canReturn {
                // One silent check after device loss. Only a remembered app
                // can wait for the panel, and another refusal cannot loop.
                label.stringValue = "Checking the paired touchscreen…"
                scheduleReturn(retryAfter: 0.1)
            } else if recovery.consumeRetry() {
                label.stringValue = reason == .leftControls
                    ? "A finger left the sliders. Lift your fingers to resume."
                    : "Reconnecting… Choose Stop to cancel."
                scheduleReturn(retryAfter: recovery.retryDelay)
            } else {
                windowReturn.cancel()
            }
        }
    }

    private static let manualHint = "Only for a one-session grant already made in Tactile Settings."

    public override init() { super.init() }

    private static let lastScreen = "lastDirectDisplayUUID"

    private static func screenUUID(_ id: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id) else { return nil }
        return CFUUIDCreateString(nil, uuid.takeRetainedValue()) as String
    }

    static func launchOrigin(saved: String?, screens: [(String, CGRect)], size: CGSize) -> CGPoint? {
        guard let saved, !saved.isEmpty else { return nil }
        let matches = screens.filter { $0.0 == saved }
        guard matches.count == 1, let frame = matches.first?.1,
              frame.width >= size.width, frame.height >= size.height else { return nil }
        return CGPoint(x: frame.minX + floor((frame.width - size.width) / 2),
                       y: frame.minY + floor((frame.height - size.height) / 2))
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        directLog.notice("Slider app started")
        _ = prepareSliderLayout()
        window.delegate = self
        observeWorkspace(NSWorkspace.shared.notificationCenter)
        // A menu-bar app can start without activating. Observe the actual
        // process list as well as the workspace launch notification.
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.initial, .new]) {
            [weak self] _, _ in
            Task { @MainActor in
                self?.observeService(NSRunningApplication.runningApplications(
                    withBundleIdentifier: DirectInstallation.identifier).first)
            }
        }
        let screens = NSScreen.screens.compactMap { screen -> (String, CGRect)? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = Self.screenUUID(id.uint32Value) else { return nil }
            return (uuid, screen.visibleFrame)
        }
        if let origin = Self.launchOrigin(saved: UserDefaults.standard.string(forKey: Self.lastScreen),
                                          screens: screens, size: window.frame.size) {
            window.setFrameOrigin(origin)
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        directLog.notice("Slider window shown: \(self.window.isVisible, privacy: .public), key: \(self.window.isKeyWindow, privacy: .public)")
    }

    func prepareSliderLayout() -> NSView {
        tracks.onPress = { [weak self] in
            guard let self, self.connection == .standby || self.recovery.wasConnected,
                  self.window.attachedSheet == nil else { return }
            // Only a local press may request activation. Never turn it
            // into a slider change or a new request for permission.
            if self.window.isVisible && (!self.window.isKeyWindow || !NSApp.isActive) {
                NSApp.activate()
                self.window.makeKeyAndOrderFront(nil)
            }
            if self.connection == .standby { self.scheduleReturn() }
        }
        window.title = "Independent sliders"
        window.isReleasedWhenClosed = false
        window.contentMinSize = CGSize(width: 520, height: 360)
        let content = NSView()
        window.contentView = content
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 2
        toggle.toolTip = Self.manualHint
        for view in [label, toggle, setupButton, tracks] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            setupButton.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            setupButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            toggle.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            toggle.centerYAnchor.constraint(equalTo: setupButton.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            label.topAnchor.constraint(equalTo: setupButton.bottomAnchor, constant: 6),
            // Reserve two lines. Changing the status must never move registered controls.
            label.heightAnchor.constraint(equalToConstant: 38),
            tracks.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            tracks.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            tracks.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
            tracks.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24)
        ])
        return tracks
    }

    static func setupHint(_ reason: DirectEnd) -> String {
        switch reason {
        case .invalid: "Tactile couldn’t verify the app, publisher or window. Check the display and use the latest official apps."
        case .rejected: "Access wasn’t granted. Wait one minute, then choose Set Up Multi-Touch."
        case .timeout, .focus: "Bring the sliders to the front. If approval closed, wait one minute before trying again."
        case .transport: "Bring the sliders to the front, then choose Set Up Multi-Touch. Keep Tactile open."
        case .busy: "Finish the current request, then choose Set Up Multi-Touch."
        default: connectionHint(reason)
        }
    }

    static func resumeHint(_ reason: DirectEnd) -> String {
        switch reason {
        case .rejected: "Choose Set Up Multi-Touch to ask Tactile for access."
        case .transport: "Keep Tactile open, bring the sliders to the front and choose Reconnect."
        case .geometry: connectionHint(reason)
        case .covered, .device, .focus, .busy, .timeout: endHint(reason)
        default: connectionHint(reason)
        }
    }

    static func endHint(_ reason: DirectEnd, wasConnected: Bool = false) -> String {
        switch reason {
        case .invalid where wasConnected: "Connection ended. Choose Reconnect."
        case .focus: "Tap a slider to return, then drag."
        case .busy: "The gesture took too long to finish. Lift your fingers and choose Reconnect."
        case .device: connectionHint(reason)
        case .covered: connectionHint(reason)
        case .outside: "A touch started outside the sliders. Choose Reconnect to resume."
        case .leftControls: "A finger left the sliders. Lift your fingers before the next drag."
        case .stopped: "Direct touches are off. Choose Reconnect to use saved access."
        case .timeout, .transport: "Connection interrupted. Keep Tactile open and choose Reconnect."
        default: connectionHint(reason)
        }
    }

    static func connectionHint(_ reason: DirectEnd) -> String {
        switch reason {
        case .focus: "Bring the full slider window to the front."
        case .geometry: "Move this window fully onto the paired display."
        case .transport: "No manual grant found. Choose Set Up Multi-Touch to request access."
        case .invalid: "Couldn’t verify the local Tactile connection."
        case .busy: "Already connected. Stop before reconnecting."
        case .covered: "Show all sliders. Move Settings or other windows aside."
        case .device: "Move this window to the paired display. Check touch settings in Tactile."
        case .panelReady: "Checking saved access…"
        case .timeout: "Connection expired. Choose this app again."
        case .rejected: "Lift all fingers and check the touch settings."
        case .stopped: "Stopped. Lift all fingers."
        case .firstTouch: "Tap a blank spot on the touchscreen once, lift, then try again."
        case .outside, .leftControls: endHint(reason)
        }
    }

    @objc private func setup() {
        guard setupTask == nil, connection == .idle else { return }
        cancelReturn()
        if recovery.offersReconnect {
            recovery.userStarted()
            resume()
            return
        }
        directLog.notice("Set Up Multi-Touch pressed")
        label.stringValue = "Checking Tactile…"
        setupButton.isEnabled = false
        toggle.isEnabled = false
        setupTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.setupTask = nil
                self.toggle.isEnabled = true
                self.setupButton.isEnabled = self.connection == .idle
            }
            let state = await DirectInstallation.check()
            guard !Task.isCancelled else { return }
            guard self.window.isKeyWindow else {
                self.label.stringValue = Self.connectionHint(.focus)
                return
            }
            let alert = NSAlert()
            alert.messageText = "Move several sliders at once"
            let intro = "Tactile lets each finger control a separate slider. You can still use a mouse without it.\n\n"
            switch state {
            case .untrusted:
                self.label.stringValue = "Can’t verify Tactile. Check the installed copy."
                return
            case .missing:
                alert.informativeText = intro + "Download the official app, verify it, install it in your account’s Applications folder and open it. Follow the Mac prompts and pair your screen in Tactile, then return here."
                alert.addButton(withTitle: "Download & Install Tactile")
            case .update:
                alert.informativeText = intro + "Choose Check for Updates in Tactile. Return here after updating to version 0.8.0 or later."
                alert.addButton(withTitle: "Open Tactile to Update")
            case .ready:
                alert.informativeText = intro + "Tactile will check this screen and ask for approval if needed. If setup opens, finish pairing the touchscreen, then return here."
                alert.addButton(withTitle: "Continue")
            }
            alert.addButton(withTitle: "Not Now")
            guard await alert.beginSheetModal(for: self.window) == .alertFirstButtonReturn,
                  !Task.isCancelled else {
                self.label.stringValue = "Setup cancelled. Choose Set Up Multi-Touch to try again."
                return
            }
            directLog.notice("Setup explanation accepted")
            self.recovery.userStarted()
            do {
                if state == .ready && DirectInstallation.isRunning {
                    self.request()
                    return
                }
                self.label.stringValue = "Finish setup in Tactile, then return here."
                if state == .missing {
                    try await DirectInstallation.downloadAndInstall { [weak self] step in
                        let text: String
                        switch step {
                        case .checking: text = "Checking the official release…"
                        case .downloading: text = "Downloading Tactile…"
                        case .verifying: text = "Checking the download and signature…"
                        case .installing: text = "Installing in your Applications folder…"
                        case .opening: text = "Opening Tactile. Finish setup and return here."
                        }
                        self?.label.stringValue = text
                    }
                } else {
                    try await DirectInstallation.open()
                }
                if state == .update { return }
                self.requestOnReturn = true
                if self.window.isKeyWindow && NSApp.isActive { self.request() }
            } catch is CancellationError {
                self.label.stringValue = "Setup cancelled. Choose Set Up Multi-Touch to try again."
            } catch { self.label.stringValue = error.localizedDescription }
        }
    }

    private func request() {
        requestOnReturn = false
        silent = false
        recovery.userStarted()
        requestingApproval = true
        do { try client.requestAccess(in: tracks) }
        catch {
            requestingApproval = false
            label.stringValue = Self.setupHint(error as? DirectEnd ?? .invalid)
        }
    }

    public func applicationDidBecomeActive(_ notification: Notification) {
        scheduleReturn()
    }

    func observeWorkspace(_ center: NotificationCenter, isTactile: @escaping (NSRunningApplication) -> Bool = {
        $0.bundleIdentifier == DirectInstallation.identifier
    }) {
        self.isTactile = isTactile
        center.addObserver(self, selector: #selector(workspaceLaunched(_:)),
            name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(workspaceActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    @objc private func workspaceLaunched(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              isTactile(app) else { return }
        observeService(app, launched: true)
    }

    func observeService(_ app: NSRunningApplication?, launched: Bool = false) {
        if observedService != app {
            launchObservation = nil
            launchHandled = false
            observedService = app
        }
        guard let app, !launchHandled else { return }
        if !launched && !app.isFinishedLaunching {
            guard launchObservation == nil else { return }
            launchObservation = app.observe(\.isFinishedLaunching, options: [.initial, .new]) {
                [weak self] service, _ in
                guard service.isFinishedLaunching else { return }
                Task { @MainActor in
                    guard self?.observedService == service else { return }
                    self?.observeService(service, launched: true)
                }
            }
            return
        }
        launchHandled = true
        launchObservation = nil
        guard !requestOnReturn, setupTask == nil, connection != .running else { return }
        // A launch notification is only a wake-up. The SDK authenticates
        // the actual service and checks the foreground window independently.
        scheduleReturn()
    }

    @objc private func workspaceActivated(_ note: Notification) {
        let current = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if current?.processIdentifier == getpid() { scheduleReturn() }
    }

    public func windowDidBecomeKey(_ notification: Notification) { scheduleReturn() }
    public func windowDidEndLiveResize(_ notification: Notification) { scheduleReturn() }
    public func windowDidMove(_ notification: Notification) { scheduleReturn() }
    public func windowDidDeminiaturize(_ notification: Notification) { scheduleReturn() }
    public func windowDidEndSheet(_ notification: Notification) { scheduleReturn() }
    public func windowDidChangeOcclusionState(_ notification: Notification) {
        if connection == .standby && window.occlusionState.contains(.visible) { scheduleReturn() }
    }

    public func windowDidResignKey(_ notification: Notification) {
        cancelReturn()
    }

    public func applicationDidResignActive(_ notification: Notification) {
        cancelReturn()
    }

    private func cancelReturn(_ reason: DirectEnd = .focus) {
        if reason == .stopped { windowReturn.cancel() }
        scheduledReturn?.cancel()
        scheduledReturn = nil
        // Between attempts there is no client channel to emit an end.
        if connection == .waitingToRetry { handle(.ended(reason)) }
    }

    private func scheduleReturn(retryAfter delay: TimeInterval? = nil) {
        // A window move can reach the delegate before it ends the channel.
        // Check running at execution, but never shorten a scheduled retry.
        guard connection != .waitingToRetry, recovery.canReturn else { return }
        scheduledReturn?.cancel()
        if delay != nil { connection = .waitingToRetry }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scheduledReturn = nil
            guard self.connection != .running, self.recovery.canReturn else { return }
            guard self.setupTask == nil, self.window.isKeyWindow,
                  self.window.attachedSheet == nil, !self.window.inLiveResize else {
                self.cancelReturn()
                return
            }
            if self.requestOnReturn && delay == nil {
                guard NSApp.isActive else { return }
                self.request()
                return
            }
            guard DirectInstallation.isRunning else {
                if self.connection == .standby { self.handle(.ended(.transport)) }
                else { self.cancelReturn(.transport) }
                return
            }
            self.resume()
        }
        scheduledReturn = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (delay ?? 0.1), execute: work)
    }

    private func resume() {
        windowReturn.cancelPendingAttempt()
        silent = true
        do { try client.resumeIfAllowed(in: tracks) }
        catch {
            if connection == .waitingToRetry || connection == .standby {
                handle(.ended(error as? DirectEnd ?? .transport))
                return
            }
            silent = false
            label.stringValue = Self.resumeHint(error as? DirectEnd ?? .transport)
        }
    }

    @objc private func connect() {
        let previous = connection
        cancelReturn(.stopped)
        if previous == .standby { handle(.ended(.stopped)); return }
        if previous == .waitingToRetry { return }
        if previous == .running { client.stop(); return }
        recovery.userStarted()
        directLog.notice("Manual grant action received")
        do { try client.start(in: tracks) }
        catch {
            let reason = error as? DirectEnd ?? .invalid
            directLog.error("Connect failed: \(reason.rawValue, privacy: .public)")
            label.stringValue = Self.connectionHint(reason)
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    public func applicationWillTerminate(_ notification: Notification) {
        runningAppsObservation = nil
        launchObservation = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        cancelReturn(.stopped)
        setupTask?.cancel()
        client.stop()
    }
}

/// Never replay a drag, prompt on activation or loop on a refusal.
struct SliderRecovery {
    private(set) var wasConnected = false
    private(set) var awaitingFocus = false
    private(set) var offersReconnect = false
    private(set) var canReturn = true
    private var retry = false
    private var retried = false
    private var readyAt: TimeInterval?
    private var timeoutAttempts = 0
    private var recoveringTimeout = false
    private(set) var retryDelay: TimeInterval = 0.1
    var button: String { offersReconnect ? "Reconnect" : "Set Up Multi-Touch" }

    mutating func userStarted() { self = Self() }
    mutating func connected(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // A brief ready/timeout cycle must not replenish the retry budget.
        readyAt = now
        awaitingFocus = false
        recoveringTimeout = false
        retry = false
        retried = false
        canReturn = true
        offersReconnect = false
        wasConnected = true
    }

    mutating func ended(_ reason: DirectEnd, silent: Bool,
                        at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard canReturn else { return }
        if let readyAt, now - readyAt >= 30 { timeoutAttempts = 0 }
        readyAt = nil
        retryDelay = 0.1
        retry = !retried && (reason == .leftControls || (silent && reason == .busy))
        // Only a previously open session or its own silent retry can recover.
        // Never repeat an approval prompt, a refusal, or an explicit Stop.
        let returning = wasConnected || awaitingFocus || recoveringTimeout || retried
        // A temporary obstruction is a routing change. Keep waiting for
        // eligibility, but never turn a one-off prompt into a saved grant.
        awaitingFocus = ((returning || silent) && (reason == .focus || reason == .covered))
            || (returning && silent && reason == .busy && retried)
        if awaitingFocus { retry = false }
        let continuing = recoveringTimeout && silent
        recoveringTimeout = false
        if reason == .timeout, wasConnected || continuing || (silent && returning),
           timeoutAttempts < 3 {
            // If setup itself keeps timing out, the driver may still be
            // suspended. Leave the last attempt until after two 2 s setup
            // deadlines plus the backoffs. A live session that briefly
            // reconnected keeps the shorter delay.
            retryDelay = [0.25, 0.5, continuing ? 4.5 : 1.0][timeoutAttempts]
            timeoutAttempts += 1
            recoveringTimeout = true
            retry = true
        }
        canReturn = reason != .stopped && reason != .outside
        switch reason {
        case .focus, .rejected, .firstTouch: offersReconnect = false
        case .invalid: offersReconnect = wasConnected
        default: offersReconnect = true
        }
        wasConnected = false
    }

    mutating func consumeRetry() -> Bool {
        guard retry else { return false }
        retry = false
        retried = true
        return true
    }
}

// Observe this window only. No global input monitor or event data.
@MainActor
private final class SliderWindow: NSWindow {
    private var reportedPress = false

    override func becomeKey() {
        super.becomeKey()
        directLog.notice("Slider window became key")
    }

    override func sendEvent(_ event: NSEvent) {
        if !reportedPress && [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
            reportedPress = true
            directLog.notice("First mouse down in slider window")
        }
        super.sendEvent(event)
    }
}

@MainActor
private final class ConnectButton: NSButton {
    private var reportedDraw = false

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if !reportedDraw {
            reportedDraw = true
            directLog.notice("Connect drawn, enabled: \(self.isEnabled, privacy: .public)")
        }
    }

    override func mouseDown(with event: NSEvent) {
        directLog.notice("Press reached slider button")
        super.mouseDown(with: event)
    }
}

@MainActor
private final class Tracks: NSView {
    var bank = SliderBank(count: 4)
    var onPress: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width / CGFloat(bank.levels.count)
        for (index, level) in bank.levels.enumerated() {
            let center = width * (CGFloat(index) + 0.5)
            let active = bank.owners.values.contains(index)
            let lane = CGRect(x: center - width * 0.36, y: 0, width: width * 0.72, height: bounds.height)
            let colour: NSColor = active ? .systemTeal : .secondaryLabelColor
            colour.withAlphaComponent(active ? 0.17 : 0.07).setFill()
            NSBezierPath(roundedRect: lane, xRadius: 14, yRadius: 14).fill()
            colour.setFill()
            NSBezierPath(rect: CGRect(x: center - 2, y: 12, width: 4, height: bounds.height - 24)).fill()
            let y = max(14, min(bounds.height - 14, level * bounds.height))
            let knob = CGRect(x: center - 34, y: y - 13, width: 68, height: 26)
            NSBezierPath(roundedRect: knob, xRadius: 6, yRadius: 6).fill()
            let value = "\(Int((level * 100).rounded()))" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold),
                .foregroundColor: NSColor.windowBackgroundColor
            ]
            value.draw(at: CGPoint(x: center - value.size(withAttributes: attributes).width / 2, y: y - 9),
                       withAttributes: attributes)
        }
    }
}
