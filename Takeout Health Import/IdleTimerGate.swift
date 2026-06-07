import UIKit

/// Reference-counted wrapper around `UIApplication.isIdleTimerDisabled`.
/// Multiple long-running operations (import, wipe, stats) can independently
/// hold the gate without fighting each other for the flag — the flag stays
/// `true` while at least one holder is active and flips back to `false`
/// when the last holder releases.
///
/// HIG: Apple permits keeping the screen on during user-initiated long tasks
/// (Maps navigation is the canonical example). Keeping the flag scoped to
/// `start...release` lifecycles per operation keeps us compliant — we never
/// hold it across the whole app session.
@MainActor
enum IdleTimerGate {
    private static var holders: Set<String> = []

    static func hold(_ key: String) {
        holders.insert(key)
        UIApplication.shared.isIdleTimerDisabled = !holders.isEmpty
    }

    static func release(_ key: String) {
        holders.remove(key)
        UIApplication.shared.isIdleTimerDisabled = !holders.isEmpty
    }
}
