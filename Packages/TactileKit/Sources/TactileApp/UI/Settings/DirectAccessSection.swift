import SwiftUI

@MainActor
struct DirectAccessSection: View {
    let touchscreen: TouchscreenSnapshot
    private let access = DirectAccess.shared

    var body: some View {
        Section("Direct touches") {
            if access.selected == touchscreen.id {
                LabeledContent("Allowed app", value: access.app)
                Text(access.message)
                Button("Stop direct touches") { access.stop() }
            } else if access.selected != nil {
                Text("Another touchscreen has a direct session. Stop it there first.")
            } else {
                Button("Choose an app…") { access.choose(touchscreen.id) }
                    .disabled(touchscreen.mode != .driving || !touchscreen.behaviour.multiFingerAvailable)
                Text(access.message.isEmpty
                     ? "Off. Tap this touchscreen once and lift before choosing an app. The app can then receive individual touches in its active window."
                     : access.message)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
