import Foundation
import HealthKit

/// User-facing category of HealthKit data that import and wipe screens let the
/// user toggle on or off. Each category maps to one or more HKSampleType
/// values; the union of the enabled categories' sample types is what gets
/// written / authorised / deleted.
nonisolated enum HealthDataCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case steps
    case heartRate
    case heartRateVariability
    case activeEnergy
    case basalEnergy
    case distance
    case floors
    case oxygenSaturation
    case respiratoryRate
    case sleep
    case workouts
    case bodyWeight

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .steps:                return "Steps"
        case .heartRate:            return "Heart rate"
        case .heartRateVariability: return "Heart rate variability"
        case .activeEnergy:         return "Active energy"
        // Apple Health displays `.basalEnergyBurned` as "Resting Energy" —
        // matching their terminology so users find it in Health → Browse →
        // Activity → Resting Energy.
        case .basalEnergy:          return "Resting energy"
        case .distance:             return "Distance"
        case .floors:               return "Floors climbed"
        case .oxygenSaturation:     return "Blood oxygen (SpO₂)"
        case .respiratoryRate:      return "Respiratory rate"
        case .sleep:                return "Sleep"
        case .workouts:             return "Workouts"
        case .bodyWeight:           return "Body weight"
        }
    }

    var systemImage: String {
        switch self {
        case .steps:                return "shoeprints.fill"
        case .heartRate:            return "heart.fill"
        case .heartRateVariability: return "waveform.path.ecg"
        case .activeEnergy:         return "flame.fill"
        case .basalEnergy:          return "moon.zzz.fill"
        case .distance:             return "figure.walk"
        case .floors:               return "stairs"
        case .oxygenSaturation:     return "lungs.fill"
        case .respiratoryRate:      return "wind"
        case .sleep:                return "bed.double.fill"
        case .workouts:             return "figure.run"
        case .bodyWeight:           return "scalemass.fill"
        }
    }

    /// Convenience tint colour for the category badge.
    var tint: TintRGB {
        switch self {
        case .steps:                return TintRGB(0.95, 0.62, 0.08)  // amber
        case .heartRate:            return TintRGB(0.95, 0.30, 0.45)  // pink-red
        case .heartRateVariability: return TintRGB(0.65, 0.20, 0.80)  // violet
        case .activeEnergy:         return TintRGB(0.96, 0.40, 0.10)  // orange
        case .basalEnergy:          return TintRGB(0.40, 0.30, 0.90)  // indigo
        case .distance:             return TintRGB(0.20, 0.55, 0.95)  // blue
        case .floors:               return TintRGB(0.55, 0.40, 0.30)  // brown
        case .oxygenSaturation:     return TintRGB(0.20, 0.75, 0.85)  // cyan
        case .respiratoryRate:      return TintRGB(0.30, 0.65, 0.55)  // teal
        case .sleep:                return TintRGB(0.30, 0.45, 0.85)  // night blue
        case .workouts:             return TintRGB(0.20, 0.70, 0.40)  // green
        case .bodyWeight:           return TintRGB(0.55, 0.55, 0.60)  // gray
        }
    }

    /// All HK sample types this category corresponds to. Heart rate has two
    /// variants we treat as "heart rate" for the user; sleep is the canonical
    /// category type; workouts is the workoutType singleton.
    var hkSampleTypes: [HKSampleType] {
        switch self {
        case .steps:
            return Self.quantity(.stepCount)
        case .heartRate:
            return Self.quantity(.heartRate)
        case .heartRateVariability:
            return Self.quantity(.heartRateVariabilitySDNN)
        case .activeEnergy:
            return Self.quantity(.activeEnergyBurned)
        case .basalEnergy:
            return Self.quantity(.basalEnergyBurned)
        case .distance:
            return Self.quantity(.distanceWalkingRunning)
        case .floors:
            return Self.quantity(.flightsClimbed)
        case .oxygenSaturation:
            return Self.quantity(.oxygenSaturation)
        case .respiratoryRate:
            return Self.quantity(.respiratoryRate)
        case .sleep:
            return [HKCategoryType.categoryType(forIdentifier: .sleepAnalysis)].compactMap { $0 }
        case .workouts:
            return [HKObjectType.workoutType()]
        case .bodyWeight:
            return Self.quantity(.bodyMass)
        }
    }

    private static func quantity(_ id: HKQuantityTypeIdentifier) -> [HKSampleType] {
        guard let t = HKQuantityType.quantityType(forIdentifier: id) else { return [] }
        return [t]
    }

    /// Default = everything enabled. Used when the user hasn't customised the set.
    static var allEnabled: Set<HealthDataCategory> {
        Set(allCases)
    }
}

/// Lightweight RGB triple so the SwiftUI badge can convert to `Color` at the
/// view layer without bringing SwiftUI into the model file.
nonisolated struct TintRGB: Sendable, Hashable {
    let r: Double
    let g: Double
    let b: Double
    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r; self.g = g; self.b = b
    }
}
