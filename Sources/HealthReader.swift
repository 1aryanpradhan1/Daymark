import Foundation
#if os(iOS) || DAYMARK_CHECK_HEALTH
import HealthKit
#endif

enum HealthReadError: LocalizedError {
    case unavailable, noData
    var errorDescription: String? {
        switch self {
        case .unavailable: "HealthKit is available in Daymark on iPhone."
        case .noData: "No readable samples yet. Check Daymark’s permissions in Apple Health, or try again after your watch syncs."
        }
    }
}

#if os(iOS) || DAYMARK_CHECK_HEALTH
final class HealthReader: Sendable {
    private let store = HKHealthStore()
    private let calendar = Calendar.current
    private var sleepType: HKCategoryType { HKCategoryType(.sleepAnalysis) }
    private var workoutType: HKWorkoutType { HKObjectType.workoutType() }
    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    private func configuration(_ metric: Metric) -> (HKQuantityType, HKUnit, HKStatisticsOptions)? {
        let rate = HKUnit.count().unitDivided(by: .minute())
        switch metric {
        case .steps: return (HKQuantityType(.stepCount), .count(), .cumulativeSum)
        case .distance: return (HKQuantityType(.distanceWalkingRunning), .meterUnit(with: .kilo), .cumulativeSum)
        case .energy: return (HKQuantityType(.activeEnergyBurned), .kilocalorie(), .cumulativeSum)
        case .restingEnergy: return (HKQuantityType(.basalEnergyBurned), .kilocalorie(), .cumulativeSum)
        case .exercise: return (HKQuantityType(.appleExerciseTime), .minute(), .cumulativeSum)
        case .floors: return (HKQuantityType(.flightsClimbed), .count(), .cumulativeSum)
        case .restingHeart: return (HKQuantityType(.restingHeartRate), rate, .discreteAverage)
        case .heart: return (HKQuantityType(.heartRate), rate, .discreteAverage)
        case .hrv: return (HKQuantityType(.heartRateVariabilitySDNN), .secondUnit(with: .milli), .discreteAverage)
        case .breathing: return (HKQuantityType(.respiratoryRate), rate, .discreteAverage)
        case .oxygen: return (HKQuantityType(.oxygenSaturation), .percent(), .discreteAverage)
        case .fitness: return (HKQuantityType(.vo2Max), .literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute())), .discreteAverage)
        case .speed: return (HKQuantityType(.walkingSpeed), .meterUnit(with: .kilo).unitDivided(by: .hour()), .discreteAverage)
        case .stand: return (HKQuantityType(.appleStandTime), .minute(), .cumulativeSum)
        case .moveTime: return (HKQuantityType(.appleMoveTime), .minute(), .cumulativeSum)
        case .daylight: return (HKQuantityType(.timeInDaylight), .minute(), .cumulativeSum)
        case .walkPulse: return (HKQuantityType(.walkingHeartRateAverage), rate, .discreteAverage)
        case .heartRecovery: return (HKQuantityType(.heartRateRecoveryOneMinute), rate, .discreteAverage)
        case .wristTemp: return (HKQuantityType(.appleSleepingWristTemperature), .degreeCelsius(), .discreteAverage)
        case .stepLength: return (HKQuantityType(.walkingStepLength), .meter(), .discreteAverage)
        case .asymmetry: return (HKQuantityType(.walkingAsymmetryPercentage), .percent(), .discreteAverage)
        case .doubleSupport: return (HKQuantityType(.walkingDoubleSupportPercentage), .percent(), .discreteAverage)
        case .steadiness: return (HKQuantityType(.appleWalkingSteadiness), .percent(), .discreteAverage)
        case .walkTest: return (HKQuantityType(.sixMinuteWalkTestDistance), .meter(), .discreteAverage)
        case .runningSpeed: return (HKQuantityType(.runningSpeed), .meterUnit(with: .kilo).unitDivided(by: .hour()), .discreteAverage)
        case .runningPower: return (HKQuantityType(.runningPower), .watt(), .discreteAverage)
        case .runningStride: return (HKQuantityType(.runningStrideLength), .meter(), .discreteAverage)
        case .groundContact: return (HKQuantityType(.runningGroundContactTime), .secondUnit(with: .milli), .discreteAverage)
        case .verticalOscillation: return (HKQuantityType(.runningVerticalOscillation), .meterUnit(with: .centi), .discreteAverage)
        case .cycleDistance: return (HKQuantityType(.distanceCycling), .meterUnit(with: .kilo), .cumulativeSum)
        case .cycleSpeed: return (HKQuantityType(.cyclingSpeed), .meterUnit(with: .kilo).unitDivided(by: .hour()), .discreteAverage)
        case .cyclePower: return (HKQuantityType(.cyclingPower), .watt(), .discreteAverage)
        case .cycleCadence: return (HKQuantityType(.cyclingCadence), rate, .discreteAverage)
        case .swimDistance: return (HKQuantityType(.distanceSwimming), .meterUnit(with: .kilo), .cumulativeSum)
        case .swimStrokes: return (HKQuantityType(.swimmingStrokeCount), .count(), .cumulativeSum)
        case .effort: return (HKQuantityType(.physicalEffort), .kilocalorie().unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .hour())), .discreteAverage)
        case .water: return (HKQuantityType(.dietaryWater), .literUnit(with: .milli), .cumulativeSum)
        case .weight: return (HKQuantityType(.bodyMass), .gramUnit(with: .kilo), .discreteAverage)
        case .sleep, .totalEnergy, .awakeTime, .remTime, .deepTime, .coreTime, .workoutTime: return nil
        }
    }

    func authorize() async throws {
        guard available else { throw HealthReadError.unavailable }
        let quantities = Metric.allCases.compactMap { configuration($0)?.0 as HKObjectType? }
        try await store.requestAuthorization(toShare: [], read: Set(quantities + [sleepType, workoutType]))
    }

    private func quantities(_ metric: Metric, start: Date, end: Date, hourly: Bool = false) async throws -> [(Date, Double)] {
        guard let (type, unit, option) = configuration(metric), start < end else { return [] }
        let interval = hourly ? DateComponents(hour: 1) : DateComponents(day: 1)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: predicate,
                                                    options: option, anchorDate: start, intervalComponents: interval)
            query.initialResultsHandler = { _, result, error in
                if let error { continuation.resume(throwing: error); return }
                var values: [(Date, Double)] = []
                result?.enumerateStatistics(from: start, to: end.addingTimeInterval(-0.001)) { statistics, _ in
                    let quantity = option == .cumulativeSum ? statistics.sumQuantity() : statistics.averageQuantity()
                    if let quantity {
                        let value = quantity.doubleValue(for: unit) * ([.oxygen, .asymmetry, .doubleSupport, .steadiness].contains(metric) ? 100 : 1)
                        if value.isFinite { values.append((statistics.startDate, value)) }
                    }
                }
                continuation.resume(returning: values)
            }
            store.execute(query)
        }
    }

    private func samples<T: HKSample>(for type: HKSampleType, start: Date, end: Date) async throws -> [T] {
        try await withCheckedThrowingContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: samples as? [T] ?? []) }
            }
            store.execute(query)
        }
    }

    func history(now: Date = .now, lookbackDays: Int = 365) async throws -> [Day] {
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: 1 - max(1, lookbackDays), to: today),
              let overnightStart = calendar.date(byAdding: .hour, value: -6, to: start) else { return [] }
        async let sleepResult: [HKCategorySample]? = try? samples(for: sleepType, start: overnightStart, end: now)
        async let workoutResult: [HKWorkout]? = try? samples(for: workoutType, start: start, end: now)
        let byMetric = await withTaskGroup(of: (Metric, [(Date, Double)]).self) { group in
            for metric in Metric.allCases where configuration(metric) != nil {
                group.addTask { (metric, (try? await self.quantities(metric, start: start, end: now)) ?? []) }
            }
            var result: [Metric: [(Date, Double)]] = [:]
            for await (metric, values) in group { result[metric] = values }
            return result
        }
        var result: [Date: Day] = [:]
        for (metric, values) in byMetric {
            for (date, value) in values { result[date, default: Day(date: date)].values[metric] = value }
        }
        let segments = (await sleepResult ?? []).compactMap { sample -> SleepSegment? in
            let stage: SleepStage
            switch HKCategoryValueSleepAnalysis(rawValue: sample.value) {
            case .awake: stage = .awake
            case .asleepREM: stage = .rem
            case .asleepCore: stage = .core
            case .asleepDeep: stage = .deep
            case .asleepUnspecified: stage = .unspecified
            default: return nil
            }
            return .init(start: sample.startDate, end: sample.endDate, stage: stage)
        }
        Analysis.addSleep(segments, into: &result, from: start, through: now, calendar: calendar)
        for workout in (await workoutResult ?? []).sorted(by: { $0.startDate < $1.startDate }) {
            let date = calendar.startOfDay(for: workout.startDate)
            guard date >= start, date <= today else { continue }
            let (title, distanceType) = workoutDetails(workout.workoutActivityType)
            let distance = distanceType.flatMap { workout.statistics(for: HKQuantityType($0))?.sumQuantity()?.doubleValue(for: .meterUnit(with: .kilo)) }
            result[date, default: Day(date: date)].workouts.append(
                Workout(id: workout.uuid, title: title, start: workout.startDate, minutes: workout.duration / 60,
                        distance: distance, walking: workout.workoutActivityType == .walking)
            )
        }
        guard !result.isEmpty else { throw HealthReadError.noData }
        return result.values.sorted { $0.date < $1.date }
    }

    #if os(iOS)
    func observeChanges(_ update: @escaping @Sendable () async -> Void) {
        let types: [HKSampleType] = [HKQuantityType(.stepCount), HKQuantityType(.activeEnergyBurned), sleepType, workoutType]
        for type in types {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, completion, error in
                guard error == nil else { completion(); return }
                Task {
                    await update()
                    completion()
                }
            }
            store.execute(query)
            store.enableBackgroundDelivery(for: type, frequency: .hourly) { _, _ in }
        }
    }
    #endif

    func hours(day: Date) async throws -> [Hour] {
        let start = calendar.startOfDay(for: day)
        guard let next = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        let end = min(next, .now)
        let values = await withTaskGroup(of: (Metric, [(Date, Double)]).self) { group in
            for metric in Hour.detailMetrics {
                group.addTask { (metric, (try? await self.quantities(metric, start: start, end: end, hourly: true)) ?? []) }
            }
            var result: [Date: [Metric: Double]] = [:]
            for await (metric, readings) in group {
                for (date, value) in readings { result[date, default: [:]][metric] = value }
            }
            return result
        }
        return values.keys.sorted().compactMap { date in
            values[date].map { Hour(date: date, steps: $0[.steps] ?? 0, metrics: $0) }
        }
    }

    func walkingIntervals(day: Date) async throws -> [WalkingInterval] {
        let start = calendar.startOfDay(for: day)
        guard let next = calendar.date(byAdding: .day, value: 1, to: start),
              let (type, unit, _) = configuration(.speed) else { return [] }
        let end = min(next, .now)
        guard start < end else { return [] }
        let walking: [HKQuantitySample] = try await samples(for: type, start: start, end: end)
        return Analysis.walkingIntervals(walking.map {
            WalkingSample(start: $0.startDate, end: $0.endDate, speed: $0.quantity.doubleValue(for: unit))
        }, within: DateInterval(start: start, end: end))
    }

    private func workoutDetails(_ type: HKWorkoutActivityType) -> (String, HKQuantityTypeIdentifier?) {
        switch type {
        case .walking: return ("Walking workout", .distanceWalkingRunning)
        case .running: return ("Running", .distanceWalkingRunning)
        case .hiking: return ("Hiking", .distanceWalkingRunning)
        case .cycling: return ("Cycling", .distanceCycling)
        case .swimming: return ("Swimming", .distanceSwimming)
        case .traditionalStrengthTraining, .functionalStrengthTraining: return ("Strength training", nil)
        case .highIntensityIntervalTraining: return ("Interval training", nil)
        case .yoga: return ("Yoga", nil)
        case .pilates: return ("Pilates", nil)
        case .rowing: return ("Rowing", nil)
        case .elliptical: return ("Elliptical", nil)
        case .stairClimbing: return ("Stair climbing", nil)
        case .dance: return ("Dance", nil)
        default: return ("Workout", nil)
        }
    }
}
#else
final class HealthReader: Sendable {
    var available: Bool { false }
    func authorize() async throws { throw HealthReadError.unavailable }
    func history() async throws -> [Day] { throw HealthReadError.unavailable }
    func hours(day: Date) async throws -> [Hour] { throw HealthReadError.unavailable }
    func walkingIntervals(day: Date) async throws -> [WalkingInterval] { throw HealthReadError.unavailable }
}
#endif
