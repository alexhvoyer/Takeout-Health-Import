import ActivityKit
import SwiftUI
import WidgetKit

/// Live Activity for the bulk-wipe flow. Same outcome-driven UI pattern as
/// Import: animated trash glyph while running, green checkmark on success,
/// red exclamation on failure, orange stop on cancellation.
struct WipeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WipeActivityAttributes.self) { context in
            WipeLockScreenView(state: context.state)
                // See ImportLiveActivity for rationale: near-black anchor
                // guarantees contrast across any Lock Screen wallpaper.
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(liveActivityOpenURL)
        } dynamicIsland: { context in
            let style = outcomeStyle(for: context.state.outcome)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        // See ImportLiveActivity: `.lineLimit(1)` prevents
                        // "Wipe complete" from breaking onto two lines in
                        // the narrow leading slot.
                        Text(style.title)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    } icon: {
                        Image(systemName: style.icon)
                            .symbolEffect(.variableColor.iterative.reversing,
                                          isActive: context.state.outcome == .running)
                    }
                    .foregroundStyle(style.tint)
                    .font(.caption.weight(.semibold))
                    // See ImportLiveActivity: leading/trailing also render
                    // edge-to-edge; explicit insets keep content off the
                    // capsule's curve.
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(LiveActivityFormatting.elapsed(from: context.state.startedAt))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        if context.state.isPaused {
                            Label("Paused — open the app to continue",
                                  systemImage: "pause.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                                .labelStyle(.titleAndIcon)
                        } else if context.state.outcome == .running {
                            Text(context.state.phaseLabel)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 14) {
                            statTile(label: "Deleted",
                                     value: LiveActivityFormatting.decimal(context.state.recordsDeleted),
                                     tint: .red)
                            statTile(label: "Types",
                                     value: "\(context.state.typesProcessed) / \(context.state.totalTypes)",
                                     tint: .pink)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // See ImportLiveActivity: DI bottom region is edge-to-edge
                    // by default, explicit insets keep content off the curve.
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                Image(systemName: style.icon)
                    .foregroundStyle(style.tint)
                    .symbolEffect(.variableColor.iterative.reversing,
                                  isActive: context.state.outcome == .running)
            } compactTrailing: {
                Text(LiveActivityFormatting.decimal(context.state.recordsDeleted))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(compactTrailingForeground(for: context.state))
            } minimal: {
                Image(systemName: style.icon)
                    .foregroundStyle(style.tint)
                    .symbolEffect(.variableColor.iterative.reversing,
                                  isActive: context.state.outcome == .running)
            }
            .keylineTint(style.tint)
            .widgetURL(liveActivityOpenURL)
        }
    }

    private func statTile(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compactTrailingForeground(for state: WipeActivityAttributes.ContentState) -> Color {
        if state.isPaused { return .orange }
        switch state.outcome {
        case .completed: return .green
        case .failed:    return .red
        case .cancelled: return .orange
        case .running:   return .primary
        }
    }
}

private func outcomeStyle(for outcome: LiveActivityOutcome) -> OutcomeStyle {
    OutcomeStyle.make(
        for: outcome,
        runningIcon: "trash.fill",
        runningTint: .red,
        runningTitle: "Wipe",
        completedTitle: "Wipe complete",
        cancelledTitle: "Wipe cancelled",
        failedTitle: "Wipe failed"
    )
}

private struct WipeLockScreenView: View {
    let state: WipeActivityAttributes.ContentState

    var body: some View {
        let style = outcomeStyle(for: state.outcome)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: style.icon)
                    .font(.title3)
                    .foregroundStyle(style.tint)
                    // Hierarchical only on the static terminal icons —
                    // conflicts with `.variableColor` during the running
                    // animation. See StatsLiveActivity for the rationale.
                    .symbolRenderingMode(state.outcome == .running ? .monochrome : .hierarchical)
                    .symbolEffect(.variableColor.iterative.reversing,
                                  isActive: state.outcome == .running)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headlineCopy(style: style))
                        .font(.headline)
                        .foregroundStyle(LiveActivityPalette.title)
                    if !state.currentTypeLabel.isEmpty
                        && !state.isPaused
                        && state.outcome == .running {
                        Text("Now: \(state.currentTypeLabel)")
                            .font(.caption2)
                            .foregroundStyle(LiveActivityPalette.subtitle)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer()
                Text(LiveActivityFormatting.elapsed(from: state.startedAt))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(LiveActivityPalette.subtitle)
            }

            HStack(spacing: 18) {
                stat(label: "Records deleted",
                     value: LiveActivityFormatting.decimal(state.recordsDeleted),
                     tint: .red)
                stat(label: "Types processed",
                     value: "\(state.typesProcessed) / \(state.totalTypes)",
                     tint: .pink)
            }

            if state.isPaused {
                Label("Open the app to continue — iOS pauses long deletes after a few seconds in the background.",
                      systemImage: "pause.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .labelStyle(.titleAndIcon)
            } else if state.outcome == .completed {
                Label("Tap to open the app.",
                      systemImage: "hand.tap")
                    .font(.caption2)
                    .foregroundStyle(LiveActivityPalette.subtitle)
                    .labelStyle(.titleAndIcon)
            }
        }
        .padding(14)
    }

    private func headlineCopy(style: OutcomeStyle) -> String {
        if state.isPaused { return "Wipe paused" }
        if state.outcome == .running { return "Cleaning previous import" }
        return style.title
    }

    private func stat(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(LiveActivityPalette.subtitle)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
    }
}
