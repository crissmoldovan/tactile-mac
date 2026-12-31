import SwiftUI

@MainActor
struct DirectAccessSection: View {
    let touchscreen: TouchscreenSnapshot
    private let access = DirectAccess.shared
    private let requests = DirectRequests.shared
    @State private var confirmingReset = false

    var body: some View {
        Section("Direct touches") {
            if !touchscreen.isConnected {
                Text("This touchscreen is disconnected. You can still remove saved approvals.")
            } else if access.selected == touchscreen.id {
                LabeledContent("Allowed app", value: access.app)
                Text(access.message)
                Button("Stop direct touches") { access.stop() }
            } else if access.selected != nil {
                Text("Another touchscreen has a direct session. Stop it there first.")
            } else {
                Button("Choose an app…") { access.choose(touchscreen.id) }
                    .disabled(touchscreen.mode != .driving || !touchscreen.behaviour.multiFingerAvailable)
                Text(access.message.isEmpty
                     ? "Start setup in a compatible app, or choose an app here for one session. Tap this touchscreen once and lift first."
                     : access.message)
                    .foregroundStyle(.secondary)
            }
            if !requests.problem.isEmpty, requests.problemPanel == nil || requests.problemPanel == touchscreen.id {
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
                    LabeledContent(scope.description) {
                        Button("Forget App") { requests.forget(scope) }
                    }
                }
            }
        }
    }
}
