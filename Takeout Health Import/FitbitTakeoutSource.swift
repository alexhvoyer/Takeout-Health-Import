import Foundation
import HealthKit
import ZIPFoundation

/// Streaming Fitbit Google Takeout zip → HealthKit pipeline.
///
/// Opens the zip with the in-memory central-directory index that ZIPFoundation
/// builds, then iterates entries one at a time. Each entry is fully extracted
/// into memory, parsed by a type-specific function, and emitted as HKSamples
/// in batches to the existing `BatchSink`.
///
/// Memory profile: peak ≈ one entry (largest is ~250 KB heart-rate CSV)
/// + one batch of 5000 samples (~1-2 MB). Well within iPhone budget.
nonisolated final class FitbitTakeoutSource: @unchecked Sendable {
    static let batchSize = 5_000

    enum SourceError: Error, LocalizedError {
        case cannotOpenArchive
        case profileEntryNotFound
        case profileExtractFailed(Error)
        case profileParseFailed(Error)

        var errorDescription: String? {
            switch self {
            case .cannotOpenArchive:
                return "Cannot open zip archive — the file may be corrupt or unreadable."
            case .profileEntryNotFound:
                return "Profile.csv is not present in the takeout. It's needed for Calories (BMR) and Sleep/Workouts (local time). Turn those categories off, or re-export the takeout with profile data."
            case .profileExtractFailed(let inner):
                return "Profile.csv exists in the archive but couldn't be read (\(inner.localizedDescription)). The file may be partly downloaded from iCloud — open Files, tap the zip, wait for the download, then retry."
            case .profileParseFailed(let inner):
                return "Profile.csv loaded but couldn't be parsed (\(inner.localizedDescription)). Either re-export the takeout, or turn off Calories and Sleep/Workouts to import without it."
            }
        }
    }

    struct Options: Sendable {
        var splitCaloriesByBMR: Bool
        var downsampleHeartRateSeconds: TimeInterval
        /// If non-nil, samples whose timestamp falls outside this closed range
        /// are skipped during parsing. Per-day CSVs whose filename date sits
        /// outside the range are skipped wholesale (much faster than reading
        /// + filtering each row).
        var dateRange: ClosedRange<Date>?
        /// User-selected data categories to import. Samples whose HK type
        /// isn't in any enabled category are skipped — and files that produce
        /// only-disabled types are bypassed at dispatcher level.
        var enabledCategories: Set<HealthDataCategory>

        static let `default` = Options(splitCaloriesByBMR: true,
                                       downsampleHeartRateSeconds: 15,
                                       dateRange: nil,
                                       enabledCategories: HealthDataCategory.allEnabled)
    }

    let url: URL
    let options: Options
    let sink: BatchSink

    /// Mutable streaming state. Accessed only on the parser thread.
    var batch: [HKSample] = []
    var totalParsed: Int = 0
    var pendingError: Error?
    var bmrKcalPerMinute: Double = 0
    /// Timezone resolved from Profile.csv. Used to interpret local-time
    /// strings in sleep / exercise JSONs (which Fitbit exports without offset).
    var profileTimeZone: TimeZone = TimeZone(secondsFromGMT: 0)!
    /// HK sample types the user enabled for this run. Computed once at the
    /// start of `run()` from `options.enabledCategories ∩ writableSampleTypes`.
    /// Parsers consult this before emitting each sample.
    var enabledHKTypes: Set<HKSampleType> = []

    /// State carried between heart-rate rows to enforce the downsample gap.
    var lastHeartRateEmittedAt: Date?

    // Shared date formatters. Created once because allocation is ~1ms each.
    let isoFormatter: ISO8601DateFormatter
    let calorieDateFormatter: DateFormatter
    /// For sleep JSON: "2024-12-07T14:23:30.000" — local time in profile TZ.
    let sleepLocalFormatter: DateFormatter
    /// For exercise JSON: "06/01/24 10:17:07" — US m/d/yy, local time.
    let exerciseLocalFormatter: DateFormatter

    init(url: URL, options: Options = .default, sink: BatchSink) {
        self.url = url
        self.options = options
        self.sink = sink
        self.batch.reserveCapacity(Self.batchSize)

        // CSV timestamps: "2024-05-01T05:55:04Z" (UTC ISO 8601)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        self.isoFormatter = iso

        // Some CSV rows include fractional seconds.
        let cf = DateFormatter()
        cf.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        cf.locale = Locale(identifier: "en_US_POSIX")
        cf.timeZone = TimeZone(secondsFromGMT: 0)
        self.calorieDateFormatter = cf

        // Sleep JSON: "2024-12-07T14:23:30.000" without TZ → profile-local.
        let sf = DateFormatter()
        sf.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
        sf.locale = Locale(identifier: "en_US_POSIX")
        self.sleepLocalFormatter = sf

        // Exercise JSON: "06/01/24 10:17:07" — American m/d/yy, profile-local.
        let ef = DateFormatter()
        ef.dateFormat = "MM/dd/yy HH:mm:ss"
        ef.locale = Locale(identifier: "en_US_POSIX")
        self.exerciseLocalFormatter = ef
    }

    // MARK: - Public driver

    /// Run the full import. Blocking — call from a `DispatchQueue.global()`
    /// thread, never from a Swift Concurrency cooperative-pool thread (the
    /// `BatchSink` flushes block on a semaphore).
    func run() throws {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw SourceError.cannotOpenArchive
        }
        // Profile.csv is only required when the user selected a category
        // that actually needs it: BMR split for calories, or profile-local
        // timezone for sleep / workouts (those JSONs lack offsets).
        let needsBMR  = options.splitCaloriesByBMR
                     && (isCategoryEnabled(.activeEnergy)
                      || isCategoryEnabled(.basalEnergy))
        let needsTZ   = isCategoryEnabled(.sleep)
                     || isCategoryEnabled(.workouts)
        let needsProfile = needsBMR || needsTZ

        do {
            if let profile = try loadProfile(in: archive) {
                profileTimeZone = profile.timeZone
                sleepLocalFormatter.timeZone = profile.timeZone
                exerciseLocalFormatter.timeZone = profile.timeZone
                bmrKcalPerMinute = needsBMR
                    ? profile.basalKcalPerMinute(at: Date())
                    : 0
            } else if needsProfile {
                throw SourceError.profileEntryNotFound
            }
            // else: profile absent and not needed. Defaults stay (0 kcal, UTC).
        } catch let sourceError as SourceError {
            // Re-throw extract/parse errors only when the user actually picked
            // a category that needs the profile. Otherwise let import proceed
            // with sane defaults.
            if needsProfile { throw sourceError }
        }

        let categoryTypes = Set(options.enabledCategories.flatMap(\.hkSampleTypes))
        enabledHKTypes = HealthTypeRegistry.writableSampleTypes.intersection(categoryTypes)

        // Phase 2: dispatch each entry by filename.
        for entry in archive {
            if let err = pendingError { throw err }
            dispatch(entry: entry, archive: archive)
        }
        flush(force: true)
        if let err = pendingError { throw err }
    }

    // MARK: - Dispatcher

    private func dispatch(entry: Entry, archive: Archive) {
        let path = entry.path
        guard path.hasSuffix(".csv") || path.hasSuffix(".json") else { return }
        let name = String(path.split(separator: "/").last ?? Substring(path))

        // Cheap filename-level filter: skip entire per-day file if its date is
        // outside the configured range. Avoids reading + parsing thousands of
        // rows whose timestamps we'd discard anyway.
        if !filenameDateInRange(name) { return }

        do {
            switch name {
            // Per-minute time series in Physical Activity_GoogleData/
            case let n where n.hasPrefix("steps_"):
                guard isCategoryEnabled(.steps) else { return }
                try parsePerMinuteCSV(entry: entry, archive: archive,
                                     valueColumn: 1,
                                     buildSample: makeStepsSample)
            case let n where n.hasPrefix("heart_rate_"):
                guard isCategoryEnabled(.heartRate) else { return }
                try parseHeartRateCSV(entry: entry, archive: archive)
            case let n where n.hasPrefix("distance_"):
                guard isCategoryEnabled(.distance) else { return }
                try parsePerMinuteCSV(entry: entry, archive: archive,
                                     valueColumn: 1,
                                     buildSample: makeDistanceSample)
            case let n where n.hasPrefix("calories_") && !n.contains("zone"):
                // Calories file produces Active and/or Basal samples — skip
                // only if both categories are disabled.
                guard isCategoryEnabled(.activeEnergy)
                   || isCategoryEnabled(.basalEnergy) else { return }
                try parseCaloriesCSV(entry: entry, archive: archive)
            case let n where n.hasPrefix("floors_"):
                guard isCategoryEnabled(.floors) else { return }
                try parsePerMinuteCSV(entry: entry, archive: archive,
                                     valueColumn: 1,
                                     buildSample: makeFloorsSample)
            case let n where n.hasPrefix("oxygen_saturation_"):
                guard isCategoryEnabled(.oxygenSaturation) else { return }
                try parsePerMinuteCSV(entry: entry, archive: archive,
                                     valueColumn: 1,
                                     buildSample: makeOxygenSample)

            // Single-file daily aggregates
            case "daily_oxygen_saturation.csv":
                guard isCategoryEnabled(.oxygenSaturation) else { return }
                try parsePerMinuteCSV(entry: entry, archive: archive,
                                     valueColumn: 1,
                                     buildSample: makeDailyOxygenSample)
            case "daily_respiratory_rate.csv":
                guard isCategoryEnabled(.respiratoryRate) else { return }
                try parsePerMinuteCSV(entry: entry, archive: archive,
                                     valueColumn: 1,
                                     buildSample: makeRespiratoryRateSample)
            case "daily_heart_rate_variability.csv":
                guard isCategoryEnabled(.heartRateVariability) else { return }
                try parsePerMinuteCSV(entry: entry, archive: archive,
                                     valueColumn: 1,
                                     buildSample: makeHRVSample)
            case "weight.csv":
                guard isCategoryEnabled(.bodyWeight) else { return }
                try parsePerMinuteCSV(entry: entry, archive: archive,
                                     valueColumn: 1,
                                     buildSample: makeWeightSample)

            // Global Export Data JSONs
            case let n where n.hasPrefix("sleep-") && n.hasSuffix(".json"):
                guard isCategoryEnabled(.sleep) else { return }
                try parseSleepJSON(entry: entry, archive: archive)
            case let n where n.hasPrefix("exercise-") && n.hasSuffix(".json"):
                guard isCategoryEnabled(.workouts) else { return }
                try parseExerciseJSON(entry: entry, archive: archive)

            default:
                break  // Silently skip unrelated entries (READMEs, friends.csv, etc.)
            }
        } catch {
            // Soft-fail per entry: log error, continue. Hard errors set
            // pendingError which run() picks up on the next iteration.
            pendingError = error
        }
    }

    // MARK: - Date range filtering

    /// Lazily-cached formatter for filename date stems (`YYYY-MM-DD`).
    private static let filenameDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.isLenient = false        // refuse `2025-13-99` and other invalid stems
        return f
    }()

    /// Anchored shape check: exactly 4-2-2 digits separated by hyphens.
    private static func looksLikeDateStem(_ s: String) -> Bool {
        let chars = Array(s)
        guard chars.count == 10 else { return false }
        for (i, c) in chars.enumerated() {
            if i == 4 || i == 7 {
                if c != "-" { return false }
            } else if !c.isASCII || !c.isNumber {
                return false
            }
        }
        return true
    }

    /// Returns false only when filename embeds a date AND that date is outside
    /// the configured `dateRange`. Files without a parseable date (aggregates,
    /// READMEs) are NOT skipped here — those run their own row-level filter.
    private func filenameDateInRange(_ name: String) -> Bool {
        guard let range = options.dateRange else { return true }
        guard let date = filenameDate(name) else { return true }
        // Pad by ±1 day so an edge-of-day sample doesn't get skipped because
        // its file is named for the wrong side of UTC midnight.
        let padded = range.lowerBound.addingTimeInterval(-86_400)
            ... range.upperBound.addingTimeInterval(86_400)
        return padded.contains(date)
    }

    /// Parse a `YYYY-MM-DD` stem out of a filename like `heart_rate_2024-05-01.csv`
    /// or `sleep-2024-12-07.json`. Returns nil if no recognisable date is present.
    private func filenameDate(_ name: String) -> Date? {
        let stem = name.split(separator: ".").first.map(String.init) ?? name
        let tail = String(stem.suffix(10))
        // Shape check first — DateFormatter's tolerance for partial matches has
        // varied across iOS releases; an explicit 4-2-2 ASCII check makes it
        // deterministic regardless of locale or `isLenient`.
        guard Self.looksLikeDateStem(tail) else { return nil }
        return Self.filenameDateFormatter.date(from: tail)
    }

    /// Returns true when `date` falls inside the configured range (or no range
    /// is set). Used as a per-row / per-sample filter inside parsers.
    func isInDateRange(_ date: Date) -> Bool {
        guard let range = options.dateRange else { return true }
        return range.contains(date)
    }

    /// True when the user selected the given category for this run.
    func isCategoryEnabled(_ c: HealthDataCategory) -> Bool {
        options.enabledCategories.contains(c)
    }

    // MARK: - Helpers used by all parsers

    /// Load + parse `Your Profile/Profile.csv`. Returns nil silently if absent
    /// or unparseable — the caller decides whether absence is fatal.
    /// Returns nil only when `Profile.csv` literally isn't present in the
    /// archive. Extract / parse failures are surfaced via `throws` so callers
    /// can distinguish "no profile" from "broken profile" — the user-visible
    /// hint differs in each case.
    private func loadProfile(in archive: Archive) throws -> FitbitProfile? {
        guard let entry = archive.first(where: {
            let path = $0.path
            return path.hasSuffix("/Profile.csv") || path == "Profile.csv"
        }) else { return nil }

        let text: String
        do {
            text = try extractText(entry: entry, archive: archive)
        } catch {
            throw SourceError.profileExtractFailed(error)
        }

        do {
            return try FitbitProfile.parse(csvText: text)
        } catch {
            throw SourceError.profileParseFailed(error)
        }
    }

    /// Fully extract an entry into a UTF-8 String. The largest entries we deal
    /// with are ~250 KB, so in-memory extraction is fine.
    func extractText(entry: Entry, archive: Archive) throws -> String {
        var data = Data()
        data.reserveCapacity(Int(entry.uncompressedSize))
        _ = try archive.extract(entry, bufferSize: 64 * 1024) { chunk in
            data.append(chunk)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Parse "yyyy-MM-ddTHH:mm:ssZ" (ISO with optional fractional seconds).
    func parseISO(_ str: String) -> Date? {
        if let d = isoFormatter.date(from: str) { return d }
        if let d = calorieDateFormatter.date(from: str) { return d }
        return nil
    }

    /// Emit one sample into the rolling batch.
    func emit(_ sample: HKSample) {
        batch.append(sample)
        totalParsed += 1
        if batch.count >= Self.batchSize {
            flush(force: false)
        }
    }

    /// Flush the rolling batch to the sink. Soft-fails on sink error so the
    /// caller can decide whether to abort.
    func flush(force: Bool) {
        if batch.isEmpty { return }
        if !force && batch.count < Self.batchSize { return }
        let toSend = batch
        batch.removeAll(keepingCapacity: true)
        do {
            try sink.deliver(batch: toSend, totalParsed: totalParsed)
        } catch {
            pendingError = error
        }
    }
}
