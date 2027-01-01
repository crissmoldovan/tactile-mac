import SwiftUI

@MainActor
struct DirectAccessSection: View {
    let touchscreen: TouchscreenSnapshot
    private let access = DirectAccess.shared
    private let requests = DirectRequests.shared
    @State private var confirmingReset = false

    var body: some View {
        Section("Direct touches") {
            if requests.hasWindows(on: touchscreen.id) {
                if touchscreen.isConnected {
                    Text("Multi-touch is on for approved apps when their controls are in front.")
                } else {
                    Text("An approved app is waiting for this touchscreen. Stopping keeps its saved approval.")
                }
                Button("Stop direct touches") { requests.stopWindows(on: touchscreen.id) }
            } else if !touchscreen.isConnected {
                Text("This touchscreen is disconnected. You can still remove saved approvals.")
            } else if access.selected == touchscreen.id {
                LabeledContent("Allowed app", value: access.app)
                Text(access.message)
                Button("Stop direct touches") { access.stop() }
            } else if access.selected != nil {
                Text("Another touchscreen has a direct session. Stop it there first.")
            } else {
                Button("Choose an app…") { access.choose(touchscreen.id) }
                    .disabled(!requests.registrations.isEmpty)
                    .disabled(touchscreen.mode != .driving || !touchscreen.behaviour.multiFingerAvailable)
                if !access.message.isEmpty {
                    Text(access.message).foregroundStyle(.secondary)
                } else if requests.automaticSetupAvailable {
                    Text("Start setup in a compatible app, or choose an app here for one session. Tap this touchscreen once and lift first.")
                        .foregroundStyle(.secondary)
                }
            }
            if touchscreen.isConnected && !requests.automaticSetupAvailable {
                Text("Automatic setup isn’t available. Choose an app for one session instead.")
                    .foregroundStyle(.secondary)
            }
            if !requests.problem.isEmpty, requests.problemPanel == touchscreen.id {
                Text(requests.problem).foregroundStyle(.secondary)
            }
            if requests.resetOfferedFor == touchscreen.id {
                Button("Reset App Approvals…") { confirmingReset = true }
                    .confirmationDialog("Reset app approvals for all touchscreens?", isPresented: $confirmingReset) {
                        Button("Reset All App Approvals", role: .destructive) {
                            requests.resetUnreadableApprovals(for: touchscreen.id)
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Saved apps will need your approval again. This ends direct access for approved apps. Pairings and calibration stay in place.")
                    }
            }
            let saved = requests.approvals.items.filter { $0.panel == touchscreen.id }
            if !saved.isEmpty {
                Text("Remembered apps").font(.headline)
                ForEach(saved, id: \.self) { scope in
                    LabeledContent(scope.displayName) {
                        Button("Forget App") { requests.forget(scope) }
                    }
                }
            }
        }
    }
}
