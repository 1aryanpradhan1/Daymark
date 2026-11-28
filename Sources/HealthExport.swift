import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct HealthSnapshot: Codable, Sendable {
    let days: [Day]
    let hours: [Date: [Hour]]
    let walks: [Date: [WalkingInterval]]
}

enum HealthExportError: LocalizedError {
    case unreadable, empty
    var errorDescription: String? {
        switch self {
        case .unreadable: "Choose export.xml from an unzipped Apple Health export."
        case .empty: "This export contains no supported records from the last year."
        }
    }
}

final class HealthExport: NSObject, XMLParserDelegate {
    private struct Record: Hashable {
        let source: String
        let start: Date
        let end: Date
        let value: Double
    }

    private struct Bucket: Hashable {
        let day: Date
        let metric: Metric
    }

    private struct WorkoutKey: Hashable {
        let type: String
        let start: Date
        let end: Date
    }

    private static let metrics: [String: Metric] = [
        "StepCount": .steps, "DistanceWalkingRunning": .distance, "AppleExerciseTime": .exercise,
        "ActiveEnergyBurned": .energy, "BasalEnergyBurned": .restingEnergy, "FlightsClimbed": .floors,
        "RestingHeartRate": .restingHeart, "HeartRate": .heart, "HeartRateVariabilitySDNN": .hrv,
        "RespiratoryRate": .breathing, "OxygenSaturation": .oxygen, "VO2Max": .fitness, "WalkingSpeed": .speed,
        "AppleStandTime": .stand,
        "AppleMoveTime": .moveTime,
        "TimeInDaylight": .daylight,
        "WalkingHeartRateAverage": .walkPulse,
        "HeartRateRecoveryOneMinute": .heartRecovery,
        "AppleSleepingWristTemperature": .wristTemp,
        "WalkingStepLength": .stepLength,
        "WalkingAsymmetryPercentage": .asymmetry,
        "WalkingDoubleSupportPercentage": .doubleSupport,
        "AppleWalkingSteadiness": .steadiness,
        "SixMinuteWalkTestDistance": .walkTest,
        "RunningSpeed": .runningSpeed,
        "RunningPower": .runningPower,
        "RunningStrideLength": .runningStride,
        "RunningGroundContactTime": .groundContact,
        "RunningVerticalOscillation": .verticalOscillation,
        "DistanceCycling": .cycleDistance,
        "CyclingSpeed": .cycleSpeed,
        "CyclingPower": .cyclePower,
        "CyclingCadence": .cycleCadence,
        "DistanceSwimming": .swimDistance,
        "SwimmingStrokeCount": .swimStrokes,
        "PhysicalEffort": .effort,
        "DietaryWater": .water,
        "BodyMass": .weight,
    ]
    private static let cumulative: Set<Metric> = [.steps, .distance, .exercise, .energy, .restingEnergy, .floors, .stand, .moveTime, .daylight, .cycleDistance, .swimDistance, .swimStrokes, .water]
    private static let sleepStages: [String: SleepStage] = [
        "Awake": .awake, "AsleepREM": .rem, "AsleepCore": .core, "AsleepDeep": .deep,
        "AsleepUnspecified": .unspecified, "Asleep": .unspecified
    ]
    private let calendar: Calendar
    private let now: Date
    private let firstDay: Date
    private let overnightStart: Date
    private let formatter = DateFormatter()
    private let quantityPrefix = "HKQuantityTypeIdentifier"
    private var quantities: [Bucket: Set<Record>] = [:]
    private var segments: [SleepSegment] = []
    private var workouts: [WorkoutKey: Workout] = [:]
    private var recognizedRoot = false

    private init(now: Date, calendar: Calendar) {
        self.now = now
        self.calendar = calendar
        let today = calendar.startOfDay(for: now)
        firstDay = calendar.date(byAdding: .day, value: -364, to: today) ?? today
        overnightStart = calendar.date(byAdding: .day, value: -1, to: firstDay) ?? firstDay
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
    }

    static func read(url: URL, now: Date = .now, calendar: Calendar = .current) throws -> HealthSnapshot {
        let input = HealthExport(now: now, calendar: calendar)
        guard url.pathExtension.lowercased() == "xml", let stream = InputStream(url: url) else { throw HealthExportError.unreadable }
        let parser = XMLParser(stream: stream)
        parser.externalEntityResolvingPolicy = .never
        parser.shouldResolveExternalEntities = false
        parser.delegate = input
        guard parser.parse(), input.recognizedRoot else { throw HealthExportError.unreadable }
        let snapshot = input.snapshot()
        guard !snapshot.days.isEmpty else { throw HealthExportError.empty }
        return snapshot
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes a: [String: String]) {
        if elementName == "HealthData" { recognizedRoot = true }
        let type = a["type"] ?? ""
        let metric = type.hasPrefix(quantityPrefix) ? Self.metrics[String(type.dropFirst(quantityPrefix.count))] : nil
        let isSleep = type == "HKCategoryTypeIdentifierSleepAnalysis"
        guard recognizedRoot, elementName == "Workout" || (elementName == "Record" && (metric != nil || isSleep)),
              let startText = a["startDate"], let endText = a["endDate"],
              let start = formatter.date(from: startText), let end = formatter.date(from: endText),
              start <= end, start <= now, end <= now, end >= overnightStart else { return }
        if isSleep {
            let prefix = "HKCategoryValueSleepAnalysis"
            if let raw = a["value"], raw.hasPrefix(prefix), let stage = Self.sleepStages[String(raw.dropFirst(prefix.count))] {
                segments.append(.init(start: start, end: end, stage: stage))
            }
            return
        }

        let day = calendar.startOfDay(for: start)
        guard day >= firstDay else { return }
        if elementName == "Workout" {
            appendWorkout(a, start: start, end: end)
        } else if let metric, let raw = a["value"].flatMap(Double.init), raw.isFinite,
                  let value = convert(raw, unit: a["unit"] ?? "", metric: metric) {
            let device = a["device"] ?? ""
            let source = device.contains("Apple Watch") || device.contains("Watch") ? "Watch: \(a["sourceName"] ?? "")"
                : device.contains("iPhone") ? "iPhone: \(a["sourceName"] ?? "")" : a["sourceName"] ?? ""
            quantities[Bucket(day: day, metric: metric), default: []].insert(.init(source: source, start: start, end: end, value: value))
        }
    }

    private func appendWorkout(_ a: [String: String], start: Date, end: Date) {
        guard let type = a["workoutActivityType"], type.hasPrefix("HKWorkoutActivityType") else { return }
        let name = String(type.dropFirst("HKWorkoutActivityType".count))
        let title = name.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        let key = WorkoutKey(type: type, start: start, end: end)
        guard workouts[key] == nil else { return }
        let duration = a["duration"].flatMap(Double.init).flatMap { convert($0, unit: a["durationUnit"] ?? "", metric: .exercise) }
        let distance = a["totalDistance"].flatMap(Double.init).flatMap { convert($0, unit: a["totalDistanceUnit"] ?? "", metric: .distance) }
        workouts[key] = Workout(id: UUID(), title: title.isEmpty ? "Workout" : title, start: start,
                                minutes: duration ?? end.timeIntervalSince(start) / 60, distance: distance,
                                walking: name == "Walking")
    }

    private func convert(_ value: Double, unit: String, metric: Metric) -> Double? {
        guard value.isFinite else { return nil }
        if metric == .wristTemp {
            if unit == "degC" || unit == "°C" { return value }
            if unit == "degF" || unit == "°F" { return (value - 32) * 5 / 9 }
            return nil
        }
        guard value >= 0 || metric == .heartRecovery else { return nil }
        switch (metric, unit) {
        case (.stand, "min"): return value
        case (.moveTime, "min"): return value
        case (.daylight, "min"): return value
        case (.stepLength, "m"): return value
        case (.walkTest, "m"): return value
        case (.runningPower, "W"): return value
        case (.runningStride, "m"): return value
        case (.groundContact, "ms"): return value
        case (.verticalOscillation, "cm"): return value
        case (.cycleDistance, "km"): return value
        case (.cyclePower, "W"): return value
        case (.swimDistance, "km"): return value
        case (.water, "mL"): return value
        case (.weight, "kg"): return value
        case (.walkPulse, "count/min"), (.walkPulse, "bpm"): return value
        case (.heartRecovery, "count/min"), (.heartRecovery, "bpm"): return value
        case (.cycleCadence, "count/min"), (.cycleCadence, "rpm"): return value
        case (.asymmetry, "%"): return value
        case (.doubleSupport, "%"): return value
        case (.steadiness, "%"): return value
        case (.runningSpeed, "km/hr"), (.runningSpeed, "km/h"): return value
        case (.runningSpeed, "m/s"): return value * 3.6
        case (.cycleDistance, "m"): return value / 1000
        case (.cycleDistance, "mi"): return value * 1.609344
        case (.cycleSpeed, "km/hr"), (.cycleSpeed, "km/h"): return value
        case (.cycleSpeed, "m/s"): return value * 3.6
        case (.swimDistance, "m"): return value / 1000
        case (.swimDistance, "mi"): return value * 1.609344
        case (.swimStrokes, "count"), (.effort, "kcal/hr·kg"), (.effort, "kcal/kg*hr"), (.effort, "kcal/(kg*hr)"), (.effort, "MET"): return value
        case (.water, "L"): return value * 1000
        case (.water, "fl_oz_us"), (.water, "fl oz"): return value * 29.5735296
        case (.weight, "lb"): return value * 0.45359237

        case (.energy, "kcal"), (.restingEnergy, "kcal"), (.steps, "count"), (.floors, "count"),
             (.distance, "km"), (.speed, "km/hr"), (.speed, "km/h"), (.exercise, "min"),
             (.restingHeart, "count/min"), (.heart, "count/min"), (.breathing, "count/min"),
             (.hrv, "ms"), (.fitness, "mL/min·kg"), (.fitness, "ml/kg*min"), (.fitness, "mL/kg/min"),
             (.oxygen, "%"): return value
        case (.energy, "kJ"), (.restingEnergy, "kJ"): return value / 4.184
        case (.exercise, "s"), (.exercise, "sec"): return value / 60
        case (.distance, "mi"): return value * 1.609344
        case (.distance, "m"): return value / 1000
        case (.speed, "m/s"): return value * 3.6
        case (.speed, "mi/hr"), (.speed, "mph"): return value * 1.609344
        default: return nil
        }
    }

    private func sourceRank(_ source: String) -> Int {
        let name = source.lowercased()
        if name.contains("watch") { return 0 }
        if name.contains("iphone") { return 1 }
        return 2
    }

    private func preferredRecords(_ records: Set<Record>) -> [Record] {
        let sources = Dictionary(grouping: records, by: \.source)
        let chosen = sources.keys.min { lhs, rhs in
            let a = sourceRank(lhs), b = sourceRank(rhs)
            if a != b { return a < b }
            let aCount = sources[lhs]?.count ?? 0, bCount = sources[rhs]?.count ?? 0
            if aCount != bCount { return aCount > bCount }
            return lhs < rhs
        }
        return chosen.flatMap { sources[$0] } ?? []
    }

    private func snapshot() -> HealthSnapshot {
        var days: [Date: Day] = [:]
        var hours: [Date: [Hour]] = [:]
        var walks: [Date: [WalkingInterval]] = [:]
        for (bucket, records) in quantities {
            let selected = preferredRecords(records)
            guard !selected.isEmpty else { continue }
            let sum = selected.reduce(0) { $0 + $1.value }
            days[bucket.day, default: Day(date: bucket.day)].values[bucket.metric] = Self.cumulative.contains(bucket.metric) ? sum : sum / Double(selected.count)
            if Hour.detailMetrics.contains(bucket.metric) {
                let hourly = Dictionary(grouping: selected) { sample in
                    calendar.dateInterval(of: .hour, for: sample.start)?.start ?? sample.start
                }
                var existing = Dictionary(uniqueKeysWithValues: (hours[bucket.day] ?? []).map { ($0.date, $0.metrics ?? [:]) })
                for (date, rows) in hourly {
                    let sum = rows.reduce(0.0) { $0 + $1.value }
                    existing[date, default: [:]][bucket.metric] = Self.cumulative.contains(bucket.metric) ? sum : sum / Double(rows.count)
                }
                hours[bucket.day] = existing.map { Hour(date: $0.key, steps: $0.value[.steps] ?? 0, metrics: $0.value) }
                    .sorted { $0.date < $1.date }
            }
            if bucket.metric == .speed, let next = calendar.date(byAdding: .day, value: 1, to: bucket.day) {
                walks[bucket.day] = Analysis.walkingIntervals(selected.map { .init(start: $0.start, end: $0.end, speed: $0.value) },
                                                             within: DateInterval(start: bucket.day, end: next))
            }
        }
        for workout in workouts.values.sorted(by: { $0.start < $1.start }) {
            let day = calendar.startOfDay(for: workout.start)
            days[day, default: Day(date: day)].workouts.append(workout)
        }
        Analysis.addSleep(segments, into: &days, from: firstDay, through: now, calendar: calendar)
        return HealthSnapshot(days: days.values.sorted { $0.date < $1.date }, hours: hours, walks: walks)
    }
}
