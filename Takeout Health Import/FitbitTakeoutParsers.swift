import Foundation
import HealthKit
import ZIPFoundation

// MARK: - Generic per-minute CSV iterator

nonisolated extension FitbitTakeoutSource {
    /// Iterate a Fitbit Google-format CSV (`timestamp,value[,extra…]`) and
    /// hand each parsed `(Date, Double)` pair to `buildSample`. Caller decides
    /// the HK type, unit, and start/end semantics.
    ///
    /// `valueColumn` is the zero-based field index of the numeric value column.
    /// All Fitbit Google Takeout files we read here put the value at index 1
    /// (timestamp at index 0), so callers pass `1`. Any trailing columns
    /// (confidence, coverage, LF/HF, …) are ignored.
    func parsePerMinuteCSV(entry: Entry,
                           archive: Archive,
                           valueColumn: Int,
                           buildSample: (Date, Double) -> HKSample?) throws {
        let text = try extractText(entry: entry, archive: archive)
        var isFirst = true
        // `components(separatedBy: .newlines)` is unicode-correct — handles LF,
        // CR, CRLF, NEL uniformly. Single-character `split(whereSeparator:)`
        // would silently fail on CRLF: Swift Characters are grapheme clusters
        // and "\r\n" collapses into ONE Character, equal to neither "\n" nor
        // "\r" alone — the whole file would be treated as one line.
        for rawLine in text.components(separatedBy: .newlines) where !rawLine.isEmpty {
            if isFirst { isFirst = false; continue }            // Skip header
            let fields = rawLine.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count > valueColumn else { continue }
            let tsStr = String(fields[0])
            let valStr = String(fields[valueColumn])
            guard let ts = parseISO(tsStr), let value = Double(valStr) else { continue }
            guard isInDateRange(ts) else { continue }
            if let sample = buildSample(ts, value) {
                emit(sample)
            }
        }
    }
}

// MARK: - Sample builders for per-minute and daily CSVs

nonisolated extension FitbitTakeoutSource {
    private func makeQuantitySample(typeId: HKQuantityTypeIdentifier,
                                    unit: HKUnit,
                                    value: Double,
                                    start: Date,
                                    end: Date) -> HKQuantitySample? {
        guard let type = HKQuantityType.quantityType(forIdentifier: typeId) else { return nil }
        guard enabledHKTypes.contains(type) else { return nil }
        guard type.is(compatibleWith: unit) else { return nil }
        let safeEnd = max(end, start)
        return HKQuantitySample(type: type,
                                quantity: HKQuantity(unit: unit, doubleValue: value),
                                start: start, end: safeEnd)
    }

    private static let perMinuteSpan: TimeInterval = 60
    private static let perDaySpan: TimeInterval = 86_400

    // Per-minute CSVs: sample covers the minute starting at `ts`.
    func makeStepsSample(ts: Date, value: Double) -> HKSample? {
        makeQuantitySample(typeId: .stepCount, unit: .count(), value: value,
                          start: ts, end: ts + Self.perMinuteSpan)
    }
    func makeDistanceSample(ts: Date, value: Double) -> HKSample? {
        // Fitbit Google export: distance in meters per minute.
        makeQuantitySample(typeId: .distanceWalkingRunning,
                          unit: .meter(), value: value,
                          start: ts, end: ts + Self.perMinuteSpan)
    }
    func makeFloorsSample(ts: Date, value: Double) -> HKSample? {
        makeQuantitySample(typeId: .flightsClimbed, unit: .count(), value: value,
                          start: ts, end: ts + Self.perMinuteSpan)
    }
    func makeOxygenSample(ts: Date, value: Double) -> HKSample? {
        // CSV value is "percentage 0-100"; HK percent unit takes 0.0-1.0.
        makeQuantitySample(typeId: .oxygenSaturation, unit: .percent(),
                          value: value / 100.0,
                          start: ts, end: ts)
    }

    // Daily aggregate CSVs: sample covers the whole day.
    func makeDailyOxygenSample(ts: Date, value: Double) -> HKSample? {
        makeQuantitySample(typeId: .oxygenSaturation, unit: .percent(),
                          value: value / 100.0,
                          start: ts, end: ts + Self.perDaySpan)
    }
    func makeRespiratoryRateSample(ts: Date, value: Double) -> HKSample? {
        let unit = HKUnit.count().unitDivided(by: .minute())
        return makeQuantitySample(typeId: .respiratoryRate, unit: unit, value: value,
                                 start: ts, end: ts + Self.perDaySpan)
    }
    func makeHRVSample(ts: Date, value: Double) -> HKSample? {
        makeQuantitySample(typeId: .heartRateVariabilitySDNN,
                          unit: .secondUnit(with: .milli),
                          value: value,
                          start: ts, end: ts + Self.perDaySpan)
    }
    func makeWeightSample(ts: Date, value: Double) -> HKSample? {
        // weight.csv value is in grams; HK uses gramUnit prefix for kilograms.
        makeQuantitySample(typeId: .bodyMass,
                          unit: .gramUnit(with: .kilo),
                          value: value / 1000.0,
                          start: ts, end: ts)
    }
}

// MARK: - Heart rate with downsampling

nonisolated extension FitbitTakeoutSource {
    func parseHeartRateCSV(entry: Entry, archive: Archive) throws {
        let text = try extractText(entry: entry, archive: archive)
        let minGap = options.downsampleHeartRateSeconds
        guard let type = HKQuantityType.quantityType(forIdentifier: .heartRate),
              enabledHKTypes.contains(type) else { return }
        let unit = HKUnit.count().unitDivided(by: .minute())

        var isFirst = true
        // `components(separatedBy: .newlines)` is unicode-correct — handles LF,
        // CR, CRLF, NEL uniformly. Single-character `split(whereSeparator:)`
        // would silently fail on CRLF: Swift Characters are grapheme clusters
        // and "\r\n" collapses into ONE Character, equal to neither "\n" nor
        // "\r" alone — the whole file would be treated as one line.
        for rawLine in text.components(separatedBy: .newlines) where !rawLine.isEmpty {
            if isFirst { isFirst = false; continue }
            let fields = rawLine.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 2 else { continue }
            guard let ts = parseISO(String(fields[0])),
                  let bpm = Double(fields[1]) else { continue }
            guard isInDateRange(ts) else { continue }
            // Downsample: drop rows that arrive within `minGap` of the previous
            // emitted sample. Native cadence is ~5s; default gap is 15s.
            if let prev = lastHeartRateEmittedAt, ts.timeIntervalSince(prev) < minGap {
                continue
            }
            lastHeartRateEmittedAt = ts
            let sample = HKQuantitySample(type: type,
                                         quantity: HKQuantity(unit: unit, doubleValue: bpm),
                                         start: ts, end: ts)
            emit(sample)
        }
    }
}

// MARK: - Calories with BMR-based active/basal split

nonisolated extension FitbitTakeoutSource {
    func parseCaloriesCSV(entry: Entry, archive: Archive) throws {
        let text = try extractText(entry: entry, archive: archive)
        guard let active = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
              let basal = HKQuantityType.quantityType(forIdentifier: .basalEnergyBurned) else {
            return
        }
        let activeEnabled = enabledHKTypes.contains(active)
        let basalEnabled = enabledHKTypes.contains(basal)
        guard activeEnabled || basalEnabled else { return }
        let kcal = HKUnit.kilocalorie()
        let bmrFloor = bmrKcalPerMinute  // 0 when split disabled

        var isFirst = true
        // `components(separatedBy: .newlines)` is unicode-correct — handles LF,
        // CR, CRLF, NEL uniformly. Single-character `split(whereSeparator:)`
        // would silently fail on CRLF: Swift Characters are grapheme clusters
        // and "\r\n" collapses into ONE Character, equal to neither "\n" nor
        // "\r" alone — the whole file would be treated as one line.
        for rawLine in text.components(separatedBy: .newlines) where !rawLine.isEmpty {
            if isFirst { isFirst = false; continue }
            let fields = rawLine.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 2 else { continue }
            guard let ts = parseISO(String(fields[0])),
                  let total = Double(fields[1]) else { continue }
            guard isInDateRange(ts) else { continue }
            let end = ts + 60

            if bmrFloor <= 0 {
                // Split disabled — emit raw total as ActiveEnergyBurned (matches
                // the legacy XML pipeline behaviour for backward compatibility).
                guard activeEnabled else { continue }
                let s = HKQuantitySample(type: active,
                                         quantity: HKQuantity(unit: kcal, doubleValue: total),
                                         start: ts, end: end)
                emit(s)
                continue
            }

            let basalKcal = min(bmrFloor, total)
            let activeKcal = max(0, total - bmrFloor)

            if basalEnabled, basalKcal > 0 {
                emit(HKQuantitySample(type: basal,
                                      quantity: HKQuantity(unit: kcal, doubleValue: basalKcal),
                                      start: ts, end: end))
            }
            if activeEnabled, activeKcal > 0 {
                emit(HKQuantitySample(type: active,
                                      quantity: HKQuantity(unit: kcal, doubleValue: activeKcal),
                                      start: ts, end: end))
            }
        }
    }
}

// MARK: - Sleep JSON

nonisolated extension FitbitTakeoutSource {
    /// Top-level shape of `sleep-YYYY-MM-DD.json` — an array of sleep sessions.
    private struct SleepSession: Decodable {
        let startTime: String
        let endTime: String
        let levels: Levels?

        struct Levels: Decodable {
            let data: [Segment]?
            struct Segment: Decodable {
                let dateTime: String
                let level: String
                let seconds: Int
            }
        }
    }

    func parseSleepJSON(entry: Entry, archive: Archive) throws {
        let text = try extractText(entry: entry, archive: archive)
        guard let bytes = text.data(using: .utf8) else { return }
        let sessions = try JSONDecoder().decode([SleepSession].self, from: bytes)
        guard let type = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis),
              enabledHKTypes.contains(type) else { return }

        for session in sessions {
            guard let segments = session.levels?.data else { continue }
            for seg in segments {
                guard let start = sleepLocalFormatter.date(from: seg.dateTime) else { continue }
                guard isInDateRange(start) else { continue }
                let end = start.addingTimeInterval(TimeInterval(seg.seconds))
                guard let stageValue = mapSleepLevel(seg.level) else { continue }
                let sample = HKCategorySample(type: type,
                                             value: stageValue,
                                             start: start,
                                             end: max(end, start.addingTimeInterval(1)))
                emit(sample)
            }
        }
    }

    /// Fitbit "classic" sleep uses asleep/restless/awake. "Stages" mode uses
    /// deep/light/rem/wake. Both vocabularies are mapped to the canonical
    /// `HKCategoryValueSleepAnalysis` cases.
    private func mapSleepLevel(_ raw: String) -> Int? {
        switch raw {
        case "asleep":   return HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue
        case "restless":
            // Fitbit "restless" = asleep but moving. Mapping to .awake would
            // overstate wake time in sleep efficiency stats; .asleepCore is
            // the closest canonical HK stage.
            return HKCategoryValueSleepAnalysis.asleepCore.rawValue
        case "awake":    return HKCategoryValueSleepAnalysis.awake.rawValue
        case "wake":     return HKCategoryValueSleepAnalysis.awake.rawValue
        case "light":    return HKCategoryValueSleepAnalysis.asleepCore.rawValue
        case "deep":     return HKCategoryValueSleepAnalysis.asleepDeep.rawValue
        case "rem":      return HKCategoryValueSleepAnalysis.asleepREM.rawValue
        case "unknown":  return nil
        default:         return nil
        }
    }
}

// MARK: - Exercise JSON

nonisolated extension FitbitTakeoutSource {
    /// Top-level shape of `exercise-N.json` — array of workout sessions.
    private struct ExerciseEntry: Decodable {
        let startTime: String       // "06/01/24 10:17:07" in profile-local TZ
        let duration: Int           // milliseconds
        let activityName: String?
        let calories: Double?
        let distance: Double?
        let distanceUnit: String?   // "Kilometer" | "Mile"
    }

    func parseExerciseJSON(entry: Entry, archive: Archive) throws {
        let text = try extractText(entry: entry, archive: archive)
        guard let bytes = text.data(using: .utf8) else { return }
        let entries = try JSONDecoder().decode([ExerciseEntry].self, from: bytes)
        guard enabledHKTypes.contains(HKObjectType.workoutType()) else {
            return
        }

        for e in entries {
            guard let start = exerciseLocalFormatter.date(from: e.startTime) else { continue }
            guard isInDateRange(start) else { continue }
            let end = start.addingTimeInterval(TimeInterval(e.duration) / 1000.0)

            let activityType = mapWorkoutActivityName(e.activityName ?? "")

            var energy: HKQuantity?
            if let cal = e.calories, cal > 0 {
                energy = HKQuantity(unit: .kilocalorie(), doubleValue: cal)
            }
            var distance: HKQuantity?
            if let dist = e.distance, dist > 0, let unit = parseDistanceUnit(e.distanceUnit) {
                distance = HKQuantity(unit: unit, doubleValue: dist)
            }

            let workout = HKWorkout(activityType: activityType,
                                    start: start,
                                    end: max(end, start.addingTimeInterval(1)),
                                    duration: 0,
                                    totalEnergyBurned: energy,
                                    totalDistance: distance,
                                    metadata: nil)
            emit(workout)
        }
    }

    private func parseDistanceUnit(_ raw: String?) -> HKUnit? {
        switch raw?.lowercased() {
        case "kilometer", "kilometers", "km":
            return HKUnit.meterUnit(with: .kilo)
        case "mile", "miles", "mi":
            return HKUnit.mile()
        case "meter", "meters", "m":
            return HKUnit.meter()
        default:
            return nil
        }
    }

    /// Map Fitbit `activityName` strings to `HKWorkoutActivityType`. The full
    /// Fitbit catalog is large — we cover the common cases and default unknown
    /// activities to `.other`.
    private func mapWorkoutActivityName(_ name: String) -> HKWorkoutActivityType {
        switch name.lowercased() {
        case "walk", "walking":                              return .walking
        case "run", "running", "jog":                        return .running
        case "bike", "biking", "cycle", "cycling", "outdoor bike", "indoor bike":
            return .cycling
        case "hike", "hiking":                               return .hiking
        case "swim", "swimming":                             return .swimming
        case "elliptical":                                   return .elliptical
        case "rowing", "row":                                return .rowing
        case "yoga":                                         return .yoga
        case "pilates":                                      return .pilates
        case "weights", "weight lifting", "strength training":
            return .traditionalStrengthTraining
        case "circuit training":                             return .functionalStrengthTraining
        case "interval workout", "interval training", "hiit":
            return .highIntensityIntervalTraining
        case "kickboxing":                                   return .kickboxing
        case "martial arts":                                 return .martialArts
        case "stair climber", "stairclimbing", "stair climbing":
            return .stairClimbing
        case "spinning":                                     return .cycling
        case "tennis":                                       return .tennis
        case "golf":                                         return .golf
        case "dance", "dancing":                             return .cardioDance
        case "treadmill":                                    return .walking
        case "workout", "aerobic workout":                   return .mixedCardio
        default:                                             return .other
        }
    }
}
