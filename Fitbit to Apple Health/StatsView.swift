import SwiftUI

private let statsDecimalFormatter: NumberFormatter = {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    return f
}()

private let relativeDateFormatter: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .short
    return f
}()

struct StatsView: View {
    @State private var stats = HealthStats()

    private static let cardShape = RoundedRectangle(cornerRadius: 28, style: .continuous)

    var body: some View {
        NavigationStack {
            ZStack {
                backgroundGradient
                ScrollView {
                    GlassEffectContainer(spacing: 18) {
                        VStack(spacing: 22) {
                            header
                            actionCard
                            categoriesCard
                            if stats.phase == .failed, let msg = stats.lastErrorMessage {
                                failureCard(msg)
                                    .transition(.opacity)
                            }
                            Spacer(minLength: 12)
                            footer
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                    }
                    // See ImportView note: `.smooth` (no overshoot) avoids
                    // mid-animation empty slots in the VStack.
                    .animation(.smooth, value: stats.phase)
                    .animation(.smooth, value: stats.counts)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .navigationTitle("Imported Stats")
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(.blue)
    }

    // MARK: - Background

    private var backgroundGradient: some View {
        LinearGradient(
            colors: [
                Color.blue.opacity(0.18),
                Color(.systemBackground),
                Color.teal.opacity(0.08)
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
                    .fill(.blue.gradient)
                    .frame(width: 86, height: 86)
                    .shadow(color: .blue.opacity(0.35), radius: 18, y: 8)
                    .accessibilityHidden(true)
                Image(systemName: "chart.bar.fill")
                    // `.largeTitle` keeps the icon Dynamic Type-aware while
                    // matching the visual weight of `.system(size: 40)`.
                    .font(.largeTitle.weight(.bold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
                    .accessibilityHidden(true)
            }
            .padding(.top, 8)
            Text("What this app has written to Apple Health")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            // Bundle ID resolved at runtime so the copy stays correct for
            // forks (and doesn't hard-code anyone's signing prefix).
            Text("Counts samples in HealthKit whose source is this app (bundle id `\(Bundle.main.bundleIdentifier ?? "—")`). Samples from your Apple Watch, manual entries and other apps are not counted.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 6)
        }
    }

    private var actionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                phaseBadge
                Spacer()
                if stats.isRunning {
                    Button(role: .destructive) {
                        stats.cancel()
                    } label: {
                        Label("Cancel", systemImage: "stop.fill")
                    }
                    .buttonStyle(.glass)
                    .tint(.red)
                    .controlSize(.small)
                }
            }
            if stats.isRunning {
                if let current = stats.currentCategory {
                    HStack(spacing: 8) {
                        Image(systemName: current.systemImage)
                            .foregroundStyle(categoryColor(current))
                        Text("Counting **\(current.displayName)**")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityLabel("Counting records in HealthKit")
                    .accessibilityValue(stats.currentCategory.map { "Now counting \($0.displayName)" } ?? "")
            } else {
                Button {
                    stats.refresh()
                } label: {
                    Label(stats.lastRefreshedAt == nil ? "Count records" : "Refresh",
                          systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.glassProminent)
                .tint(.blue)
            }
            if let last = stats.lastRefreshedAt {
                HStack {
                    Image(systemName: "clock")
                        .foregroundStyle(.secondary)
                    Text("Updated \(Self.relativeDate(last))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Total: \(formatted(stats.totalCount))")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                }
            }
        }
        .padding(20)
        .glassEffect(.regular, in: Self.cardShape)
    }

    private var categoriesCard: some View {
        VStack(spacing: 0) {
            ForEach(HealthDataCategory.allCases) { category in
                row(for: category)
                if category != HealthDataCategory.allCases.last {
                    Divider().opacity(0.4)
                }
            }
        }
        .padding(.vertical, 4)
        .glassEffect(.regular, in: Self.cardShape)
    }

    private func row(for category: HealthDataCategory) -> some View {
        let color = categoryColor(category)
        let count = stats.counts[category]
        let isCurrent = stats.currentCategory == category
        return HStack(spacing: 14) {
            Image(systemName: category.systemImage)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 28)
                .accessibilityHidden(true)
            Text(category.displayName)
                .font(.subheadline.weight(.semibold))
            Spacer()
            Group {
                if isCurrent {
                    ProgressView()
                        .controlSize(.small)
                } else if let count {
                    Text(formatted(count))
                        .monospacedDigit()
                        .foregroundStyle(count == 0 ? .secondary : .primary)
                        .contentTransition(.numericText(value: Double(count)))
                } else {
                    Text("—")
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.subheadline)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        // VoiceOver: collapse icon + name + count into one utterance.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowAccessibilityLabel(category: category,
                                                  count: count,
                                                  isCurrent: isCurrent))
    }

    private func rowAccessibilityLabel(category: HealthDataCategory,
                                       count: Int?,
                                       isCurrent: Bool) -> String {
        if isCurrent { return "\(category.displayName): counting" }
        guard let count else { return "\(category.displayName): not counted yet" }
        return "\(category.displayName): \(formatted(count)) records"
    }

    private func failureCard(_ msg: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(.red.gradient)
                    .symbolRenderingMode(.hierarchical)
                    .accessibilityHidden(true)
                Text("Counting stopped")
                    .font(.headline)
                Spacer()
            }
            Text(msg)
                .font(.footnote)
                .foregroundStyle(.secondary)
            // HIG: surface what to try next, not just what went wrong.
            Label("Tap Refresh to try again. If permissions look off, open Settings → Apps → Health → Data Access & Devices → this app.",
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
            Text("Counting walks the whole HealthKit store, page by page.")
            Text("A few million records can take 1-3 minutes on first refresh.")
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .multilineTextAlignment(.center)
        .padding(.top, 4)
    }

    // MARK: - Helpers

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
        switch stats.phase {
        case .idle:        return "Idle"
        case .authorizing: return "Requesting permission…"
        case .counting:    return "Counting…"
        case .completed:   return "Up to date"
        case .cancelled:   return "Cancelled"
        case .failed:      return "Failed"
        }
    }

    private var phaseColor: Color {
        switch stats.phase {
        case .idle:        return .gray
        case .authorizing: return .blue
        case .counting:    return .blue
        case .completed:   return .green
        case .cancelled:   return .orange
        case .failed:      return .red
        }
    }

    private func categoryColor(_ c: HealthDataCategory) -> Color {
        Color(red: c.tint.r, green: c.tint.g, blue: c.tint.b)
    }

    private func formatted(_ value: Int) -> String {
        statsDecimalFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private static func relativeDate(_ date: Date) -> String {
        relativeDateFormatter.localizedString(for: date, relativeTo: Date())
    }
}

#Preview {
    StatsView()
}
