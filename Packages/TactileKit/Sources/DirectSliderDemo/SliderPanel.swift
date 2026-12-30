import AppKit
import TactileDirect
import os

/// A local instrument panel. No hardware, network or system event APIs.
@MainActor
public final class SliderPanel: NSObject, NSApplicationDelegate {
    private lazy var window = SliderWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
    private let tracks = Tracks()
    private let label = NSTextField(labelWithString: "Off • Choose this app in Tactile, then connect.")
    var statusText: String { label.stringValue }
    private(set) lazy var toggle: NSButton = ConnectButton(title: "Connect", target: self, action: #selector(connect))
    private lazy var client: DirectClient = DirectClient(onBatch: { [weak self] batch in
        guard let self else { return }
        self.tracks.bank.apply(batch) { self.client.position(inView: $0) }
        self.tracks.needsDisplay = true
        self.label.stringValue = "Direct • \(self.tracks.bank.owners.count) captured"
    }, onStatus: { [weak self] status in
        guard let self else { return }
        switch status {
        case .connecting:
            self.toggle.title = "Stop"
            self.label.stringValue = "Connecting… Lift your fingers and wait for Direct."
        case .ready:
            self.label.stringValue = "Direct • Drag two or more tracks"
        case .ended(let reason):
            self.tracks.bank.reset()
            self.tracks.needsDisplay = true
            self.toggle.title = "Connect"
            self.label.stringValue = Self.endHint(reason)
        }
    })

    public override init() { super.init() }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        directLog.notice("Slider app started")
        _ = prepareSliderLayout()
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        directLog.notice("Slider window shown: \(self.window.isVisible, privacy: .public), key: \(self.window.isKeyWindow, privacy: .public)")
    }

    func prepareSliderLayout() -> NSView {
        window.title = "Independent sliders"
        window.isReleasedWhenClosed = false
        window.contentMinSize = CGSize(width: 520, height: 360)
        let content = NSView()
        window.contentView = content
        for view in [label, toggle, tracks] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            toggle.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            toggle.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: toggle.centerYAnchor),
            tracks.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            tracks.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            tracks.topAnchor.constraint(equalTo: toggle.bottomAnchor, constant: 18),
            tracks.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24)
        ])
        return tracks
    }

    static func endHint(_ reason: DirectEnd) -> String {
        if reason == .busy { return "Connection took too long. Please choose this app again." }
        if reason == .device { return "Check the display and touch settings in Tactile." }
        if reason == .covered { return "Lift fingers. " + connectionHint(reason) }
        return "Stopped • \(reason.rawValue) • Lift all fingers"
    }

    static func connectionHint(_ reason: DirectEnd) -> String {
        switch reason {
        case .focus: "Bring the full slider window to the front."
        case .geometry: "Move this window fully onto the paired display."
        case .transport: "Check the one-minute grant in Tactile."
        case .invalid: "Couldn’t verify the local Tactile connection."
        case .busy: "Already connected. Stop before reconnecting."
        case .covered: "Show all sliders. Move Settings or other windows aside."
        case .device: "Check the touchscreen in Tactile."
        case .timeout: "Connection expired. Choose this app again."
        case .rejected: "Lift all fingers and check the touch settings."
        case .stopped: "Stopped. Lift all fingers."
        }
    }

    @objc private func connect() {
        if toggle.title == "Stop" { client.stop(); return }
        directLog.notice("Connect action received")
        do { try client.start(in: tracks) }
        catch {
            let reason = error as? DirectEnd ?? .invalid
            directLog.error("Connect failed: \(reason.rawValue, privacy: .public)")
            label.stringValue = Self.connectionHint(reason)
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    public func applicationWillTerminate(_ notification: Notification) { client.stop() }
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
