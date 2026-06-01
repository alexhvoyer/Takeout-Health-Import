import ActivityKit
import Foundation

/// Terminal-state signal for Live Activities. The widget switches its UI
/// (icon, tint, copy) on this enum so users see an explicit "done" /
/// "failed" / "cancelled" card before the activity auto-dismisses, instead
/// of the activity quietly vanishing.
///
/// `running` covers every non-terminal phase — counting through types,
/// waiting on authorization, preparing the file, etc. The widget animates
/// the icon (variable colour) while in this state.
public enum LiveActivityOutcome: String, Codable, Hashable {
    case running
    case completed
    case cancelled
    case failed
}

// MARK: - Shared between the app process and the widget extension
//
// Apple's documented pattern: add this file's target membership to BOTH the
// main app target AND the widget extension target. ActivityKit matches the
// activity attribute type by its simple Swift type name (not module-qualified),
// so dual membership lets the widget render activities started by the app
// without a separate framework target.

/// Live Activity attributes for the long-running zip import flow. The
/// import file name is fixed for the lifetime of the activity (it's part
/// of the static attributes); anything that changes lives in `ContentState`
/// so the widget can re-render on each `update`.
struct ImportActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// Raw records lifted out of the source.
        public var recordsParsed: Int
        /// Records that HealthKit accepted (`saveObjects` returned without
        /// throwing for that batch).
        public var recordsSaved: Int
        /// Errors emitted by individual `saveObjects` calls.
        public var errorsCount: Int
        /// One-line label like "Importing", "Preparing file…", "Done", "Failed".
        public var phaseLabel: String
        /// Terminal-state signal — drives the widget's icon / tint / copy.
        public var outcome: LiveActivityOutcome
        /// True when iOS has paused the work (app backgrounded past the
        /// ~30s grace window). The widget swaps in different copy so users
        /// understand why the counters aren't moving.
        public var isPaused: Bool
        /// Used to render the live elapsed timer.
        public var startedAt: Date

        public init(recordsParsed: Int,
                    recordsSaved: Int,
                    errorsCount: Int,
                    phaseLabel: String,
                    outcome: LiveActivityOutcome,
                    isPaused: Bool,
                    startedAt: Date) {
            self.recordsParsed = recordsParsed
            self.recordsSaved = recordsSaved
            self.errorsCount = errorsCount
            self.phaseLabel = phaseLabel
            self.outcome = outcome
            self.isPaused = isPaused
            self.startedAt = startedAt
        }
    }

    public var fileName: String

    public init(fileName: String) {
        self.fileName = fileName
    }
}

/// Live Activity attributes for the bulk-wipe flow.
struct WipeActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var recordsDeleted: Int
        public var typesProcessed: Int
        public var totalTypes: Int
        /// The HKSampleType label currently being wiped (e.g. "StepCount").
        public var currentTypeLabel: String
        public var phaseLabel: String
        public var outcome: LiveActivityOutcome
        public var isPaused: Bool
        public var startedAt: Date

        public init(recordsDeleted: Int,
                    typesProcessed: Int,
                    totalTypes: Int,
                    currentTypeLabel: String,
                    phaseLabel: String,
                    outcome: LiveActivityOutcome,
                    isPaused: Bool,
                    startedAt: Date) {
            self.recordsDeleted = recordsDeleted
            self.typesProcessed = typesProcessed
            self.totalTypes = totalTypes
            self.currentTypeLabel = currentTypeLabel
            self.phaseLabel = phaseLabel
            self.outcome = outcome
            self.isPaused = isPaused
            self.startedAt = startedAt
        }
    }

    /// Anchor for uniqueness when ActivityKit dedupes — wipe has no natural
    /// "subject" like import's file name.
    public var startedAt: Date

    public init(startedAt: Date) {
        self.startedAt = startedAt
    }
}

/// Live Activity attributes for the stats-count flow.
struct StatsActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// Display name of the category currently being counted, or empty
        /// when finished.
        public var currentCategory: String
        /// Running aggregate of records counted so far.
        public var totalCounted: Int
        public var phaseLabel: String
        public var outcome: LiveActivityOutcome
        public var isPaused: Bool
        public var startedAt: Date

        public init(currentCategory: String,
                    totalCounted: Int,
                    phaseLabel: String,
                    outcome: LiveActivityOutcome,
                    isPaused: Bool,
                    startedAt: Date) {
            self.currentCategory = currentCategory
            self.totalCounted = totalCounted
            self.phaseLabel = phaseLabel
            self.outcome = outcome
            self.isPaused = isPaused
            self.startedAt = startedAt
        }
    }

    public var startedAt: Date

    public init(startedAt: Date) {
        self.startedAt = startedAt
    }
}
