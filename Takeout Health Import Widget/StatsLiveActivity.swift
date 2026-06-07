import ActivityKit
import SwiftUI
import WidgetKit

/// Live Activity for the stats-count flow. Same outcome-driven UI pattern
/// as Import / Wipe: animated chart glyph while running, green checkmark on
/// success, red exclamation on failure, orange stop on cancellation.
struct StatsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StatsActivityAttributes.self) { context in
            StatsLockScreenView(state: context.state)
                // Near-black anchor (Apple Workout LA aesthetic): translucent
                // overlay system handles the material, but the dark base
                // guarantees text contrast over any wallpaper. Coloured
                // tints (blue/pink/red) competed with the Lock Screen
                // wallpaper and washed out value text.
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(liveActivityOpenURL)
        } dynamicIsland: { context in
            let style = outcomeStyle(for: context.state.outcome)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        // See ImportLiveActivity: `.lineLimit(1)` keeps
                        // terminal titles on one line in the narrow slot.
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
                        // Combined status line: "Now: Heart rate" merges
                        // the running phase ("Counting") with the active
                        // category — avoids the duplicate "Counting" /
                        // "Counting: Heart rate" stack that read as a UI
                        // glitch.
                        if context.state.isPaused {
                            Label("Paused — open the app to continue",
                                  systemImage: "pause.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                                .labelStyle(.titleAndIcon)
                        } else if context.state.outcome == .running
                                  && !context.state.currentCategory.isEmpty {
                            HStack(spacing: 4) {
                                Text("Now:")
                                    .foregroundStyle(.secondary)
                                Text(context.state.currentCategory)
                                    .foregroundStyle(.blue)
                                    .fontWeight(.semibold)
                            }
                            .font(.caption)
                        } else if context.state.outcome == .running {
                            Text(context.state.phaseLabel)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        // Single prominent metric.
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("Total counted")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(LiveActivityFormatting.decimal(context.state.totalCounted))
                                .font(.title3.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.blue)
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
                Text(LiveActivityFormatting.decimal(context.state.totalCounted))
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

    private func compactTrailingForeground(for state: StatsActivityAttributes.ContentState) -> Color {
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
        runningIcon: "chart.bar.fill",
        runningTint: .blue,
        runningTitle: "Stats",
        completedTitle: "Stats updated",
        cancelledTitle: "Stats cancelled",
        failedTitle: "Counting failed"
    )
}

private struct StatsLockScreenView: View {
    let state: StatsActivityAttributes.ContentState

    var body: some View {
        let style = outcomeStyle(for: state.outcome)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: style.icon)
                    .font(.title3)
                    .foregroundStyle(style.tint)
                    // `.variableColor` and `.hierarchical` conflict — use
                    // hierarchical only on the static terminal icons for
                    // richer multi-tone depth (e.g. green seal, red
                    // triangle).
                    .symbolRenderingMode(state.outcome == .running ? .monochrome : .hierarchical)
                    .symbolEffect(.variableColor.iterative.reversing,
                                  isActive: state.outcome == .running)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headlineCopy(style: style))
                        .font(.headline)
                        .foregroundStyle(LiveActivityPalette.title)
                    if !state.currentCategory.isEmpty
                        && !state.isPaused
                        && state.outcome == .running {
                        Text("Now: \(state.currentCategory)")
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

            // Single prominent metric — drops the previous redundant "Phase"
            // tile (phase is already conveyed by the headline).
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Total counted")
                    .font(.footnote)
                    .foregroundStyle(LiveActivityPalette.subtitle)
                Spacer()
                Text(LiveActivityFormatting.decimal(state.totalCounted))
                    .font(.title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.blue)
            }

            if state.isPaused {
                Label("Open the app to continue — iOS pauses the count after a few seconds in the background.",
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
        if state.isPaused { return "Counting paused" }
        if state.outcome == .running { return "Counting health records" }
        return style.title
    }
}
