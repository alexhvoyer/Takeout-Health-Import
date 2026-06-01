import ActivityKit
import Foundation

/// Centralised entry-point for starting / updating / ending the app's three
/// Live Activities (import, wipe, stats). Wraps ActivityKit so callers don't
/// have to deal with type erasure across `Activity<…>` generic parameters.
///
/// All public methods are MainActor-bound. ActivityKit itself is fine off
/// MainActor, but every caller in this app lives on @MainActor and storing
/// the activity refs as `@MainActor`-isolated avoids contention.
///
/// Lifecycle constraint we honour: only ONE activity per kind at a time.
/// `start*` ends any stale instance before requesting a new one — guards
/// against a previous crashed run leaving an orphan widget on the lock
/// screen.
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    private init() {}

    private var importActivity: Activity<ImportActivityAttributes>?
    private var wipeActivity: Activity<WipeActivityAttributes>?
    private var statsActivity: Activity<StatsActivityAttributes>?

    /// Cached scene-phase signal driven by `RootView`. Push paths consult
    /// this flag so any `update*` reflects current background status without
    /// callers having to thread the flag through every call site.
    ///
    /// Diverges intentionally from `isAppBackgrounded`: backgrounding does
    /// NOT immediately mean "paused" because `beginBackgroundTask` keeps
    /// work running for ~30 seconds of grace. We delay the LA's paused-flag
    /// flip until that grace is roughly used up — showing "Paused" while
    /// counters are still actively incrementing was the previous confusing
    /// UX.
    private(set) var isAppBackgrounded = false
    /// Effective "the LA should display paused copy" flag. Driven by the
    /// deferred `pauseTask`, not by raw scenePhase. Push paths consult this
    /// — so updates that fire during grace still render the running state.
    private(set) var effectivelyPaused = false
    /// Pending paused-flag flip, scheduled when the app moves to background
    /// and fired once the bg-task grace window is roughly exhausted.
    /// Cancelled if the app returns to foreground first.
    @ObservationIgnored private var pauseTask: Task<Void, Never>?
    /// How long after backgrounding we wait before flipping the LA's
    /// paused flag. 25s sits inside iOS' ~30s bg-task grace window, so by
    /// the time it fires we're typically about to be suspended anyway and
    /// the LA push is one of the last things to reach the surface.
    @ObservationIgnored private let pauseDelay: TimeInterval = 25

    /// Called by `RootView.onChange(of: scenePhase)`. Schedules a deferred
    /// `markPaused(true)` on background; cancels it and unpauses
    /// immediately on foreground.
    func setBackgrounded(_ value: Bool) {
        guard isAppBackgrounded != value else { return }
        isAppBackgrounded = value
        pauseTask?.cancel()
        pauseTask = nil
        if value {
            // Don't mark paused immediately — work continues during bg
            // grace. Schedule the flip for when iOS is about to suspend us.
            let delay = pauseDelay
            pauseTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, isAppBackgrounded else { return }
                effectivelyPaused = true
                markPaused(true)
            }
        } else {
            effectivelyPaused = false
            markPaused(false)
        }
    }

    /// Honour user-level disablement. Users can switch off Live Activities
    /// globally in Settings → Face ID & Passcode → Live Activities; we treat
    /// that as a hard no rather than letting `Activity.request` throw.
    private var areEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    // MARK: - Import

    func startImport(fileName: String,
                     state: ImportActivityAttributes.ContentState) {
        guard areEnabled else { return }
        endImport(state: nil, dismissAfter: 0)
        let attrs = ImportActivityAttributes(fileName: fileName)
        let content = ActivityContent(state: state, staleDate: nil)
        do {
            importActivity = try Activity.request(attributes: attrs, content: content)
        } catch {
            // `Activity.request` can throw if the user's quota for in-flight
            // activities is exhausted or attributes failed encoding. Log and
            // continue without an activity — the in-app UI is the source of
            // truth either way.
            print("LiveActivity request failed (import): \(error)")
        }
    }

    func updateImport(_ state: ImportActivityAttributes.ContentState) {
        guard let activity = importActivity else { return }
        var s = state
        // Don't let callers accidentally reset isPaused while the app is
        // backgrounded — the manager owns that bit.
        s.isPaused = effectivelyPaused
        let content = ActivityContent(state: s, staleDate: nil)
        Task { await activity.update(content) }
    }

    func endImport(state: ImportActivityAttributes.ContentState? = nil,
                   dismissAfter: TimeInterval = 4) {
        guard let activity = importActivity else { return }
        importActivity = nil
        let policy: ActivityUIDismissalPolicy =
            dismissAfter <= 0 ? .immediate : .after(.now + dismissAfter)
        Task {
            if let state {
                let content = ActivityContent(state: state, staleDate: nil)
                // Push terminal state via `update` first — Dynamic Island
                // compact / minimal surfaces re-render on `update()`, not
                // on `end()`. Without this the DI keeps showing the last
                // running-state icon and disappears without the success
                // glyph; only the Lock Screen card was getting the green
                // checkmark. Brief settle lets the transition register.
                await activity.update(content)
                try? await Task.sleep(for: .milliseconds(500))
                await activity.end(content, dismissalPolicy: policy)
            } else {
                await activity.end(nil, dismissalPolicy: policy)
            }
        }
    }

    // MARK: - Wipe

    func startWipe(state: WipeActivityAttributes.ContentState) {
        guard areEnabled else { return }
        endWipe(state: nil, dismissAfter: 0)
        let attrs = WipeActivityAttributes(startedAt: state.startedAt)
        let content = ActivityContent(state: state, staleDate: nil)
        do {
            wipeActivity = try Activity.request(attributes: attrs, content: content)
        } catch {
            print("LiveActivity request failed (wipe): \(error)")
        }
    }

    func updateWipe(_ state: WipeActivityAttributes.ContentState) {
        guard let activity = wipeActivity else { return }
        var s = state
        s.isPaused = effectivelyPaused
        let content = ActivityContent(state: s, staleDate: nil)
        Task { await activity.update(content) }
    }

    func endWipe(state: WipeActivityAttributes.ContentState? = nil,
                 dismissAfter: TimeInterval = 4) {
        guard let activity = wipeActivity else { return }
        wipeActivity = nil
        let policy: ActivityUIDismissalPolicy =
            dismissAfter <= 0 ? .immediate : .after(.now + dismissAfter)
        Task {
            if let state {
                let content = ActivityContent(state: state, staleDate: nil)
                // See `endImport` rationale — update before end so DI
                // surfaces refresh to the outcome icon.
                await activity.update(content)
                try? await Task.sleep(for: .milliseconds(500))
                await activity.end(content, dismissalPolicy: policy)
            } else {
                await activity.end(nil, dismissalPolicy: policy)
            }
        }
    }

    // MARK: - Stats

    func startStats(state: StatsActivityAttributes.ContentState) {
        guard areEnabled else { return }
        endStats(state: nil, dismissAfter: 0)
        let attrs = StatsActivityAttributes(startedAt: state.startedAt)
        let content = ActivityContent(state: state, staleDate: nil)
        do {
            statsActivity = try Activity.request(attributes: attrs, content: content)
        } catch {
            print("LiveActivity request failed (stats): \(error)")
        }
    }

    func updateStats(_ state: StatsActivityAttributes.ContentState) {
        guard let activity = statsActivity else { return }
        var s = state
        s.isPaused = effectivelyPaused
        let content = ActivityContent(state: s, staleDate: nil)
        Task { await activity.update(content) }
    }

    func endStats(state: StatsActivityAttributes.ContentState? = nil,
                  dismissAfter: TimeInterval = 4) {
        guard let activity = statsActivity else { return }
        statsActivity = nil
        let policy: ActivityUIDismissalPolicy =
            dismissAfter <= 0 ? .immediate : .after(.now + dismissAfter)
        Task {
            if let state {
                let content = ActivityContent(state: state, staleDate: nil)
                // See `endImport` rationale — update before end so DI
                // surfaces refresh to the outcome icon.
                await activity.update(content)
                try? await Task.sleep(for: .milliseconds(500))
                await activity.end(content, dismissalPolicy: policy)
            } else {
                await activity.end(nil, dismissalPolicy: policy)
            }
        }
    }

    // MARK: - Orphan reaping

    /// Sweep any Live Activities left over from a previous app session that
    /// was force-quit or crashed mid-run. Without this, the Lock Screen
    /// card would stay frozen on "Importing…" with stale counters until
    /// iOS' default ~8h stale window kicks in — confusing UX and a likely
    /// support ticket. Called from app launch.
    func endOrphanedActivities() {
        // Reap `.active` (still running, never ended) and `.stale` (iOS
        // flagged content as outdated but the card is still visible).
        // Skip `.ended` — those are freshly finalized and lingering inside
        // their `dismissAfter` window; re-ending with `.immediate` would
        // clip the success card to a "split-second checkmark". Skip
        // `.dismissed` — already gone.
        for activity in Activity<ImportActivityAttributes>.activities
            where activity.activityState == .active
                  || activity.activityState == .stale {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        for activity in Activity<WipeActivityAttributes>.activities
            where activity.activityState == .active
                  || activity.activityState == .stale {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        for activity in Activity<StatsActivityAttributes>.activities
            where activity.activityState == .active
                  || activity.activityState == .stale {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    // MARK: - Bulk lifecycle

    /// Flips the `isPaused` flag on every in-flight activity. Called from
    /// `RootView` when `scenePhase` transitions to / from `.background`.
    /// Once paused, the widget shows "Open the app to continue" instead of
    /// pretending the counters are still moving.
    func markPaused(_ paused: Bool) {
        // NB: per-activity guards were previously `guard … else { return }`
        // which exits `markPaused` entirely on the first match — meaning a
        // pause signal could silently skip trailing activities if the first
        // already had the matching flag. Switched to per-block `if`s so each
        // in-flight activity is independently considered.
        if let activity = importActivity, activity.content.state.isPaused != paused {
            var state = activity.content.state
            state.isPaused = paused
            Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
        }
        if let activity = wipeActivity, activity.content.state.isPaused != paused {
            var state = activity.content.state
            state.isPaused = paused
            Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
        }
        if let activity = statsActivity, activity.content.state.isPaused != paused {
            var state = activity.content.state
            state.isPaused = paused
            Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
        }
    }
}
