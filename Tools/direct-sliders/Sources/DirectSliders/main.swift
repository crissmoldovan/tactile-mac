import AppKit
import DirectSliderDemo

let app = NSApplication.shared
let panel = SliderPanel()
app.setActivationPolicy(.regular)
app.delegate = panel
app.run()
