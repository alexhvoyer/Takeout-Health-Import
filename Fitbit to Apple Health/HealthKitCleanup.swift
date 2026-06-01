import Foundation
import HealthKit
import Observation

/// Bulk-deletes all samples this app has written to HealthKit. Way faster than
/// Health.app's UI delete because it goes straight through the HK API per type
/// instead of iterating individual rows.
@MainActor
@Observable
final class HealthKitCleanup {
    enum Phase: Equatable {
        case idle
        case authorizing
        case deleting
        case completed
        case cancelled
        case failed
    }

    var phase: Phase = .idle
    var typesProcessed: Int = 0
    var totalTypes: Int = 0
    /// Aggregate count of records removed. Reported by `deleteObjects` per type.
    var deletedTotal: Int = 0
    /// Name of the sample type currently being wiped (for the progress label).
    var currentTypeLabel: String = ""
    var lastErrorMessage: String?
    var startedAt: Date?
    var finishedAt: Date?

    /// Optional date range to scope deletion. nil = wipe everything this app
    /// wrote, regardless of when. When set, samples outside the range are not
    /// touched.
    var dateRange: ClosedRange<Date>?

    /// Categories the user enabled. Only their HK types will be deleted.
    /// Defaults to every category.
    var enabledCategories: Set<HealthDataCategory> = HealthDataCategory.allEnabled

    @ObservationIgnored private let store = HKHealthStore()
    @ObservationIgnored private var currentTask: Task<Void, Never>?
    /// True after the first successful `requestAuthorization` in this app
    /// session — second call would flash an empty system sheet.
    @ObservationIgnored private var hasRequestedAuth = false

    /// Background-task token holder. Begins when the wipe starts (~30s grace
    /// if the user backgrounds the app) and ends on termination.
    @ObservationIgnored private let bgTask = BackgroundTaskHolder(name: "WipeFitbitData")

    var isRunning: Bool {
        switch phase {
        case .authorizing, .deleting: return true
        default: return false
        }
    }

    var elapsed: TimeInterval? {
        guard let startedAt else { return nil }
        return (finishedAt ?? Date()).timeIntervalSince(startedAt)
    }

    /// Elapsed seconds as of `date`. Used by `TimelineView` so the timer label
    /// keeps ticking when no other observable state is changing (e.g. during
    /// a long single-type delete) and after lock-screen / unlock.
    func elapsed(at date: Date) -> TimeInterval? {
        guard let startedAt else { return nil }
        let endAt = finishedAt ?? date
        return endAt.timeIntervalSince(startedAt)
    }

    func start() {
        guard currentTask == nil else { return }
        guard HKHealthStore.isHealthDataAvailable() else {
            phase = .failed
            lastErrorMessage = "HealthKit is not available on this device."
            return
        }
        resetCounters()
        startedAt = Date()
        finishedAt = nil

        // Same long-task pattern as Import: keep the screen on, grab a bg
        // grace window, surface a Live Activity for Lock Screen + Dynamic
        // Island.
        IdleTimerGate.hold("wipe")
        bgTask.begin()
        LiveActivityManager.shared.startWipe(state: makeLiveActivityState())

        currentTask = Task { [weak self] in
            await self?.run()
            await MainActor.run {
                guard let self else { return }
                self.currentTask = nil
                self.finalizeLiveActivity()
                IdleTimerGate.release("wipe")
                self.bgTask.end()
            }
        }
    }

    func cancel() {
        currentTask?.cancel()
    }

    private func resetCounters() {
        typesProcessed = 0
        totalTypes = 0
        deletedTotal = 0
        currentTypeLabel = ""
        lastErrorMessage = nil
    }

    private func run() async {
        // Set `.authorizing` immediately so the badge can't display a stale
        // terminal value from a previous run while we set things up.
        phase = .authorizing
        let categoryTypes = Set(enabledCategories.flatMap(\.hkSampleTypes))
        let types = HealthTypeRegistry.writableSampleTypes.intersection(categoryTypes)
        if !hasRequestedAuth {
            do {
                // `deleteObjects(of:predicate:)` needs BOTH share+read auth
                // on iOS 17+. Without read auth it returns 0 silently for
                // every type — the wipe appears to succeed while deleting
                // nothing. Source-predicate still scopes deletion to samples
                // we wrote, so granting read isn't a privacy concern: we
                // already have those samples by definition.
                try await store.requestAuthorization(toShare: types, read: types)
                hasRequestedAuth = true
            } catch {
                phase = .failed
                lastErrorMessage = "Authorization failed: \(error.localizedDescription)"
                finishedAt = Date()
                return
            }
        }
        if Task.isCancelled {
            finishedAt = Date()
            phase = .cancelled
            return
        }

        phase = .deleting
        totalTypes = types.count
        let store = self.store
        // Match every HKSource that shares our bundle ID — catches historical
        // writes from the same app under a previous display name. Refuse to
        // run if the bundle identifier somehow isn't available; an empty
        // string would match HKSources lacking a bundleID and over-delete.
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            phase = .failed
            lastErrorMessage = "Cannot identify the app bundle. Reinstall the app and try again."
            finishedAt = Date()
            return
        }

        // `.strictStartDate` anchors the date filter on the sample's
        // startDate (must be within [lower, upper)). This matches the
        // import-side `isInDateRange` filter (which also keys off start)
        // — symmetry means wipe and import touch the same set.
        let datePredicate: NSPredicate? = dateRange.map { range in
            HKQuery.predicateForSamples(withStart: range.lowerBound,
                                       end: range.upperBound,
                                       options: [.strictStartDate])
        }

        // NB: HK's `deleteObjects` is not cancellation-aware; an in-flight call
        // for one type runs to completion regardless of `Task.isCancelled`.
        // We only honor cancellation at the boundary between types.
        var partialFailure = false
        for type in types {
            if Task.isCancelled { break }
            currentTypeLabel = Self.label(for: type)
            LiveActivityManager.shared.updateWipe(makeLiveActivityState())

            // Per-type source enumeration: bundle-matched HKSources for this
            // sample type. No matches = nothing of ours to delete; skip.
            let sources: Set<HKSource>
            do {
                sources = try await Self.ourSources(for: type,
                                                    bundleID: bundleID,
                                                    store: store)
            } catch {
                lastErrorMessage = "\(Self.label(for: type)): \(error.localizedDescription)"
                partialFailure = true
                typesProcessed += 1
                continue
            }
            guard !sources.isEmpty else {
                typesProcessed += 1
                continue
            }
            let sourcePredicate = HKQuery.predicateForObjects(from: sources)
            let predicate: NSPredicate = datePredicate.map {
                NSCompoundPredicate(andPredicateWithSubpredicates: [sourcePredicate, $0])
            } ?? sourcePredicate

            do {
                let deleted = try await store.deleteObjects(of: type,
                                                           predicate: predicate)
                deletedTotal += deleted
            } catch {
                // Some type-specific failures are expected (e.g. read-only system
                // types we never wrote to). Track the latest one but don't abort.
                lastErrorMessage = "\(Self.label(for: type)): \(error.localizedDescription)"
            }
            typesProcessed += 1
            LiveActivityManager.shared.updateWipe(makeLiveActivityState())
        }

        finishedAt = Date()
        if Task.isCancelled {
            phase = .cancelled
        } else if partialFailure {
            // Mark failed rather than "completed" so the UI doesn't claim a
            // clean wipe when one or more types couldn't be source-resolved.
            phase = .failed
        } else {
            phase = .completed
        }
        currentTypeLabel = ""
    }

    /// All HKSources for the given type whose bundleIdentifier matches the
    /// running app. `HKSource.default()` only returns the *current* (bundle,
    /// displayName) pair — historical writes under a previous display name
    /// would otherwise be invisible to the wipe and never get cleared.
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

    // MARK: - Live Activity bridge

    /// Snapshot of observable state for ActivityKit. `isPaused` is owned by
    /// the manager and overridden on push.
    private func makeLiveActivityState() -> WipeActivityAttributes.ContentState {
        WipeActivityAttributes.ContentState(
            recordsDeleted: deletedTotal,
            typesProcessed: typesProcessed,
            totalTypes: totalTypes,
            currentTypeLabel: currentTypeLabel,
            phaseLabel: liveActivityPhaseLabel,
            outcome: liveActivityOutcome,
            isPaused: false,
            startedAt: startedAt ?? Date()
        )
    }

    private var liveActivityPhaseLabel: String {
        switch phase {
        case .idle:        return "Idle"
        case .authorizing: return "Requesting permission…"
        case .deleting:    return "Wiping"
        case .completed:   return "Done"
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
        LiveActivityManager.shared.endWipe(
            state: makeLiveActivityState(),
            dismissAfter: 6
        )
    }

    /// Human-readable label for the progress UI. HKSampleType's
    /// `identifier` is verbose — strip the prefix.
    private static func label(for type: HKSampleType) -> String {
        if type == HKObjectType.workoutType() { return "Workouts" }
        let id = type.identifier
        return id
            .replacingOccurrences(of: "HKQuantityTypeIdentifier", with: "")
            .replacingOccurrences(of: "HKCategoryTypeIdentifier", with: "")
    }
}
