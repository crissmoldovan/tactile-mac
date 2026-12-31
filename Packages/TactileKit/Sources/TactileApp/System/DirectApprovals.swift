import Foundation
import TactileScreens

/// Stored only by Tactile, separately from portable touchscreen settings.
/// A change of signed code, panel or paired display requires a new decision.
struct DirectApproval: Codable, Hashable {
    let identifier: String
    let team: String
    let signature: Data
    let panel: TouchscreenID
    let display: String

    var description: String { identifier + " (" + team + ")" }
}

struct DirectApprovals: Codable {
    enum Choice { case deny, once, remember }
    enum Decision { case allow, ask, refuse }
    private(set) var items: [DirectApproval] = []

    func decision(for scope: DirectApproval, interactive: Bool) -> Decision {
        if items.contains(scope) { return .allow }
        return interactive ? .ask : .refuse
    }

    mutating func apply(_ choice: Choice, to scope: DirectApproval) {
        guard choice == .remember, !scope.display.isEmpty, !scope.signature.isEmpty else { return }
        items.removeAll {
            $0.panel == scope.panel && $0.identifier == scope.identifier && $0.team == scope.team
        }
        items.append(scope)
    }

    mutating func forget(_ scope: DirectApproval) {
        items.removeAll { $0 == scope }
    }
}
