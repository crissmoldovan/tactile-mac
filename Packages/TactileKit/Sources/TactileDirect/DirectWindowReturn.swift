import AppKit

/// Keep the intention to use a window separate from any one input session.
/// Retain one per control window. This observer has no permission to deliver
/// touches. Its callback should only request a silent resume.
@MainActor
public final class DirectWindowReturn {
    private weak var window: NSWindow?
    private var action: (() -> Void)?
    private var task: Task<Void, Never>?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var misses = 0

    enum Readiness { case inactive, settling, ready }
    private let readiness: (NSWindow) -> Readiness

    public init() {
        readiness = { window in
            guard NSApp.isActive, window.isKeyWindow, window.isVisible, !window.isMiniaturized,
                  window.attachedSheet == nil, !window.inLiveResize,
                  window.occlusionState.contains(.visible) else { return .inactive }
            return NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
                && NSEvent.pressedMouseButtons == 0 ? .ready : .settling
        }
    }

    init(readiness: @escaping (NSWindow) -> Readiness) { self.readiness = readiness }

    /// Arm after a temporary interruption. A key notification can precede
    /// the end callback, so sample current state as well as future changes.
    public func arm(in window: NSWindow, onReturn: @escaping () -> Void) {
        cancelPendingAttempt()
        self.window = window
        action = onReturn
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didEndSheetNotification, NSWindow.didEndLiveResizeNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.willCloseNotification] {
            watch(.default, name, window)
        }
        watch(.default, NSApplication.didBecomeActiveNotification, nil)
        watch(.default, NSApplication.didResignActiveNotification, nil)
        watch(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification, nil)
        if misses < 4 { schedule() }
    }

    /// Call on ready, explicit Stop, replacement of the view or withdrawal
    /// of access. No pending activation can outlive cancellation.
    public func cancel() {
        cancelPendingAttempt()
        misses = 0
    }

    /// Cancel a pending callback when another activation source wins.
    /// Retain the backoff until the next successful session.
    public func cancelPendingAttempt() {
        task?.cancel()
        task = nil
        action = nil
        window = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    deinit {
        task?.cancel()
        for (center, token) in observers { center.removeObserver(token) }
    }

    private func watch(_ center: NotificationCenter, _ name: Notification.Name, _ object: NSWindow?) {
        let token = center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if name == NSWindow.willCloseNotification { self?.cancel() }
                else { self?.schedule() }
            }
        }
        observers.append((center, token))
    }

    private func schedule() {
        task?.cancel()
        task = nil
        guard let window, readiness(window) != .inactive else { return }
        let delay = [100, 500, 1500, 4000][min(misses, 3)]
        task = Task { @MainActor [weak self] in
            var interval = delay
            // A cold registration never probes indefinitely. After this
            // bounded local check, only an actual window event wakes it.
            for _ in 0..<20 {
                do { try await Task.sleep(for: .milliseconds(interval)) } catch { return }
                guard let self, !Task.isCancelled, let window = self.window else { return }
                // A late workspace update may have no further key notification.
                // Wait locally. Never open a channel to find out who is in front.
                switch self.readiness(window) {
                case .inactive: return // Wake only on the next notification.
                case .settling: interval = 250
                case .ready:
                    self.fire()
                    return
                }
            }
        }
    }

    private func fire() {
        let callback = action
        cancelPendingAttempt()
        misses = min(misses + 1, 4)
        callback?()
    }
}
