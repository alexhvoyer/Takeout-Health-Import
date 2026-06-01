import Foundation
import HealthKit
import Observation

/// Counts samples this app wrote per HealthData category via `HKSampleQuery`
/// with `HKObjectQueryNoLimit`. See `countSamples` for why we don't use
/// `HKAnchoredObjectQuery` (silently caps for some HK types like Active /
/// Resting Energy).
@MainActor
@Observable
final class HealthStats {
    enum Phase: Equatable {
        case idle
        case authorizing
        case counting
        case completed
        case cancelled
        case failed
    }

    var phase: Phase = .idle
    /// Records counted per category. Cached between refreshes.
    var counts: [HealthDataCategory: Int] = [:]
    /// Category currently being counted (for progress label).
    var currentCategory: HealthDataCategory?
    var lastErrorMessage: String?
    var lastRefreshedAt: Date?

    @ObservationIgnored private let store = HKHealthStore()
    @ObservationIgnored private var currentTask: Task<Void, Never>?
    /// True after the first successful `requestAuthorization` in this app
    /// session. Skipping the second call avoids the empty system-sheet
    /// flicker iOS shows even when there's nothing new to ask the user.
    @ObservationIgnored private var hasRequestedAuth = false

    /// Background-task grace + start moment for the Live Activity's elapsed
    /// label. Stats is shorter than Import/Wipe (1–3 minutes typically) but
    /// shares the same long-task UX pattern.
    @ObservationIgnored private let bgTask = BackgroundTaskHolder(name: "CountHealthRecords")
    @ObservationIgnored private var runStartedAt: Date?

    var isRunning: Bool { phase == .authorizing || phase == .counting }

    var totalCount: Int {
        counts.values.reduce(0, +)
    }

    func refresh() {
        guard currentTask == nil else { return }
        guard HKHealthStore.isHealthDataAvailable() else {
            phase = .failed
            lastErrorMessage = "HealthKit is not available on this device."
            return
        }
        lastErrorMessage = nil
        runStartedAt = Date()

        IdleTimerGate.hold("stats")
        bgTask.begin()
        LiveActivityManager.shared.startStats(state: makeLiveActivityState())

        currentTask = Task { [weak self] in
            await self?.run()
            await MainActor.run {
                guard let self else { return }
                self.currentTask = nil
                self.finalizeLiveActivity()
                IdleTimerGate.release("stats")
                self.bgTask.end()
            }
        }
    }

    func cancel() {
        currentTask?.cancel()
    }

    private func run() async {
        // Set `.authorizing` immediately so the badge doesn't keep its previous
        // terminal value (.completed / .failed / .cancelled) flashing during
        // the brief window before counting starts.
        phase = .authorizing
        let types = HealthTypeRegistry.writableSampleTypes
        if !hasRequestedAuth {
            do {
                // Counting needs READ permission for each sample type, but only
                // for samples this app wrote — HealthKit still gates the query
                // through the share+read pair.
                try await store.requestAuthorization(toShare: types, read: types)
                hasRequestedAuth = true
            } catch {
                phase = .failed
                lastErrorMessage = "Authorization failed: \(error.localizedDescription) — open Settings → Apps → Health → Data Access & Devices → this app and grant read access to the categories you want to count."
                return
            }
        }
        if Task.isCancelled {
            phase = .cancelled
            return
        }

        phase = .counting
        counts.removeAll()

        // Refuse to count without a bundle ID — an empty string would match
        // sources lacking a bundleID and over-count.
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            phase = .failed
            lastErrorMessage = "Cannot identify the app bundle. Reinstall the app and try again."
            return
        }

        var partialFailure = false
        for category in HealthDataCategory.allCases {
            if Task.isCancelled { break }
            currentCategory = category
            LiveActivityManager.shared.updateStats(makeLiveActivityState())
            var categoryTotal = 0
            for type in category.hkSampleTypes {
                if Task.isCancelled { break }
                do {
                    // Match every source that shares our bundle ID — catches
                    // historical writes from the same app under a previous
                    // display name (HKSource identity is bundle ID + name,
                    // so name changes split sources otherwise).
                    let sources = try await Self.ourSources(for: type,
                                                            bundleID: bundleID,
                                                            store: store)
                    guard !sources.isEmpty else { continue }
                    let predicate = HKQuery.predicateForObjects(from: sources)
                    categoryTotal += try await Self.countSamples(of: type,
                                                                 predicate: predicate,
                                                                 store: store)
                } catch {
                    // Non-fatal per-type failure — surface the message and
                    // demote phase to .failed so the failure card appears.
                    // Otherwise lastErrorMessage would be hidden behind the
                    // green "Up to date" badge.
                    lastErrorMessage = "\(category.displayName): \(error.localizedDescription)"
                    partialFailure = true
                }
            }
            // Do NOT overwrite with a partially-summed value if we were
            // cancelled mid-category — leave the row showing "—" so a future
            // refresh recomputes from scratch.
            if !Task.isCancelled {
                counts[category] = categoryTotal
                LiveActivityManager.shared.updateStats(makeLiveActivityState())
            }
        }

        currentCategory = nil
        lastRefreshedAt = Date()
        if Task.isCancelled {
            phase = .cancelled
        } else if partialFailure {
            phase = .failed
        } else {
            phase = .completed
        }
    }

    // MARK: - Live Activity bridge

    private func makeLiveActivityState() -> StatsActivityAttributes.ContentState {
        StatsActivityAttributes.ContentState(
            currentCategory: currentCategory?.displayName ?? "",
            totalCounted: totalCount,
            phaseLabel: liveActivityPhaseLabel,
            outcome: liveActivityOutcome,
            isPaused: false,
            startedAt: runStartedAt ?? Date()
        )
    }

    private var liveActivityPhaseLabel: String {
        switch phase {
        case .idle:        return "Idle"
        case .authorizing: return "Requesting permission…"
        case .counting:    return "Counting"
        case .completed:   return "Up to date"
        case .cancelled:   return "Cancelled"
        case .failed:      return "Failed"
        }
    }

    private var liveActivityOutcome: LiveActivityOutcome {
        switch phase {
        case .completed: return .completed
        case .failed:    return .failed
        case .cancelled: return .cancelled
        default:         return .running
        }
    }

    private func finalizeLiveActivity() {
        LiveActivityManager.shared.endStats(
            state: makeLiveActivityState(),
            dismissAfter: 4
        )
        runStartedAt = nil
    }

    /// All HKSources for the given type whose bundleIdentifier matches the
    /// running app. We can't trust `HKSource.default()` alone because each
    /// (bundle, displayName) pair counts as a distinct HKSource — samples
    /// written under a previous display name would otherwise be invisible.
    nonisolated private static func ourSources(for type: HKSampleType,
                                               bundleID: String,
                                               store: HKHealthStore) async throws -> Set<HKSource> {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKSourceQuery(sampleType: type, samplePredicate: nil) { _, sources, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let matching = (sources ?? []).filter { $0.bundleIdentifier == bundleID }
                continuation.resume(returning: Set(matching))
            }
            store.execute(query)
        }
    }

    /// Count all samples of `type` written by sources matching the predicate.
    ///
    /// Previously implemented as a paged `HKAnchoredObjectQuery` loop, which
    /// silently capped at one batch for certain HK types — notably
    /// `activeEnergyBurned` / `basalEnergyBurned`. Anchored queries are
    /// semantically designed for incremental sync ("samples since this
    /// anchor"), not bulk counts; subsequent calls with the previous anchor
    /// return the *delta* since the anchor, which in steady state is zero.
    /// That made e.g. Resting Energy report 0 even when the store contained
    /// the samples (visible in the Apple Health app).
    ///
    /// Implementation uses `HKSampleQuery` chunked by 365-day windows. A
    /// single no-limit query would correctly count but could materialise
    /// gigabytes of samples for high-frequency types (5 s heart-rate over
    /// a multi-year takeout). Year-window chunking bounds peak memory at
    /// the largest single year — typically under ~50 MB even for the
    /// densest types.
    nonisolated private static func countSamples(of type: HKSampleType,
                                                 predicate: NSPredicate,
                                                 store: HKHealthStore) async throws -> Int {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        // 20 years backstop — covers every realistic Fitbit history while
        // keeping the chunk count bounded. Earlier samples (if any) get
        // swept by the first chunk's open-ended lower bound.
        let lookback = calendar.date(byAdding: .year, value: -20, to: now) ?? now
        var total = 0
        var chunkStart = lookback
        // First chunk reaches back to .distantPast to catch samples older
        // than our 20-year horizon.
        var lowerBound: Date = .distantPast
        while chunkStart < now {
            if Task.isCancelled { break }
            let chunkEnd = calendar.date(byAdding: .year, value: 1, to: chunkStart) ?? now
            let actualEnd = min(chunkEnd, now)
            total += try await countSamplesInRange(type: type,
                                                   predicate: predicate,
                                                   start: lowerBound,
                                                   end: actualEnd,
                                                   store: store)
            lowerBound = actualEnd
            chunkStart = chunkEnd
        }
        return total
    }

    nonisolated private static func countSamplesInRange(type: HKSampleType,
                                                        predicate: NSPredicate,
                                                        start: Date,
                                                        end: Date,
                                                        store: HKHealthStore) async throws -> Int {
        let datePredicate = HKQuery.predicateForSamples(withStart: start,
                                                        end: end,
                                                        options: [.strictStartDate])
        let combined = NSCompoundPredicate(andPredicateWithSubpredicates: [predicate, datePredicate])
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type,
                                      predicate: combined,
                                      limit: HKObjectQueryNoLimit,
                                      sortDescriptors: nil) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: samples?.count ?? 0)
            }
            store.execute(query)
        }
    }
}
