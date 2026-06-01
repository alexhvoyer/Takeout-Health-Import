import SwiftUI

private let wipeDecimalFormatter: NumberFormatter = {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    return f
}()

struct WipeView: View {
    @State private var cleanup = HealthKitCleanup()

    private static let cardShape = RoundedRectangle(cornerRadius: 28, style: .continuous)

    var body: some View {
        NavigationStack {
            ZStack {
                backgroundGradient
                ScrollView {
                    GlassEffectContainer(spacing: 18) {
                        VStack(spacing: 22) {
                            header
                            warningCard
                            actionCard
                            if cleanup.phase != .idle {
                                progressCard
                                    .transition(.opacity)
                            }
                            if cleanup.phase == .completed {
                                completedCard
                                    .transition(.opacity)
                            }
                            if cleanup.phase == .cancelled {
                                cancelledCard
                                    .transition(.opacity)
                            }
                            if cleanup.phase == .failed, let msg = cleanup.lastErrorMessage {
                                failedCard(msg)
                                    .transition(.opacity)
                            }
                            Spacer(minLength: 12)
                            footer
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                    }
                    // See ImportView note: `.smooth` lands without overshoot
                    // so the VStack doesn't expose empty slots mid-transition.
                    .animation(.smooth, value: cleanup.phase)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .navigationTitle("Wipe Previous Import")
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(.pink)
    }

    // MARK: - Background

    private var backgroundGradient: some View {
        LinearGradient(
            colors: [
                Color.red.opacity(0.18),
                Color(.systemBackground),
                Color.orange.opacity(0.08)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }

    // MARK: - Sections

    private var header: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(.red.gradient)
                    .frame(width: 86, height: 86)
                    .shadow(color: .red.opacity(0.35), radius: 18, y: 8)
                    .accessibilityHidden(true)
                Image(systemName: "trash.fill")
                    // `.system(size:)` would ignore Dynamic Type — `.largeTitle`
                    // is a semantic style that scales with user accessibility
                    // preferences while keeping the same default size.
                    .font(.largeTitle.weight(.bold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
                    .accessibilityHidden(true)
            }
            .padding(.top, 8)
            Text("Clean up previous imports")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Wipes every sample this app has written to Apple Health, by type and in batches. Much faster than Health.app's per-row delete on large imports.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 6)
        }
    }

    private var warningCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(.orange.gradient)
                    .symbolRenderingMode(.hierarchical)
                Text("What gets deleted")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            Text("Steps, distance, heart rate, sleep stages, workouts, active and basal calories, oxygen saturation, respiratory rate, heart rate variability and body weight — but only the samples this app wrote. Samples from your Apple Watch, third-party apps and manual entries stay untouched.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(.orange.opacity(0.18)), in: Self.cardShape)
    }

    private var actionCard: some View {
        VStack(spacing: 14) {
            DataCategorySection(enabled: Binding(
                get: { cleanup.enabledCategories },
                set: { cleanup.enabledCategories = $0 }
            ), tint: .red)

            Divider().opacity(0.5)

            DateRangeSection(range: Binding(
                get: { cleanup.dateRange },
                set: { cleanup.dateRange = $0 }
            ), tint: .red)

            Divider().opacity(0.5)

            // HIG: destructive action confirmation. The capsule fills as you
            // hold; releasing early cancels. Avoids the two-tap friction of
            // a confirmation dialog while keeping activation deliberate.
            HoldToConfirmButton(
                title: wipeButtonLabel,
                systemImage: "trash.fill",
                tint: .red,
                isDisabled: cleanup.isRunning || cleanup.enabledCategories.isEmpty,
                onConfirm: { cleanup.start() }
            )

            if cleanup.enabledCategories.isEmpty {
                Text("Pick at least one category above to enable the wipe.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "hand.tap")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Press and hold the button to confirm. Only samples this app wrote are removed — Apple Watch and other apps' data stay untouched. Can't be undone from inside the app.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .glassEffect(.regular, in: Self.cardShape)
        .disabled(cleanup.isRunning)
    }

    private var wipeButtonLabel: String {
        cleanup.dateRange == nil ? "Wipe everything this app wrote" : "Wipe data in selected range"
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                phaseBadge
                Spacer()
                if cleanup.isRunning {
                    Button(role: .destructive) {
                        cleanup.cancel()
                    } label: {
                        // HK's deleteObjects doesn't react to Task cancellation
                        // mid-call; we honour it between types.
                        Label("Cancel after this type", systemImage: "stop.fill")
                    }
                    .buttonStyle(.glass)
                    .tint(.red)
                    .controlSize(.small)
                }
            }

            if cleanup.isRunning {
                ProgressView(value: progressFraction)
                    .tint(.red)
                    .accessibilityLabel("Wipe progress")
                    .accessibilityValue("\(Int(progressFraction * 100)) percent — \(cleanup.typesProcessed) of \(cleanup.totalTypes) data types processed")
            }

            if !cleanup.currentTypeLabel.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.red)
                    Text("Now wiping **\(cleanup.currentTypeLabel)**")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            VStack(spacing: 8) {
                statRow(label: "Records deleted", value: cleanup.deletedTotal, tint: .red)
                statRow(label: "Types processed",
                        value: cleanup.typesProcessed,
                        tint: .pink,
                        totalDenominator: cleanup.totalTypes)
                if cleanup.startedAt != nil {
                    TimelineView(.periodic(from: .now, by: 1.0)) { ctx in
                        HStack {
                            Label("Elapsed", systemImage: "clock")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(Self.formatElapsed(cleanup.elapsed(at: ctx.date) ?? 0))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
        .padding(20)
        .glassEffect(.regular.tint(progressTint.opacity(0.18)), in: Self.cardShape)
    }

    @ViewBuilder
    private var completedCard: some View {
        if cleanup.deletedTotal == 0 {
            VStack(spacing: 10) {
                Image(systemName: "questionmark.circle.fill")
                    .font(.system(.largeTitle, weight: .regular))
                    .foregroundStyle(.orange.gradient)
                    .symbolRenderingMode(.hierarchical)
                Text("Nothing was wiped")
                    .font(.headline)
                Text("No samples were removed. Either this app hasn't written anything yet, or HealthKit permission was denied. Open Settings → Health → Data Access & Devices → this app and make sure all categories are enabled, then try again.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(22)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular.tint(.orange.opacity(0.22)), in: Self.cardShape)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(.largeTitle, weight: .regular))
                    .foregroundStyle(.green.gradient)
                    .symbolRenderingMode(.hierarchical)
                Text("All previous data wiped")
                    .font(.headline)
                Text("\(decimalString(cleanup.deletedTotal)) records removed across \(cleanup.typesProcessed) data types. You can now run a fresh import from the Import tab.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(22)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular.tint(.green.opacity(0.22)), in: Self.cardShape)
        }
    }

    private var cancelledCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "stop.circle.fill")
                .font(.system(.largeTitle, weight: .regular))
                .foregroundStyle(.orange.gradient)
                .symbolRenderingMode(.hierarchical)
            Text("Cancelled")
                .font(.headline)
            Text("Stopped after wiping \(decimalString(cleanup.deletedTotal)) records across \(cleanup.typesProcessed) of \(cleanup.totalTypes) data types.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular.tint(.orange.opacity(0.22)), in: Self.cardShape)
    }

    private func failedCard(_ msg: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(.red.gradient)
                    .symbolRenderingMode(.hierarchical)
                    .accessibilityHidden(true)
                Text("Wipe stopped early")
                    .font(.headline)
                Spacer()
            }
            Text(msg)
                .font(.footnote)
                .foregroundStyle(.secondary)
            // HIG: error messages should suggest recovery actions, not just
            // describe what failed.
            Label("Try again — partial wipes are safe to repeat. Records that were already removed won't be re-counted.",
                  systemImage: "arrow.clockwise")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(.red.opacity(0.22)), in: Self.cardShape)
    }

    private var footer: some View {
        VStack(spacing: 4) {
            Text("Records written by other apps are never touched.")
            Text("Bulk delete uses the HealthKit API — instant compared to Health.app's UI.")
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .multilineTextAlignment(.center)
        .padding(.top, 4)
    }

    // MARK: - Bits and pieces

    private var phaseBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(phaseColor)
                .frame(width: 8, height: 8)
            Text(phaseTitle)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassEffect(.regular.tint(phaseColor.opacity(0.25)), in: Capsule())
    }

    private var phaseTitle: String {
        switch cleanup.phase {
        case .idle:        return "Idle"
        case .authorizing: return "Requesting permission…"
        case .deleting:    return "Wiping…"
        case .completed:   return "Done"
        case .cancelled:   return "Cancelled"
        case .failed:      return "Failed"
        }
    }

    private var phaseColor: Color {
        switch cleanup.phase {
        case .idle:        return .gray
        case .authorizing: return .blue
        case .deleting:    return .red
        case .completed:   return .green
        case .cancelled:   return .orange
        case .failed:      return .red
        }
    }

    private var progressTint: Color {
        switch cleanup.phase {
        case .completed: return .green
        case .cancelled: return .orange
        case .failed:    return .red
        default:         return .red
        }
    }

    private var progressFraction: Double {
        guard cleanup.totalTypes > 0 else { return 0 }
        return Double(cleanup.typesProcessed) / Double(cleanup.totalTypes)
    }

    private func statRow(label: String,
                         value: Int,
                         tint: Color,
                         totalDenominator: Int? = nil) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(tint.gradient)
                .frame(width: 8, height: 8)
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            if let total = totalDenominator, total > 0 {
                Text("\(decimalString(value)) / \(decimalString(total))")
                    .monospacedDigit()
            } else {
                Text(decimalString(value))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(value)))
            }
        }
        .font(.subheadline)
        // VoiceOver: read the row as a single utterance.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityRowLabel(label: label,
                                                  value: value,
                                                  total: totalDenominator))
    }

    private func accessibilityRowLabel(label: String,
                                       value: Int,
                                       total: Int?) -> String {
        if let total, total > 0 {
            return "\(label): \(decimalString(value)) of \(decimalString(total))"
        }
        return "\(label): \(decimalString(value))"
    }

    private func decimalString(_ value: Int) -> String {
        wipeDecimalFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private static func formatElapsed(_ t: TimeInterval) -> String {
        let total = Int(t)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

#Preview {
    WipeView()
}
