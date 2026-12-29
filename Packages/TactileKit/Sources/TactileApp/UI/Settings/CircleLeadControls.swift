import SwiftUI
import TactileScreens

/// The stops have equal spacing on the control. Their times are closer
/// together at the long end, where a small adjustment matters most.
enum CircleLeadSlider {
    static let amounts = CircleLead.Amount.allCases
    static let range = 0...Double(amounts.count - 1)

    static func index(of amount: CircleLead.Amount) -> Double {
        Double(amounts.firstIndex(of: amount) ?? 0)
    }

    static func amount(at index: Double) -> CircleLead.Amount? {
        guard range.contains(index) else { return nil }
        return amounts[Int(index.rounded())]
    }
}

struct CircleLeadControls: View {
    @Binding var lead: CircleLead
    let showsCircles: Bool

    var body: some View {
        Toggle(isOn: $lead.isEnabled) {
            ExplainedLabel(title: Wording.circleLead, explanation: Wording.circleLeadExplanation,
                           isDimmed: !showsCircles)
        }
        .toggleStyle(.switch)
        .disabled(!showsCircles)

        if showsCircles && lead.isEnabled {
            VStack(spacing: 5) {
                HStack {
                    Text(Wording.circleLeadAmount)
                    Spacer()
                    Text(Wording.circleLeadValue(lead.amount)).monospacedDigit()
                }
                Slider(value: Binding(
                    get: { CircleLeadSlider.index(of: lead.amount) },
                    set: { value in
                        if let choice = CircleLeadSlider.amount(at: value), choice != lead.amount {
                            lead.choice = choice
                        }
                    }
                ), in: CircleLeadSlider.range, step: 1)
                // The title is above. Suppress the Form's leading label column
                // so the track and the row of stops share the same width.
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Wording.circleLeadAmount)
                .accessibilityValue(Wording.circleLeadValue(lead.amount))
                HStack(spacing: 0) {
                    ForEach(CircleLeadSlider.amounts, id: \.self) { choice in
                        if choice != CircleLeadSlider.amounts.first { Spacer(minLength: 0) }
                        Button(String(choice.rawValue)) { lead.choice = choice }
                            .buttonStyle(.plain)
                            .frame(width: 20)
                            .foregroundStyle(choice == lead.amount ? Color.accentColor : Color.secondary)
                            .accessibilityLabel(Wording.circleLeadValue(choice))
                    }
                }
                .font(.caption.monospacedDigit())
            }
            .padding(.vertical, 4)
        }
    }
}
