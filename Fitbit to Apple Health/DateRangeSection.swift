import SwiftUI

/// Reusable date-range picker block. When `range == nil`, the toggle is off
/// and only the toggle is shown. When the toggle flips on we default to the
/// last 30 days, and reveal a "from / to" pair plus three preset buttons.
struct DateRangeSection: View {
    @Binding var range: ClosedRange<Date>?
    var tint: Color = .pink

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: enabledBinding) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Limit to a date range")
                        .font(.subheadline.weight(.semibold))
                    Text("Off = include every date in the archive.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(tint)

            if let current = range {
                DatePicker("From",
                           selection: fromBinding(fallback: current.lowerBound),
                           in: ...current.upperBound,
                           displayedComponents: .date)
                DatePicker("To",
                           selection: toBinding(fallback: current.upperBound),
                           in: current.lowerBound...,
                           displayedComponents: .date)

                HStack(spacing: 8) {
                    presetButton("Last 14 days", days: 14)
                    presetButton("Last year", days: 365)
                    presetButton("All time", days: nil)
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Bindings

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { range != nil },
            set: { isOn in
                if isOn {
                    let now = Date()
                    let from = Calendar.current.date(byAdding: .day, value: -14, to: now) ?? now
                    range = from...now
                } else {
                    range = nil
                }
            }
        )
    }

    private func fromBinding(fallback: Date) -> Binding<Date> {
        Binding(
            get: { range?.lowerBound ?? fallback },
            set: { new in
                let upper = range?.upperBound ?? Date()
                range = new...max(new, upper)
            }
        )
    }

    private func toBinding(fallback: Date) -> Binding<Date> {
        Binding(
            get: { range?.upperBound ?? fallback },
            set: { new in
                // Fall back to `new` (not Date.distantPast) so a transient
                // nil binding never widens the range backward by centuries.
                let lower = range?.lowerBound ?? new
                range = min(lower, new)...new
            }
        )
    }

    // MARK: - Presets

    @ViewBuilder
    private func presetButton(_ label: String, days: Int?) -> some View {
        Button {
            if let days {
                let now = Date()
                let from = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now
                range = from...now
            } else {
                range = nil
            }
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
        .buttonStyle(.glass)
        .tint(tint)
    }
}
