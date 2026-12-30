// The real outputs every touch pipeline shares: events, the pointer, and circles on the displays.

import AppKit
import CoreGraphics
import Foundation
import TactileGestures
import TactileOutput
import TactileScreens

/// The real event sender, pointer keeper, arbiter and element resolver, the Dock-swipe sender, and
/// one circle overlay per display, prepared before the first touch and closed when its
/// display goes. Thin: every decision is the pipeline's.
///
/// The Dock-swipe sender posts at its own tap (`DockSwipeSender.tap`, the session tap) and reads
/// the Mac through `LiveDockSwipeSurroundings`. It writes one line per swipe to the log; the model
/// turns its per-event lines on while debug logging is on. Only the app makes these outputs: no
/// test does, so no test can post a Dock swipe.
///
/// Lives as long as the app; it never stops observing.
@MainActor
public final class LivePipelineOutputs: PipelineOutputs {
    public let sender: EventSender
    public let keeper: PointerKeeper
    public let arbiter = PointerArbiter<TouchscreenID>()
    public let dockSwipes: DockSwipeSender
    private let dockSwipeWaits: DockSwipeWaits
    private let resolver = ElementResolver()
    private var overlays: [UInt32: TouchCircleOverlay] = [:]
    private var screens: [UInt32: NSScreen] = [:]
    private var observer: NSObjectProtocol?

    public init() {
        sender = EventSender()
        keeper = PointerKeeper()
        let waits = DockSwipeWaits()
        dockSwipeWaits = waits
        dockSwipes = DockSwipeSender(deliver: { $0.post(tap: DockSwipeSender.tap) },
                                     surroundings: LiveDockSwipeSurroundings(),
                                     clock: { ProcessInfo.processInfo.systemUptime },
                                     schedule: { delay, work in waits.schedule(after: delay, work) })
        dockSwipes.logging = DockSwipeLogging(swipes: true, events: false)
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    public func sendDockSwipeWaitsNow() {
        dockSwipeWaits.runNow()
    }

    public func app(atDesktopPoint point: CGPoint) -> AppUnderPoint? {
        AppUnderPoint.find(at: point)
    }

    public func intent(atDesktopPoint point: CGPoint, inApp pid: pid_t) -> OneFingerIntent {
        resolver.intent(at: point, inApp: pid)
    }

    private func overlay(for displayID: UInt32) -> TouchCircleOverlay {
        if let overlay = overlays[displayID] { return overlay }
        let overlay = TouchCircleOverlay()
        overlays[displayID] = overlay
        return overlay
    }

    public func prepareCircles(onDisplay displayID: UInt32) {
        // A pipeline can restart before AppKit delivers the screen change notification.
        screens = Self.screensByID()
        guard let screen = screens[displayID] else { return }
        overlay(for: displayID).prepare(on: screen)
    }

    public func showCircles(_ fingers: [Int: CGPoint], hollow: Set<Int>, ringed: Set<Int>,
                            onDisplay displayID: UInt32, motion: CircleMotion?) {
        guard let screen = Self.circleScreen(displayID, in: &screens, refresh: Self.screensByID) else { return }
        overlay(for: displayID).show(fingers: fingers, hollow: hollow, ringed: ringed, on: screen, motion: motion)
    }

    static func circleScreen<Screen>(_ displayID: UInt32, in screens: inout [UInt32: Screen],
                                     refresh: () -> [UInt32: Screen]) -> Screen? {
        if let screen = screens[displayID] { return screen }
        // Check can draw before a paired touchscreen has prepared any overlay.
        screens = refresh()
        return screens[displayID]
    }

    public func hideCircles(onDisplay displayID: UInt32) {
        overlays[displayID]?.clear()
    }

    func closeDirectOverlay(on display: UInt32) -> Int? {
        guard let overlay = overlays.removeValue(forKey: display) else { return nil }
        let number = overlay.windowNumber
        overlay.close()
        return number
    }

    /// Takes down every overlay, for quitting.
    public func closeEveryOverlay() {
        for overlay in overlays.values { overlay.close() }
        overlays = [:]
    }

    /// NSScreen objects can be replaced even when the display IDs stay the same.
    private func screensChanged() {
        screens = Self.screensByID()
        for (id, overlay) in overlays {
            if let screen = screens[id] {
                overlay.prepare(on: screen)
            } else {
                overlays.removeValue(forKey: id)?.close()
            }
        }
    }

    private static func screensByID() -> [UInt32: NSScreen] {
        var result: [UInt32: NSScreen] = [:]
        for screen in NSScreen.screens {
            if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                result[id.uint32Value] = screen
            }
        }
        return result
    }
}
