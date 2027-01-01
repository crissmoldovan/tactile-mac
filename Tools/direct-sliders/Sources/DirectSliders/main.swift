import AppKit
import DirectSliderDemo

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let panel = SliderPanel()
    app.setActivationPolicy(.regular)
    app.delegate = panel
    // NSApplication holds its delegate weakly.
    withExtendedLifetime(panel) { app.run() }
}
