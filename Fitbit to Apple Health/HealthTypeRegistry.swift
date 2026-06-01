import Foundation
import HealthKit

enum HealthTypeRegistry {
    nonisolated static func quantityType(forIdentifier identifier: String) -> HKQuantityType? {
        HKQuantityType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: identifier))
    }

    nonisolated static func categoryType(forIdentifier identifier: String) -> HKCategoryType? {
        HKCategoryType.categoryType(forIdentifier: HKCategoryTypeIdentifier(rawValue: identifier))
    }

    nonisolated static func sleepAnalysisValue(from raw: String) -> Int? {
        switch raw {
        case "HKCategoryValueSleepAnalysisInBed":
            return HKCategoryValueSleepAnalysis.inBed.rawValue
        case "HKCategoryValueSleepAnalysisAsleep",
             "HKCategoryValueSleepAnalysisAsleepUnspecified":
            return HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue
        case "HKCategoryValueSleepAnalysisAsleepCore":
            return HKCategoryValueSleepAnalysis.asleepCore.rawValue
        case "HKCategoryValueSleepAnalysisAsleepDeep":
            return HKCategoryValueSleepAnalysis.asleepDeep.rawValue
        case "HKCategoryValueSleepAnalysisAsleepREM":
            return HKCategoryValueSleepAnalysis.asleepREM.rawValue
        case "HKCategoryValueSleepAnalysisAwake":
            return HKCategoryValueSleepAnalysis.awake.rawValue
        default:
            return Int(raw)
        }
    }

    nonisolated static func workoutActivityType(from raw: String) -> HKWorkoutActivityType {
        let bare = raw.replacingOccurrences(of: "HKWorkoutActivityType", with: "")
        switch bare {
        case "AmericanFootball": return .americanFootball
        case "Archery": return .archery
        case "AustralianFootball": return .australianFootball
        case "Badminton": return .badminton
        case "Barre": return .barre
        case "Baseball": return .baseball
        case "Basketball": return .basketball
        case "Bowling": return .bowling
        case "Boxing": return .boxing
        case "CardioDance", "Dance": return .cardioDance
        case "Climbing": return .climbing
        case "Cooldown": return .cooldown
        case "CoreTraining": return .coreTraining
        case "CrossCountrySkiing": return .crossCountrySkiing
        case "CrossTraining": return .crossTraining
        case "Curling": return .curling
        case "Cycling": return .cycling
        case "DanceInspiredTraining": return .cardioDance
        case "DiscSports": return .discSports
        case "DownhillSkiing": return .downhillSkiing
        case "Elliptical": return .elliptical
        case "EquestrianSports": return .equestrianSports
        case "Fencing": return .fencing
        case "Fishing": return .fishing
        case "FitnessGaming": return .fitnessGaming
        case "FlexibilityTraining": return .preparationAndRecovery
        case "FunctionalStrengthTraining": return .functionalStrengthTraining
        case "Golf": return .golf
        case "Gymnastics": return .gymnastics
        case "HandCycling": return .handCycling
        case "Handball": return .handball
        case "HighIntensityIntervalTraining": return .highIntensityIntervalTraining
        case "Hiking": return .hiking
        case "Hockey": return .hockey
        case "Hunting": return .hunting
        case "JumpRope": return .jumpRope
        case "Kickboxing": return .kickboxing
        case "Lacrosse": return .lacrosse
        case "MartialArts": return .martialArts
        case "MindAndBody": return .mindAndBody
        case "MixedCardio": return .mixedCardio
        case "PaddleSports": return .paddleSports
        case "Pickleball": return .pickleball
        case "Pilates": return .pilates
        case "Play": return .play
        case "PreparationAndRecovery": return .preparationAndRecovery
        case "Racquetball": return .racquetball
        case "Rowing": return .rowing
        case "Rugby": return .rugby
        case "Running": return .running
        case "Sailing": return .sailing
        case "SkatingSports": return .skatingSports
        case "SnowSports": return .snowSports
        case "Snowboarding": return .snowboarding
        case "Soccer": return .soccer
        case "SocialDance": return .socialDance
        case "Softball": return .softball
        case "Squash": return .squash
        case "StairClimbing": return .stairClimbing
        case "Stairs": return .stairs
        case "StepTraining": return .stepTraining
        case "SurfingSports": return .surfingSports
        case "Swimming": return .swimming
        case "SwimBikeRun": return .swimBikeRun
        case "TableTennis": return .tableTennis
        case "TaiChi": return .taiChi
        case "Tennis": return .tennis
        case "TrackAndField": return .trackAndField
        case "TraditionalStrengthTraining": return .traditionalStrengthTraining
        case "Transition": return .transition
        case "UnderwaterDiving": return .underwaterDiving
        case "Volleyball": return .volleyball
        case "Walking": return .walking
        case "WaterFitness": return .waterFitness
        case "WaterPolo": return .waterPolo
        case "WaterSports": return .waterSports
        case "WheelchairRunPace": return .wheelchairRunPace
        case "WheelchairWalkPace": return .wheelchairWalkPace
        case "Wrestling": return .wrestling
        case "Yoga": return .yoga
        default: return .other
        }
    }

    /// Superset of HealthKit sample types we may write. Used to request authorization
    /// once up-front so the user sees a single permission sheet covering everything
    /// the import could produce. Unknown types are silently skipped at parse time.
    nonisolated static var writableSampleTypes: Set<HKSampleType> {
        let quantityIdentifiers: [HKQuantityTypeIdentifier] = [
            .stepCount,
            .heartRate,
            .restingHeartRate,
            .heartRateVariabilitySDNN,
            .activeEnergyBurned,
            .basalEnergyBurned,
            .distanceWalkingRunning,
            .distanceCycling,
            .distanceSwimming,
            .oxygenSaturation,
            .respiratoryRate,
            // appleExerciseTime / appleStandTime are read-only for apps —
            // only the system populates them via Apple Watch activity tracking.
            // Including them in `toShare` makes HealthKit throw at auth time.
            .vo2Max,
            .bodyMass,
            .bodyMassIndex,
            .bodyFatPercentage,
            .leanBodyMass,
            .height,
            .waistCircumference,
            .bloodPressureSystolic,
            .bloodPressureDiastolic,
            .bloodGlucose,
            .bodyTemperature,
            .flightsClimbed,
            .dietaryWater,
            .dietaryEnergyConsumed
        ]
        var types: Set<HKSampleType> = []
        for id in quantityIdentifiers {
            if let t = HKQuantityType.quantityType(forIdentifier: id) {
                types.insert(t)
            }
        }
        if let sleep = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis) {
            types.insert(sleep)
        }
        if let mindful = HKCategoryType.categoryType(forIdentifier: .mindfulSession) {
            types.insert(mindful)
        }
        types.insert(HKObjectType.workoutType())
        return types
    }
}
