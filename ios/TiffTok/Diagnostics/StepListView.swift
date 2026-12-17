import SwiftUI
import TiffTokCore

/// "Show steps" under a progress card: each step with its time, a tick, a cross or a spinner (task 25, fix F).
struct StepListView: View {
    let log: StepLog
    @Binding var open: Bool

    var body: some View {
        if !log.steps.isEmpty {
            DisclosureGroup(isExpanded: $open) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(log.steps) { step in
                            StepRow(step: step, now: context.date)
                        }
                    }
                    .padding(.top, 6)
                }
            } label: {
                Text(open ? "Hide steps" : "Show steps")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
            }
            .tint(Theme.secondaryText)
            .accessibilityIdentifier("uploadSteps")
        }
    }
}

private struct StepRow: View {
    let step: StepLog.Step
    let now: Date

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon.frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(.footnote)
                if let detail = step.detail {
                    Text(detail).font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            Spacer(minLength: 8)
            Text(StepLog.format(step.duration(now: now)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var icon: some View {
        switch step.outcome {
        case .running:
            ProgressView().controlSize(.mini)
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.red)
        }
    }
}
