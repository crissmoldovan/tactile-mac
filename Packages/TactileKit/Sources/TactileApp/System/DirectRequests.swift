import AppKit
import ApplicationServices
import Observation
import SwiftUI
import TactileDirect
import TactileScreens
import os

/// The request uses Quartz desktop points (top left), while AppKit positions
/// windows from the bottom left. Convert within the verified display only.
enum ApprovalPlacement {
    static func origin(for surface: DirectSurface, displayID: UInt32,
                       frame: CGRect, visible: CGRect, size: CGSize) -> CGPoint? {
        guard surface.valid, surface.display == displayID, frame.size == surface.screen.size,
              frame.contains(visible), size.width > 0, size.height > 0,
              size.width <= visible.width, size.height <= visible.height else { return nil }
        let x = frame.minX + (surface.bounds.midX - surface.screen.minX)
        let y = frame.maxY - (surface.bounds.midY - surface.screen.minY)
        return CGPoint(x: min(max(visible.minX, x - size.width / 2), visible.maxX - size.width),
                       y: min(max(visible.minY, y - size.height / 2), visible.maxY - size.height))
    }
}

/// Separate from the manual one-shot listener. An authenticated setup connection
/// has no access to input until the service has granted and rechecked the window.
@MainActor @Observable
final class DirectRequests {
    static let shared = DirectRequests()
    private let store: ApprovalStorage
    private(set) var approvals = DirectApprovals()
    private(set) var problem = ""
    private(set) var problemPanel: TouchscreenID?
    private(set) var resetOfferedFor: TouchscreenID?
    // Each authenticated window owns its channel independently of the
    // foreground selection. No client-supplied identifier grants access.
    private(set) var registrations: [UInt32: DirectAccess] = [:]
    private var listener: DirectListener?

    // A wait has no router entry, approval prompt, timer or activity assertion.
    // It only retains a private way to notify this specific authenticated app.
    private struct PanelWait {
        let scope: DirectApproval
        let surface: DirectSurface
        let pid: pid_t
        let finish: (DirectEnd) -> Void
    }
    private var waits: [UUID: PanelWait] = [:]

    func hasWindows(on id: TouchscreenID) -> Bool {
        registrations.values.contains { $0.selected == id } || waits.values.contains { $0.scope.panel == id }
    }

    private func stopWaits(where matches: (DirectApproval) -> Bool) {
        for (key, wait) in waits where matches(wait.scope) {
            waits[key] = nil
            wait.finish(.stopped)
        }
    }

    func stopWindows(on id: TouchscreenID) {
        stopWaits { $0.panel == id }
        for entry in Array(registrations.values) where entry.selected == id { entry.stop() }
        if pendingScope?.panel == id { pending?.finish(.stopped) }
    }

    private func stopAllWindows() {
        stopWaits { _ in true }
        for entry in Array(registrations.values) { entry.stop() }
    }
    var automaticSetupAvailable: Bool { listener != nil }
    @ObservationIgnored private var pending: DirectChannel?
    @ObservationIgnored private var pendingScope: DirectApproval?
    @ObservationIgnored private var gate = ApprovalPromptGate()
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private weak var access: DirectAccess?

    init(store: ApprovalStorage = ApprovalStore()) { self.store = store }

    func start(_ service: DirectAccess) {
        access = service
        approvals = (try? store.read()) ?? DirectApprovals()
        listener = try? DirectListener(setupRequest: { [weak self] channel in self?.receive(channel) })
    }

    func shutdown() {
        access?.model?.directDevicesChanged = nil
        stopAllWindows()
        listener?.stop()
        listener = nil
        pending?.finish(.stopped)
    }

    func forget(_ scope: DirectApproval) {
        stopWaits { $0 == scope }
        for entry in Array(registrations.values) where entry.approved == scope { entry.stop() }
        if pendingScope == scope { pending?.finish(.stopped) }
        do {
            var current = try store.read()
            current.forget(scope)
            try store.write(current)
            refresh(current)
        } catch {
            problemPanel = scope.panel
            problem = "Access stopped, but the saved approval couldn’t be removed. Unlock the Mac and try again."
        }
    }

    private func refresh(_ current: DirectApprovals) {
        approvals = current
        problem = ""
        problemPanel = nil
        resetOfferedFor = nil
    }

    /// Only after a separate confirmation for all screens. A locked store or
    /// one that became readable again must never be treated as corrupt.
    func resetUnreadableApprovals(for id: TouchscreenID) {
        guard resetOfferedFor == id else { return }
        do {
            do {
                refresh(try store.read())
                problem = "Approvals are readable again. Nothing was removed. Try forgetting this touchscreen again."
            } catch is DecodingError {
                try store.write(DirectApprovals())
                stopAllWindows()
                pending?.finish(.stopped)
                refresh(DirectApprovals())
                problem = "App approvals were reset. You can now forget this touchscreen."
            }
            problemPanel = id
        } catch {
            problemPanel = id
            problem = "Couldn’t reset saved approvals. Unlock the Mac and try again."
        }
    }

    /// Delete approvals before removing the settings entry that lets someone
    /// revoke them. A failed write must leave that entry reachable for retry.
    func forgetPanel(_ id: TouchscreenID) -> Bool {
        stopWindows(on: id)
        if access?.selected == id { access?.stop() }
        do {
            var current = try store.read()
            let matches = current.items.filter { $0.panel == id }
            for entry in matches { current.forget(entry) }
            if !matches.isEmpty { try store.write(current) }
            refresh(current)
            return true
        } catch is DecodingError {
            problemPanel = id
            resetOfferedFor = id
            problem = "Tactile can’t read saved app approvals. Try a newer version or reset approvals before forgetting this touchscreen."
            return false
        } catch ApprovalStore.Failure.unprovisioned {
            // This build cannot create or use remembered approvals.
            return true
        } catch {
            problemPanel = id
            resetOfferedFor = nil
            problem = "Couldn't remove saved approvals. Unlock the Mac and try forgetting the touchscreen again."
            return false
        }
    }

    private func receive(_ channel: DirectChannel) {
        guard pending == nil, access?.selected == nil else { channel.finish(.busy); return }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == channel.pid else {
            channel.finish(.focus)
            return
        }
        pending = channel
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                       reason: "Confirming a direct touch request")
        channel.onEnd = { [weak self] reason in
            guard let self else { return }
            if self.panel != nil {
                directLog.notice("Approval closed: \(reason.rawValue, privacy: .public)")
            }
            if let scope = self.pendingScope {
                self.gate.ended(scope, reason: reason, presented: self.panel != nil,
                                at: ProcessInfo.processInfo.systemUptime)
            }
            self.clear()
        }
        let began = ProcessInfo.processInfo.systemUptime
        channel.onTick = { [weak channel] in
            if ProcessInfo.processInfo.systemUptime - began > 2 { channel?.finish(.timeout) }
        }
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, let channel, case .setup(let surface, let interactive) = message,
                  surface.valid else { channel?.finish(.invalid); return }
            channel.onMessage = { [weak channel] _ in channel?.finish(.invalid) }
            self.evaluate(channel, surface: surface, interactive: interactive)
        }
    }

    enum Preparation {
        case refused(DirectEnd)
        case waiting(DirectApproval)
        case live(TouchPipeline)
    }

    func prepare(_ surface: DirectSurface, model: TactileModel, interactive: Bool,
                 identifier: String, team: String, signature: Data) -> Preparation {
        if let pipeline = model.directPipeline(on: surface.display),
           pipeline.driving.displayFrame == surface.screen { return .live(pipeline) }
        // Never subscribe an unknown caller, an interactive request or a
        // one-session grant. An absent panel still has a stored pairing.
        if !interactive, model.inputs.settings.isOn, model.inputs.isSessionActive,
           model.inputs.hasAccessibilityAccess, !model.inputs.isAsleep,
           let display = model.inputs.displays.first(where: { $0.displayID == surface.display }),
           display.frame == surface.screen, !display.uuid.isEmpty, !signature.isEmpty,
           let saved = try? store.read() {
            let matches = saved.items.filter { scope in
                guard scope.identifier == identifier, scope.team == team, scope.signature == signature,
                      scope.display == display.uuid,
                      let settings = model.inputs.settings.touchscreens[scope.panel], settings.isOn,
                      settings.pairing?.display.uuid == scope.display else { return false }
                return model.needsFirstDirectTouch(scope.panel) ||
                    !model.inputs.records.values.contains(scope.panel)
            }
            if matches.count == 1 { return .waiting(matches[0]) }
        }
        if model.needsFirstDirectTouch(on: surface.display) { return .refused(.firstTouch) }
        return .refused(.device)
    }

    /// Wake once on a model change, including the first report after USB
    /// enumeration. A wake is a hint to start over, never a registration.
    func awaitPanel(_ scope: DirectApproval, surface: DirectSurface, pid: pid_t,
                    model: TactileModel, finish: @escaping (DirectEnd) -> Void) -> UUID? {
        guard waits.count < 16,
              !waits.values.contains(where: { $0.pid == pid && $0.surface.window == surface.window })
        else { return nil }
        let key = UUID()
        waits[key] = PanelWait(scope: scope, surface: surface, pid: pid, finish: finish)
        model.directDevicesChanged = { [weak self, weak model] in
            guard let self, let model else { return }
            self.devicesChanged(model)
        }
        return key
    }

    private func devicesChanged(_ model: TactileModel) {
        for (key, wait) in waits {
            let scope = wait.scope
            let inputs = model.inputs
            let reason: DirectEnd
            if !inputs.settings.isOn || !inputs.isSessionActive || !inputs.hasAccessibilityAccess ||
                inputs.isAsleep || inputs.isQuitting ||
                inputs.settings.touchscreens[scope.panel]?.isOn != true ||
                inputs.settings.touchscreens[scope.panel]?.pairing?.display.uuid != scope.display {
                reason = .stopped
            } else if !inputs.displays.contains(where: {
                $0.displayID == wait.surface.display && $0.uuid == scope.display && $0.frame == wait.surface.screen
            }) {
                reason = .geometry
            } else if let pipeline = model.directPipeline(on: wait.surface.display) {
                guard pipeline.id == scope.panel, pipeline.driving.mapping.display.uuid == scope.display else {
                    waits[key] = nil
                    wait.finish(.rejected)
                    continue
                }
                reason = (try? store.read().decision(for: scope, interactive: false)) == .allow ? .panelReady : .rejected
            } else {
                continue
            }
            waits[key] = nil
            wait.finish(reason)
        }
    }

    private func wait(_ channel: DirectChannel, for scope: DirectApproval, surface: DirectSurface,
                      model: TactileModel) {
        guard let key = awaitPanel(scope, surface: surface, pid: channel.pid, model: model,
                                   finish: { channel.finish($0) }) else { channel.finish(.busy); return }
        channel.onEnd = { [weak self] _ in self?.waits[key] = nil }
        clear()
        guard channel.send(.waitingForPanel) else { channel.finish(.transport); return }
        channel.waitForPanel()
    }

    private func evaluate(_ channel: DirectChannel, surface: DirectSurface, interactive: Bool) {
        guard let access, access.selected == nil, let model = access.model,
              AXIsProcessTrusted() else { channel.finish(.device); return }
        let pipeline: TouchPipeline
        switch prepare(surface, model: model, interactive: interactive, identifier: channel.identity.identifier,
                       team: channel.identity.team, signature: channel.signature) {
        case .refused(let reason): channel.finish(reason); return
        case .waiting(let scope):
            wait(channel, for: scope, surface: surface, model: model)
            return
        case .live(let ready): pipeline = ready
        }
        let mapping = pipeline.driving
        let display = mapping.mapping.display
        let scope = DirectApproval(identifier: channel.identity.identifier, team: channel.identity.team,
                                   signature: channel.signature, panel: pipeline.id, display: display.uuid,
                                   label: channel.peerLabel)
        pendingScope = scope
        // The Connect tap may still be fading. Check the real window before
        // asking for permission, then repeat the checks during registration.
        let began = ProcessInfo.processInfo.systemUptime
        channel.onTick = { [weak self, weak channel, weak pipeline] in
            guard let self, let channel, let pipeline, self.pending === channel,
                  access.selected == nil, model.directPipeline(on: surface.display) === pipeline,
                  pipeline.driving == mapping, AXIsProcessTrusted() else { channel?.finish(.device); return }
            let elapsed = ProcessInfo.processInfo.systemUptime - began
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == channel.pid else {
                channel.finish(.focus)
                return
            }
            let decision = DirectHandoff.evaluate(idle: pipeline.canStartDirect, elapsed: elapsed,
                                                  automatic: !interactive) {
                let indicator = model.clearDirectOverlay(on: surface.display)
                return WindowEligibility.live(surface, pid: channel.pid, points: [],
                                              hiddenIndicator: indicator, blocked: { _ in })
            }
            switch decision {
            case .waiting: return
            case .refused(let reason): channel.finish(reason)
            case .ready:
                channel.onTick = nil
                self.decide(channel, surface: surface, scope: scope, pipeline: pipeline, interactive: interactive)
            }
        }
        channel.onTick?()
    }

    private func decide(_ channel: DirectChannel, surface: DirectSurface, scope: DirectApproval,
                        pipeline: TouchPipeline, interactive: Bool) {
        let saved = try? store.read()
        if let saved { approvals = saved }
        switch (saved ?? DirectApprovals()).decision(for: scope, interactive: interactive) {
        case .refuse: channel.finish(.rejected)
        case .allow: grant(channel, surface: surface, scope: scope, pipeline: pipeline)
        case .ask:
            guard let label = scope.label else { channel.finish(.invalid); return }
            guard gate.mayAsk(scope, at: ProcessInfo.processInfo.systemUptime) else {
                directLog.notice("Approval request paused after dismissal")
                channel.finish(.rejected)
                return
            }
            let screenKey = NSDeviceDescriptionKey("NSScreenNumber")
            guard let screen = NSScreen.screens.first(where: {
                ($0.deviceDescription[screenKey] as? NSNumber)?.uint32Value == surface.display
            }) else { channel.finish(.device); return }
            let mapping = pipeline.driving
            let began = ProcessInfo.processInfo.systemUptime
            var checkedPresentation = false
            channel.onTick = { [weak self, weak channel, weak pipeline] in
                guard let self, let pipeline, let channel,
                      self.access?.model?.directPipeline(on: surface.display) === pipeline,
                      self.access?.selected == nil, pipeline.driving == mapping,
                      AXIsProcessTrusted() else { channel?.finish(.device); return }
                let elapsed = ProcessInfo.processInfo.systemUptime - began
                if elapsed > 60 { channel.finish(.timeout); return }
                let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
                if pid != getpid() && pid != channel.pid { channel.finish(.focus); return }
                if !checkedPresentation, elapsed >= 1, let panel = self.panel {
                    checkedPresentation = true
                    let visible = panel.isVisible && panel.occlusionState.contains(.visible)
                    let inFront = panel.isKeyWindow && NSApp.isActive
                    directLog.notice("Approval visible: \(visible, privacy: .public), active: \(inFront, privacy: .public)")
                }
            }
            let alert = ApprovalPanel(contentRect: NSRect(x: 0, y: 0, width: 490, height: 260),
                                      styleMask: [.titled], backing: .buffered, defer: false)
            alert.title = "Tactile • Direct touches"
            alert.isReleasedWhenClosed = false
            let caller = NSRunningApplication(processIdentifier: channel.pid)
            let prompt = ApprovalView(label: label, display: mapping.mapping.display.name,
                                      canRemember: saved != nil && !scope.display.isEmpty) {
                [weak self, weak channel, weak pipeline] choice in
                guard let self, let channel, let pipeline, self.pending === channel,
                      let panel = self.panel, panel.isKeyWindow, NSApp.isActive else { return }
                channel.onTick?()
                guard self.pending === channel else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if choice == .deny {
                    self.gate.denied(scope, at: now)
                    channel.finish(.rejected)
                    return
                }
                guard (panel.screen?.deviceDescription[screenKey] as? NSNumber)?.uint32Value == surface.display
                else { channel.finish(.device); return }
                guard self.gate.canApprove(at: now) else { return }
                if choice == .remember {
                    do {
                        var current = try self.store.read()
                        current.apply(choice, to: scope)
                        try self.store.write(current)
                        self.refresh(current)
                    } catch {
                        self.problemPanel = scope.panel
                        self.problem = "Couldn’t save access. Try again with Allow Once."
                        channel.finish(.rejected)
                        return
                    }
                }
                self.grant(channel, surface: surface, scope: scope, pipeline: pipeline)
                if let caller {
                    NSApp.yieldActivation(to: caller)
                    caller.activate(options: [])
                }
            }
            let content = NSHostingView(rootView: prompt)
            alert.contentView = content
            alert.setContentSize(content.fittingSize)
            guard let origin = ApprovalPlacement.origin(for: surface, displayID: mapping.displayID,
                                                        frame: screen.frame, visible: screen.visibleFrame,
                                                        size: alert.frame.size) else {
                channel.finish(.geometry)
                return
            }
            alert.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            alert.level = .floating
            alert.setFrameOrigin(origin)
            panel = alert
            alert.makeKeyAndOrderFront(nil)
            gate.shown(at: ProcessInfo.processInfo.systemUptime)
            // Ask the foreground caller to yield only now, after window checks,
            // gesture settling and construction of the actual approval panel.
            guard channel.send(.presentingApproval) else { channel.finish(.transport); return }
            directLog.notice("Approval requested on paired display")
        }
    }

    private func grant(_ channel: DirectChannel, surface: DirectSurface, scope: DirectApproval,
                       pipeline: TouchPipeline) {
        guard let access, access.selected == nil, pending === channel,
              access.model?.directPipeline(on: surface.display) === pipeline else {
            channel.finish(.device)
            return
        }
        channel.onEnd = nil
        channel.onTick = nil
        clear()
        // This number only deduplicates entries. WindowEligibility checks
        // the actual window owner against the authenticated PID on delivery.
        guard registrations[surface.window] == nil else { channel.finish(.busy); return }
        let entry = DirectAccess()
        entry.model = access.model
        entry.onStop = { [weak self, weak entry] in
            guard let self, self.registrations[surface.window] === entry else { return }
            self.registrations.removeValue(forKey: surface.window)
        }
        registrations[surface.window] = entry
        entry.approve(channel, scope: scope, pipeline: pipeline, expected: surface)
        if entry.selected == nil { entry.onStop?() }
    }

    private func clear() {
        pending = nil
        pendingScope = nil
        panel?.orderOut(nil)
        panel = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}

private final class ApprovalPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    private var sawPress = false

    override func becomeKey() {
        super.becomeKey()
        directLog.notice("Approval panel became key")
    }

    override func sendEvent(_ event: NSEvent) {
        if !sawPress, event.type == .leftMouseDown {
            sawPress = true
            let active = isKeyWindow && NSApp.isActive
            directLog.notice("First approval press, active: \(active, privacy: .public)")
        }
        super.sendEvent(event)
    }
}

private struct ApprovalView: View {
    @State private var armed = false
    let label: DirectAppLabel
    let display: String
    let canRemember: Bool
    let choose: (DirectApprovals.Choice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Allow \(label.name) on \(display)?").font(.title2).bold().lineLimit(2)
            Text("Published by \(label.publisher)").font(.callout)
            Text("This app can receive individual touches while its controls are visible and in front. Switching apps stops delivery.")
            Text(canRemember ? "Remember this app to use multi-touch next time. You can forget it in Settings."
                             : "Remembering access is unavailable. You can allow this session only.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Don’t Allow") { choose(.deny) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Allow Once") { choose(.once) }.disabled(!armed)
                Button("Allow & Remember") { choose(.remember) }.disabled(!armed || !canRemember)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 500)
        .task {
            do { try await Task.sleep(for: .seconds(ApprovalPromptGate.delay)) }
            catch { return }
            armed = true
        }
    }
}
