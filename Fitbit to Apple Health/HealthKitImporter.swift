import Foundation
import HealthKit
import Observation
import os

@MainActor
@Observable
final class HealthKitImporter {
    enum Phase: Equatable {
        case idle
        case authorizing
        case preparing
        case importing
        case completed
        case cancelled
        case failed
    }

    var phase: Phase = .idle
    var recordsParsed: Int = 0
    var recordsSaved: Int = 0
    var errorsCount: Int = 0
    var lastErrorMessage: String?
    /// Informational status (e.g. iCloud download in progress). Rendered
    /// without a warning icon — separate from `lastErrorMessage` to keep the
    /// "error vs progress" semantics clear.
    var statusMessage: String?
    var startedAt: Date?
    var finishedAt: Date?

    /// User-tunable options applied only when the source is a Google Takeout
    /// zip. Ignored for legacy XML imports.
    var takeoutOptions = FitbitTakeoutSource.Options.default

    @ObservationIgnored private let store = HKHealthStore()
    @ObservationIgnored private var currentTask: Task<Void, Never>?
    /// True after the first successful `requestAuthorization` in this app
    /// session — second call would flash an empty system sheet.
    @ObservationIgnored private var hasRequestedAuth = false

    /// Background-task token holder. Begins when the run starts (gives ~30s
    /// of grace if the user backgrounds the app) and ends on termination.
    @ObservationIgnored private let bgTask = BackgroundTaskHolder(name: "ImportFitbitData")
    /// File name captured for the Live Activity. Static for the activity's
    /// lifetime; counters live in the content state.
    @ObservationIgnored private var liveActivityFileName: String?
    /// Last time we pushed an update to the Live Activity. ActivityKit
    /// coalesces internally but sustained high-frequency pushes can cause
    /// observable lag in the rendered counter. 4 Hz is plenty for a number
    /// that's visually meaningful at ±1k.
    @ObservationIgnored private var lastLiveActivityPushAt: Date = .distantPast
    private static let minLiveActivityPushInterval: TimeInterval = 0.25

    var isRunning: Bool {
        switch phase {
        case .authorizing, .preparing, .importing: return true
        default: return false
        }
    }

    var healthDataAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    var elapsed: TimeInterval? {
        guard let startedAt else { return nil }
        return (finishedAt ?? Date()).timeIntervalSince(startedAt)
    }

    /// Elapsed seconds as of `date`. Used by `TimelineView` so the timer label
    /// keeps ticking when no other observable state is changing.
    func elapsed(at date: Date) -> TimeInterval? {
        guard let startedAt else { return nil }
        let endAt = finishedAt ?? date
        return endAt.timeIntervalSince(startedAt)
    }

    func startImport(from url: URL) {
        guard currentTask == nil else { return }
        guard healthDataAvailable else {
            phase = .failed
            lastErrorMessage = "HealthKit is not available on this device."
            return
        }
        resetCounters()
        startedAt = Date()
        finishedAt = nil

        // Keep the screen on while the import runs (Maps-style HIG-allowed
        // pattern for user-initiated long tasks), grab a background-task
        // grace window so the LA can finalise after the user switches apps,
        // and surface a Live Activity for Lock Screen / Dynamic Island.
        liveActivityFileName = url.lastPathComponent
        IdleTimerGate.hold("import")
        bgTask.begin()
        LiveActivityManager.shared.startImport(
            fileName: liveActivityFileName ?? url.lastPathComponent,
            state: makeLiveActivityState()
        )

        currentTask = Task { [weak self] in
            await self?.run(url: url)
            await MainActor.run {
                guard let self else { return }
                self.currentTask = nil
                self.finalizeLiveActivity()
                IdleTimerGate.release("import")
                self.bgTask.end()
            }
        }
    }

    func cancel() {
        currentTask?.cancel()
    }

    private func resetCounters() {
        recordsParsed = 0
        recordsSaved = 0
        errorsCount = 0
        lastErrorMessage = nil
    }

    private func run(url: URL) async {
        // Set `.authorizing` immediately so the badge can't display a stale
        // terminal value from a previous run while we set things up.
        phase = .authorizing
        let types = HealthTypeRegistry.writableSampleTypes
        if !hasRequestedAuth {
            do {
                try await store.requestAuthorization(toShare: types, read: [])
                hasRequestedAuth = true
            } catch {
                phase = .failed
                lastErrorMessage = "Authorization failed: \(error.localizedDescription) — open Settings → Apps → Health → Data Access & Devices → this app and enable all categories you want to import."
                finishedAt = Date()
                return
            }
        }
        if Task.isCancelled {
            phase = .cancelled
            finishedAt = Date()
            return
        }

        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess { url.stopAccessingSecurityScopedResource() }
        }

        // iCloud Drive items can be cloud-only "stubs" — the central
        // directory at the tail of the zip reads fine, but extracting an
        // entry whose byte-range isn't local yet fails silently. Trigger
        // an explicit download and wait until the file is fully local.
        phase = .preparing
        do {
            try await Self.ensureFullyDownloaded(url: url) { [weak self] message in
                self?.statusMessage = message
            }
        } catch is CancellationError {
            statusMessage = nil
            phase = .cancelled
            finishedAt = Date()
            return
        } catch {
            statusMessage = nil
            phase = .failed
            lastErrorMessage = "Couldn't fetch the file from iCloud: \(error.localizedDescription) — try downloading the zip from Files first (long-press → Download Now), then re-pick it."
            finishedAt = Date()
            return
        }
        // Even after `.current` status, an iCloud item's byte-ranges can be
        // fetched lazily by the kernel — ZIPFoundation seeks into the file
        // and may receive partial bytes for any entry whose chunk wasn't
        // pre-materialised. Eliminate that class of bug by copying the file
        // into our temp directory in one coordinated read; the result is a
        // sandbox-local file ZIPFoundation can stream from deterministically.
        let parseURL: URL
        let needsCleanup: Bool
        do {
            statusMessage = "Copying the file into the app sandbox so iCloud chunks materialise reliably…"
            let (local, copied) = try await Self.materializeLocalCopy(of: url)
            parseURL = local
            needsCleanup = copied
            statusMessage = nil
        } catch is CancellationError {
            statusMessage = nil
            phase = .cancelled
            finishedAt = Date()
            return
        } catch {
            statusMessage = nil
            phase = .failed
            lastErrorMessage = "Couldn't copy the file into the app's storage: \(error.localizedDescription) — check that there's enough free space on the device (large Fitbit exports can run several GB) and try again."
            finishedAt = Date()
            return
        }
        defer {
            if needsCleanup {
                try? FileManager.default.removeItem(at: parseURL)
            }
        }

        phase = .importing

        let store = self.store
        let report: @MainActor @Sendable (ProgressUpdate) -> Void = { [weak self] update in
            guard let self else { return }
            if let parsed = update.parsed { self.recordsParsed = parsed }
            if let saved = update.saved { self.recordsSaved = saved }
            if let errors = update.errors { self.errorsCount = errors }
            if let msg = update.errorMessage { self.lastErrorMessage = msg }
            // Throttle LA pushes to ~4 Hz. ActivityKit coalesces internally,
            // but sustained 50+ Hz pushes during a fast parse can produce
            // visible lag between the in-app counter and the LA — the LA
            // sees a backed-up queue while the in-app number is realtime.
            let now = Date()
            if now.timeIntervalSince(self.lastLiveActivityPushAt) >= Self.minLiveActivityPushInterval {
                self.lastLiveActivityPushAt = now
                LiveActivityManager.shared.updateImport(self.makeLiveActivityState())
            }
        }
        let state = ImportState(store: store, report: report)

        let takeoutOptions = self.takeoutOptions
        let isZip = parseURL.pathExtension.lowercased() == "zip"
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ImportOutcome, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let sink = BatchSink { batch, totalParsed in
                        state.consume(batch: batch, totalParsed: totalParsed)
                    }
                    do {
                        if isZip {
                            let src = FitbitTakeoutSource(url: parseURL,
                                                          options: takeoutOptions,
                                                          sink: sink)
                            try src.run()
                        } else {
                            let parser = HealthExportParser(sink: sink)
                            try parser.parse(url: parseURL)
                        }
                        if state.isCancelled {
                            continuation.resume(returning: .cancelled)
                        } else {
                            continuation.resume(returning: .success)
                        }
                    } catch is CancellationError {
                        continuation.resume(returning: .cancelled)
                    } catch {
                        if state.isCancelled {
                            continuation.resume(returning: .cancelled)
                        } else {
                            continuation.resume(returning: .failure(error))
                        }
                    }
                }
            }
        } onCancel: {
            state.markCancelled()
        }

        finishedAt = Date()
        switch outcome {
        case .success:
            phase = .completed
            // Heuristic: parser ran but HealthKit accepted zero samples.
            // Most often that's a revoked write permission that we don't
            // get told about. Surface a hint instead of celebrating zero.
            if recordsParsed > 0 && recordsSaved == 0 && lastErrorMessage == nil {
                lastErrorMessage = "HealthKit didn't accept any of the parsed records. Open Settings → Apps → Health → Data Access & Devices → this app and make sure all categories are allowed to share."
            }
        case .cancelled:
            phase = .cancelled
        case .failure(let error):
            phase = .failed
            // Recovery suggestion appended to whatever the parser threw —
            // most parser failures are recoverable by re-picking the file.
            lastErrorMessage = "\(error.localizedDescription) — re-pick the file and try again. If the error persists, the takeout archive may be incomplete; re-download from Google Takeout."
        }
    }

    // MARK: - Live Activity bridge

    /// Builds the current `ContentState` snapshot from observable properties.
    /// `isPaused` is owned by `LiveActivityManager`, so we always pass false
    /// here — the manager overrides it in `updateImport(_:)`.
    private func makeLiveActivityState() -> ImportActivityAttributes.ContentState {
        ImportActivityAttributes.ContentState(
            recordsParsed: recordsParsed,
            recordsSaved: recordsSaved,
            errorsCount: errorsCount,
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
        case .preparing:   return "Preparing file…"
        case .importing:   return "Importing"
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

    /// End the activity with the final state visible for a few seconds, so
    /// users see the terminal phase before the LA auto-dismisses.
    private func finalizeLiveActivity() {
        LiveActivityManager.shared.endImport(
            state: makeLiveActivityState(),
            dismissAfter: 6
        )
        liveActivityFileName = nil
    }

    fileprivate enum ImportOutcome {
        case success
        case cancelled
        case failure(Error)
    }

    fileprivate struct ProgressUpdate: Sendable {
        var parsed: Int?
        var saved: Int?
        var errors: Int?
        var errorMessage: String?
    }

    /// If `url` points at an iCloud-ubiquitous item that isn't fully local,
    /// trigger a download and poll until the file reports `.current` or the
    /// timeout (5 min) elapses. Locally-resident files (Files → On My iPhone,
    /// app sandbox) are no-ops.
    private static func ensureFullyDownloaded(
        url: URL,
        status: @escaping @MainActor @Sendable (String) -> Void
    ) async throws {
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ]
        // First call is non-`try?`: a hard failure here means we can't tell
        // ubiquitous-vs-local and would risk silently skipping the wait, then
        // hitting an opaque ZIPFoundation extract failure downstream.
        let values = try url.resourceValues(forKeys: keys)
        guard values.isUbiquitousItem == true else {
            return  // local file — nothing to do
        }
        if values.ubiquitousItemDownloadingStatus == .current { return }

        try FileManager.default.startDownloadingUbiquitousItem(at: url)
        await MainActor.run {
            status("Downloading the file from iCloud — first import on this device can take a few minutes. Wi-Fi is much faster than cellular for a 383 MB takeout.")
        }

        let pollInterval: UInt64 = 1_000_000_000  // 1 s
        // 30 min — large takeouts on cellular need it.
        let deadline = Date().addingTimeInterval(1800)
        while Date() < deadline {
            try Task.checkCancellation()
            // Subsequent reads use `try?` because a transient FS error
            // shouldn't abort the wait; we just retry next tick.
            let v = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            if v?.ubiquitousItemDownloadingStatus == .current {
                return
            }
            try await Task.sleep(nanoseconds: pollInterval)
        }
        throw ICloudDownloadError.timedOut
    }

    /// Copy `source` into the app's temp directory so subsequent reads happen
    /// against a fully-materialised local file. Returned URL is the local copy
    /// plus a flag indicating whether the caller should clean it up.
    ///
    /// We always copy when the source is ubiquitous (iCloud) or sits outside
    /// our sandbox — both cases can present byte-range fetching surprises to
    /// ZIPFoundation. Sources already inside the sandbox are returned as-is.
    private static func materializeLocalCopy(of source: URL) async throws -> (URL, Bool) {
        let fm = FileManager.default
        // Coarse "in-sandbox" check: any URL under our temp/Documents path.
        let docs = try fm.url(for: .documentDirectory,
                              in: .userDomainMask,
                              appropriateFor: nil,
                              create: false)
        let tmp = fm.temporaryDirectory
        let sourcePath = source.standardizedFileURL.path
        // Trailing slash guards against `/Documents-other/foo.zip` matching
        // the `/Documents` prefix as a substring.
        let docsPrefix = docs.standardizedFileURL.path + "/"
        let tmpPrefix  = tmp.standardizedFileURL.path  + "/"
        if sourcePath.hasPrefix(docsPrefix) || sourcePath.hasPrefix(tmpPrefix) {
            return (source, false)
        }

        try Task.checkCancellation()

        let ext = source.pathExtension
        let destName = "import-\(UUID().uuidString)" + (ext.isEmpty ? "" : ".\(ext)")
        let dest = tmp.appendingPathComponent(destName)
        try await Task.detached(priority: .userInitiated) {
            var coordError: NSError?
            var caught: Error?
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(readingItemAt: source,
                                   options: [.withoutChanges],
                                   error: &coordError) { coordURL in
                do {
                    try? fm.removeItem(at: dest)  // remove any stale leftover
                    try fm.copyItem(at: coordURL, to: dest)
                } catch {
                    caught = error
                }
            }
            if let coordError { throw coordError }
            if let caught { throw caught }
        }.value
        return (dest, true)
    }

    enum ICloudDownloadError: Error, LocalizedError {
        case timedOut
        var errorDescription: String? {
            switch self {
            case .timedOut:
                return "Connect to Wi-Fi or open Files to finish downloading the takeout zip, then try again — the iCloud download didn't complete in 30 minutes."
            }
        }
    }
}

/// Mutable state shared between the parser thread and the consumer pipeline.
/// `OSAllocatedUnfairLock` is used because Swift 6 forbids `NSLock` in async
/// contexts. The lock window is tiny (no I/O inside) so contention is fine.
private nonisolated final class ImportState: Sendable {
    private let store: HKHealthStore
    private let report: @MainActor @Sendable (HealthKitImporter.ProgressUpdate) -> Void

    private struct Counters {
        var saved = 0
        var errors = 0
        var cancelled = false
    }
    private let counters = OSAllocatedUnfairLock<Counters>(initialState: Counters())

    var isCancelled: Bool { counters.withLock { $0.cancelled } }

    init(store: HKHealthStore,
         report: @escaping @MainActor @Sendable (HealthKitImporter.ProgressUpdate) -> Void) {
        self.store = store
        self.report = report
    }

    func markCancelled() {
        counters.withLock { $0.cancelled = true }
    }

    /// Invoked synchronously on the parser thread for each batch. Bridges to
    /// the async HK save and blocks until completion. Returns failure to abort
    /// parsing on cancellation.
    func consume(batch: [HKSample], totalParsed: Int) -> Result<Void, Error> {
        if isCancelled {
            return .failure(CancellationError())
        }
        let semaphore = DispatchSemaphore(value: 0)
        let storeRef = store
        let reportRef = report
        let stateRef = self
        Task.detached(priority: .userInitiated) {
            await stateRef.saveBatch(batch, totalParsed: totalParsed, store: storeRef, report: reportRef)
            semaphore.signal()
        }
        semaphore.wait()
        return isCancelled ? .failure(CancellationError()) : .success(())
    }

    /// Save one parser batch. Mutable state stays in method-local vars to avoid
    /// the Swift 6 "captured var in concurrently-executing code" warning.
    private func saveBatch(_ batch: [HKSample],
                           totalParsed: Int,
                           store: HKHealthStore,
                           report: @MainActor @Sendable (HealthKitImporter.ProgressUpdate) -> Void) async {
        let buckets = Dictionary(grouping: batch, by: { ObjectIdentifier($0.sampleType) })
        var savedInBatch = 0
        var errorsInBatch = 0
        var lastError: String?
        for (_, bucket) in buckets {
            if Task.isCancelled || isCancelled {
                markCancelled()
                break
            }
            do {
                try await store.save(bucket)
                savedInBatch += bucket.count
            } catch {
                errorsInBatch += bucket.count
                lastError = error.localizedDescription
            }
        }
        let addSaved = savedInBatch
        let addErrors = errorsInBatch
        let (snapshotSaved, snapshotErrors) = counters.withLock { state -> (Int, Int) in
            state.saved += addSaved
            state.errors += addErrors
            return (state.saved, state.errors)
        }
        let finalLastError = lastError
        await MainActor.run {
            report(HealthKitImporter.ProgressUpdate(
                parsed: totalParsed,
                saved: snapshotSaved,
                errors: snapshotErrors,
                errorMessage: finalLastError
            ))
        }
    }
}
