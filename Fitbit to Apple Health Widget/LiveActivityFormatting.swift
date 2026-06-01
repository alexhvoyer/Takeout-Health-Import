import Foundation
import SwiftUI

/// Stable URL the system delivers to the host app via `onOpenURL(_:)` when
/// the user taps a Live Activity surface (Lock Screen card, Dynamic Island
/// compact / minimal). Without `widgetURL(_:)` set, taps on the Lock Screen
/// card are inconsistently routed — providing any URL nails down the
/// "tap opens the app" behaviour even though the app currently doesn't
/// deep-link on receipt.
let liveActivityOpenURL = URL(string: "fitbittoapplehealth://liveactivity")!

/// Shared colour palette for the dark-anchored Lock Screen LA cards. We
/// use explicit white instead of `.primary` because `.primary` doesn't
/// reliably resolve to white in Live Activity contexts when the system
/// renders our card over a light wallpaper — empirically `.primary` ends
/// up barely-readable grey. Pinned to one source of truth so a future
/// light-mode adaptation is a single edit.
enum LiveActivityPalette {
    static let title: Color = .white
    static let subtitle: Color = .white.opacity(0.6)
}

/// Visual style derived from a Live Activity outcome. The widget switches
/// icon, tint, and title copy on this, so users see an explicit "Done" /
/// "Failed" / "Cancelled" card before the activity auto-dismisses instead
/// of it silently disappearing.
struct OutcomeStyle {
    let icon: String
    let tint: Color
    let title: String

    static func make(for outcome: LiveActivityOutcome,
                     runningIcon: String,
                     runningTint: Color,
                     runningTitle: String,
                     completedTitle: String,
                     cancelledTitle: String,
                     failedTitle: String) -> OutcomeStyle {
        switch outcome {
        case .running:
            return OutcomeStyle(icon: runningIcon,
                                tint: runningTint,
                                title: runningTitle)
        case .completed:
            return OutcomeStyle(icon: "checkmark.seal.fill",
                                tint: .green,
                                title: completedTitle)
        case .cancelled:
            return OutcomeStyle(icon: "stop.circle.fill",
                                tint: .orange,
                                title: cancelledTitle)
        case .failed:
            return OutcomeStyle(icon: "exclamationmark.triangle.fill",
                                tint: .red,
                                title: failedTitle)
        }
    }
}

/// Shared widget-extension helpers. Number/time formatting kept module-local
/// (not in `Shared Live Activity/`) because the widget needs them but the
/// main app already has its own formatters.
enum LiveActivityFormatting {
    private static let decimal: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    static func decimal(_ value: Int) -> String {
        decimal.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// HH:MM:SS for ≥1h, MM:SS otherwise. `Text(timerInterval:)` would
    /// auto-tick without us pushing updates, but it doesn't render hours and
    /// only formats a single style — manual format gives the same look as
    /// the in-app elapsed label.
    static func elapsed(from start: Date) -> String {
        let total = max(0, Int(Date().timeIntervalSince(start)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}
