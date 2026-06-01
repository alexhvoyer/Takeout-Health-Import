import ActivityKit
import SwiftUI
import WidgetKit

/// Live Activity for the long-running zip import. Surfaces on:
/// - Lock Screen / Banner — full card with counters; switches to a green
///   "Import complete" card on success, red on failure, orange on cancel.
/// - Dynamic Island compact — pink heart-down glyph (animated while
///   running via `.symbolEffect(.variableColor.iterative.reversing)`) and
///   saved-records count, swapping to checkmark/X/stop on terminal states.
/// - Dynamic Island expanded — four regions with the same outcome-driven UI.
/// - Dynamic Island minimal — outcome icon only.
struct ImportLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ImportActivityAttributes.self) { context in
            ImportLockScreenView(state: context.state,
                                 fileName: context.attributes.fileName)
                // Near-black anchor (Apple Workout LA aesthetic): translucent
                // overlay system handles the material, but the dark base
                // guarantees value-text contrast over any wallpaper.
                // Coloured tints competed with the wallpaper and washed
                // out the brand-tinted counters.
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
                // Tap on the Lock Screen card delivers this URL to the host
                // app via `onOpenURL` and brings the app to the foreground.
                .widgetURL(liveActivityOpenURL)
        } dynamicIsland: { context in
            let style = outcomeStyle(for: context.state.outcome)
            return DynamicIsland {
                // Leading/trailing sit at the very top of the island,
                // separated by the camera notch — keep them short. Main
                // content goes into `.bottom` (full-width) so it doesn't
                // get squeezed into the narrow centre slot.
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        // The leading region is narrow — without `.lineLimit(1)`
                        // longer terminal titles ("Import complete") wrap
                        // to two lines and look broken. `minimumScaleFactor`
                        // shrinks instead of truncating when there's no room.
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
                    // Leading/trailing regions also render edge-to-edge —
                    // explicit insets keep label and timer off the capsule's
                    // outer curve.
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
                        // Status line — paused message takes precedence,
                        // then running phase label, otherwise nothing
                        // (leading region already carries the outcome).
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
                            statTile(label: "Saved",
                                     value: context.state.recordsSaved,
                                     tint: .pink)
                            statTile(label: "Parsed",
                                     value: context.state.recordsParsed,
                                     tint: .blue)
                            statTile(label: "Errors",
                                     value: context.state.errorsCount,
                                     tint: .orange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // The DI bottom region renders edge-to-edge by default —
                    // system gives no internal margin. Add explicit insets
                    // so content (especially the right-most stat tile)
                    // doesn't kiss the capsule's curved edge.
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                Image(systemName: style.icon)
                    .foregroundStyle(style.tint)
                    // `.variableColor.iterative.reversing` cycles through the
                    // symbol's hierarchical layers — a clear "running" cue
                    // for users glancing at the Dynamic Island.
                    .symbolEffect(.variableColor.iterative.reversing,
                                  isActive: context.state.outcome == .running)
            } compactTrailing: {
                Text(LiveActivityFormatting.decimal(context.state.recordsSaved))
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

    private func statTile(label: String, value: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(LiveActivityFormatting.decimal(value))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compactTrailingForeground(for state: ImportActivityAttributes.ContentState) -> Color {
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
        runningIcon: "arrow.down.heart.fill",
        runningTint: .pink,
        runningTitle: "Import",
        completedTitle: "Import complete",
        cancelledTitle: "Import cancelled",
        failedTitle: "Import failed"
    )
}

/// Lock Screen / Banner presentation. Wider canvas than Dynamic Island, so
/// we can show the file name, full counters, and an explicit terminal-state
/// banner.
private struct ImportLockScreenView: View {
    let state: ImportActivityAttributes.ContentState
    let fileName: String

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
                    Text(fileName)
                        .font(.caption2)
                        .foregroundStyle(LiveActivityPalette.subtitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Text(LiveActivityFormatting.elapsed(from: state.startedAt))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(LiveActivityPalette.subtitle)
            }

            HStack(spacing: 18) {
                stat(label: "Saved",
                     value: state.recordsSaved,
                     tint: .pink)
                stat(label: "Parsed",
                     value: state.recordsParsed,
                     tint: .blue)
                stat(label: "Errors",
                     value: state.errorsCount,
                     tint: .orange)
            }

            if state.isPaused {
                Label("Open the app to continue — iOS pauses long imports after a few seconds in the background.",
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
        if state.isPaused { return "Import paused" }
        if state.outcome == .running { return "Importing fitness history" }
        return style.title
    }

    private func stat(label: String, value: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(LiveActivityPalette.subtitle)
            Text(LiveActivityFormatting.decimal(value))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
    }
}
