import Foundation
import HealthKit

enum HealthExportParserError: Error, LocalizedError {
    case cannotOpenStream

    var errorDescription: String? {
        switch self {
        case .cannotOpenStream:
            return "Could not open export.xml for reading."
        }
    }
}

/// SAX-style streaming parser for Apple Health `export.xml`. Built for very large
/// files (the source file is ~900 MB and ~4M records). Runs synchronously on a
/// background `DispatchQueue` thread — never on a Swift Concurrency cooperative
/// pool thread, because the batch flush blocks on a semaphore.
///
/// The parser emits HKSample objects in fixed-size batches via `onBatch`, which
/// is expected to do the actual `HKHealthStore.save()` work. Backpressure is
/// implicit: each batch flush blocks the parser until the consumer signals via
/// `BatchSink.consumed(...)`.
nonisolated final class HealthExportParser: NSObject, XMLParserDelegate, @unchecked Sendable {
    static let batchSize = 5_000

    private let sink: BatchSink
    private let dateFormatter: DateFormatter
    private var batch: [HKSample] = []
    private var totalParsed: Int = 0
    private weak var parserRef: XMLParser?
    private var pendingError: Error?

    init(sink: BatchSink) {
        self.sink = sink
        self.batch.reserveCapacity(Self.batchSize)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        self.dateFormatter = f
        super.init()
    }

    /// Parse the XML at `url` synchronously. Streams from disk via `InputStream`
    /// so the full file is never resident in memory.
    func parse(url: URL) throws {
        guard let stream = InputStream(url: url) else {
            throw HealthExportParserError.cannotOpenStream
        }
        let parser = XMLParser(stream: stream)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        self.parserRef = parser
        let ok = parser.parse()
        // Always flush the tail batch — even on parse failure, anything we already
        // accumulated should be written before bubbling the error.
        flush(force: true)
        if let pendingError {
            throw pendingError
        }
        if !ok, let err = parser.parserError {
            throw err
        }
    }

    // MARK: - XMLParserDelegate

    func parser(_ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "Record":
            if let sample = buildRecord(attrs: attributeDict) {
                batch.append(sample)
                totalParsed += 1
                if batch.count >= Self.batchSize {
                    flush(force: false)
                }
            }
        case "Workout":
            if let workout = buildWorkout(attrs: attributeDict) {
                batch.append(workout)
                totalParsed += 1
                if batch.count >= Self.batchSize {
                    flush(force: false)
                }
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        // Recorded via parser.parserError + propagated in parse().
    }

    // MARK: - Builders

    private func buildRecord(attrs: [String: String]) -> HKSample? {
        guard let typeStr = attrs["type"],
              let startStr = attrs["startDate"],
              let endStr = attrs["endDate"] else { return nil }
        guard let startDate = dateFormatter.date(from: startStr),
              let endDate = dateFormatter.date(from: endStr) else { return nil }
        let safeEnd = max(endDate, startDate)

        if let quantityType = HealthTypeRegistry.quantityType(forIdentifier: typeStr) {
            // Skip types we cannot write (e.g. system-only quantity types). The
            // authorization request would have rejected them anyway, but we also
            // never want to build samples that would fail at save time.
            guard HealthTypeRegistry.writableSampleTypes.contains(quantityType) else {
                return nil
            }
            guard let valueStr = attrs["value"],
                  let value = Double(valueStr),
                  let unitStr = attrs["unit"], !unitStr.isEmpty else {
                return nil
            }
            let unit = HKUnit(from: unitStr)
            guard quantityType.is(compatibleWith: unit) else {
                return nil
            }
            let quantity = HKQuantity(unit: unit, doubleValue: value)
            return HKQuantitySample(type: quantityType,
                                    quantity: quantity,
                                    start: startDate,
                                    end: safeEnd)
        }

        if let categoryType = HealthTypeRegistry.categoryType(forIdentifier: typeStr) {
            guard HealthTypeRegistry.writableSampleTypes.contains(categoryType) else {
                return nil
            }
            guard let valueStr = attrs["value"],
                  let intValue = HealthTypeRegistry.sleepAnalysisValue(from: valueStr) else {
                return nil
            }
            // Category samples must have end > start.
            let endAdjusted = safeEnd > startDate ? safeEnd : startDate.addingTimeInterval(1)
            return HKCategorySample(type: categoryType,
                                    value: intValue,
                                    start: startDate,
                                    end: endAdjusted)
        }

        return nil
    }

    private func buildWorkout(attrs: [String: String]) -> HKWorkout? {
        guard let activityStr = attrs["workoutActivityType"],
              let startStr = attrs["startDate"],
              let endStr = attrs["endDate"] else { return nil }
        guard let startDate = dateFormatter.date(from: startStr),
              let endDate = dateFormatter.date(from: endStr) else { return nil }
        let activityType = HealthTypeRegistry.workoutActivityType(from: activityStr)

        var totalEnergy: HKQuantity?
        if let s = attrs["totalEnergyBurned"], let v = Double(s),
           let u = attrs["totalEnergyBurnedUnit"], !u.isEmpty {
            totalEnergy = HKQuantity(unit: HKUnit(from: u), doubleValue: v)
        }
        var totalDistance: HKQuantity?
        if let s = attrs["totalDistance"], let v = Double(s),
           let u = attrs["totalDistanceUnit"], !u.isEmpty {
            totalDistance = HKQuantity(unit: HKUnit(from: u), doubleValue: v)
        }
        let safeEnd = max(endDate, startDate)
        return HKWorkout(activityType: activityType,
                         start: startDate,
                         end: safeEnd,
                         duration: 0,
                         totalEnergyBurned: totalEnergy,
                         totalDistance: totalDistance,
                         metadata: nil)
    }

    // MARK: - Flushing

    private func flush(force: Bool) {
        if batch.isEmpty { return }
        if !force && batch.count < Self.batchSize { return }
        let toSend = batch
        batch.removeAll(keepingCapacity: true)
        do {
            try sink.deliver(batch: toSend, totalParsed: totalParsed)
        } catch {
            pendingError = error
            parserRef?.abortParsing()
        }
    }
}

/// Bridges the synchronous parser thread to the async HealthKit save pipeline.
/// Each `deliver(batch:totalParsed:)` blocks the parser thread on a semaphore
/// until the consumer reports the batch as written (or surfaces an error). This
/// gives us natural backpressure with zero buffer growth.
nonisolated final class BatchSink: @unchecked Sendable {
    /// Closure that consumes a batch and returns when the save is complete.
    /// Throw to abort parsing.
    typealias Consumer = (_ batch: [HKSample], _ totalParsed: Int) -> Result<Void, Error>

    private let consumer: Consumer

    init(consumer: @escaping Consumer) {
        self.consumer = consumer
    }

    func deliver(batch: [HKSample], totalParsed: Int) throws {
        switch consumer(batch, totalParsed) {
        case .success:
            return
        case .failure(let error):
            throw error
        }
    }
}
