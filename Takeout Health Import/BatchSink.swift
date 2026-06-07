import Foundation
import HealthKit

/// Bridges a synchronous parser thread (`FitbitTakeoutSource` runs on a
/// `DispatchQueue.global` worker) to the async HealthKit save pipeline.
///
/// Each `deliver(batch:totalParsed:)` invokes the consumer synchronously; the
/// consumer is expected to perform the `HKHealthStore.save()` and return when
/// done. Throwing aborts parsing. This yields natural backpressure with zero
/// buffer growth — the parser doesn't accumulate samples while the consumer
/// is working.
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
