import Foundation

enum Metric: String, CaseIterable, Identifiable, Codable, Sendable {
    case steps, distance, exercise, energy, restingEnergy, totalEnergy, floors, sleep, restingHeart, heart, hrv, breathing, oxygen, fitness, speed
    case stand, moveTime, daylight, walkPulse, heartRecovery, wristTemp
    case stepLength, asymmetry, doubleSupport, steadiness, walkTest, runningSpeed
    case runningPower, runningStride, groundContact, verticalOscillation, cycleDistance, cycleSpeed
    case cyclePower, cycleCadence, swimDistance, swimStrokes, effort, water
    case weight, awakeTime, remTime, deepTime, coreTime, workoutTime
    var id: Self { self }
    var title: String {
        switch self {
        case .steps: "Steps"; case .distance: "Walk + run distance"; case .exercise: "Exercise"
        case .energy: "Active calories"; case .restingEnergy: "Resting calories"; case .totalEnergy: "Recorded calories"; case .floors: "Flights climbed"; case .sleep: "Time asleep"
        case .restingHeart: "Resting heart rate"; case .heart: "Average heart rate"; case .hrv: "Heart rate variability"
        case .breathing: "Respiratory rate"; case .oxygen: "Blood oxygen"; case .fitness: "Cardio fitness"; case .speed: "Walking speed"
        case .stand: "Standing time"
        case .moveTime: "Move time"
        case .daylight: "Time in daylight"
        case .walkPulse: "Walking heart rate"
        case .heartRecovery: "1-minute heart rate recovery"
        case .wristTemp: "Sleeping wrist temperature"
        case .stepLength: "Walking step length"
        case .asymmetry: "Walking asymmetry"
        case .doubleSupport: "Walking double support"
        case .steadiness: "Walking steadiness"
        case .walkTest: "Six-minute walk distance"
        case .runningSpeed: "Running speed"
        case .runningPower: "Running power"
        case .runningStride: "Running stride length"
        case .groundContact: "Running ground contact"
        case .verticalOscillation: "Running vertical oscillation"
        case .cycleDistance: "Cycling distance"
        case .cycleSpeed: "Cycling speed"
        case .cyclePower: "Cycling power"
        case .cycleCadence: "Cycling cadence"
        case .swimDistance: "Swimming distance"
        case .swimStrokes: "Swimming strokes"
        case .effort: "Physical effort"
        case .water: "Logged water"
        case .weight: "Body mass"
        case .awakeTime: "Recorded awake time"
        case .remTime: "REM sleep"
        case .deepTime: "Deep sleep"
        case .coreTime: "Core sleep"
        case .workoutTime: "Logged workout time"
        }
    }
    var unit: String {
        switch self {
        case .steps: "steps"; case .distance: "km"; case .exercise, .sleep: "min"; case .energy, .restingEnergy, .totalEnergy: "kcal"; case .floors: "flights"
        case .restingHeart, .heart: "bpm"; case .hrv: "ms"; case .breathing: "brpm"; case .oxygen: "%"; case .fitness: "mL/kg/min"; case .speed: "km/h"
        case .stand: "min"
        case .moveTime: "min"
        case .daylight: "min"
        case .walkPulse: "bpm"
        case .heartRecovery: "bpm"
        case .wristTemp: "°C"
        case .stepLength: "m"
        case .asymmetry: "%"
        case .doubleSupport: "%"
        case .steadiness: "%"
        case .walkTest: "m"
        case .runningSpeed: "km/h"
        case .runningPower: "W"
        case .runningStride: "m"
        case .groundContact: "ms"
        case .verticalOscillation: "cm"
        case .cycleDistance: "km"
        case .cycleSpeed: "km/h"
        case .cyclePower: "W"
        case .cycleCadence: "rpm"
        case .swimDistance: "km"
        case .swimStrokes: "strokes"
        case .effort: "MET"
        case .water: "mL"
        case .weight: "kg"
        case .awakeTime: "min"
        case .remTime: "min"
        case .deepTime: "min"
        case .coreTime: "min"
        case .workoutTime: "min"
        }
    }
    var icon: String {
        switch self {
        case .steps, .speed: "figure.walk"; case .distance: "point.topleft.down.to.point.bottomright.curvepath"
        case .exercise: "figure.run"; case .energy, .restingEnergy, .totalEnergy: "flame"; case .floors: "stairs"; case .sleep: "moon.stars"
        case .restingHeart, .heart: "heart"; case .hrv: "waveform.path.ecg"; case .breathing: "lungs"
        case .oxygen, .water: "drop"; case .fitness: "gauge.with.needle"
        default: "waveform.path"
        }
    }
    func format(_ value: Double?) -> String {
        guard let value else { return "—" }
        if [.sleep, .awakeTime, .remTime, .deepTime, .coreTime].contains(self) { return Self.duration(value) }
        let decimals = [.stepLength, .runningStride, .wristTemp].contains(self) ? 2
            : [.distance, .breathing, .oxygen, .fitness, .speed, .asymmetry, .doubleSupport, .steadiness,
               .runningSpeed, .cycleSpeed, .cycleDistance, .swimDistance, .verticalOscillation, .weight, .effort].contains(self) ? 1 : 0
        return value.formatted(.number.precision(.fractionLength(decimals)))
    }
    static func duration(_ minutes: Double) -> String {
        let rounded = Int(minutes.rounded())
        return rounded >= 60 ? "\(rounded / 60)h \(rounded % 60)m" : "\(rounded)m"
    }
}

enum SleepStage: String, CaseIterable, Codable, Sendable {
    case awake = "Awake", rem = "REM", core = "Core", deep = "Deep", unspecified = "Unstaged"
    var sleeping: Bool { self != .awake }
    var priority: Int {
        switch self { case .awake: 3; case .rem, .core, .deep: 2; case .unspecified: 1 }
    }
}

struct SleepSegment: Identifiable, Equatable, Codable, Sendable {
    let start: Date
    let end: Date
    let stage: SleepStage
    var id: Date { start }
    var minutes: Double { end.timeIntervalSince(start) / 60 }
}

struct Workout: Identifiable, Codable, Sendable {
    let id: UUID
    let title: String
    let start: Date
    let minutes: Double
    let distance: Double?
    let walking: Bool
}

struct Day: Identifiable, Codable, Sendable {
    let date: Date
    var values: [Metric: Double] = [:]
    var sleep: [SleepSegment] = []
    var workouts: [Workout] = []
    var id: Date { date }
    subscript(metric: Metric) -> Double? {
        if metric == .totalEnergy {
            guard let active = values[.energy], let resting = values[.restingEnergy] else { return nil }
            return active + resting
        }
        let stage: SleepStage?
        switch metric {
        case .awakeTime: stage = .awake
        case .remTime: stage = .rem
        case .deepTime: stage = .deep
        case .coreTime: stage = .core
        case .workoutTime: return workouts.isEmpty ? nil : workouts.reduce(0) { $0 + $1.minutes }
        default: stage = nil
        }
        if let stage {
            let segments = sleep.filter { $0.stage == stage }
            return segments.isEmpty ? nil : segments.reduce(0) { $0 + $1.minutes }
        }
        return values[metric]
    }
}

struct Hour: Identifiable, Codable, Sendable {
    let date: Date
    let steps: Double
    var metrics: [Metric: Double]?
    static let detailMetrics: [Metric] = [.steps, .distance, .exercise, .energy, .restingEnergy, .heart, .floors]
    subscript(_ metric: Metric) -> Double? {
        if let metrics { return metrics[metric] }
        return metric == .steps ? steps : nil
    }
    var id: Date { date }
}

struct WalkingSample: Sendable {
    let start: Date
    let end: Date
    let speed: Double
}

struct WalkingInterval: Identifiable, Codable, Sendable {
    let start: Date
    var end: Date
    var speedTotal: Double
    var sampleCount: Int
    var id: Date { start }
    var averageSpeed: Double { speedTotal / Double(sampleCount) }
}

enum Analysis {
    struct TrendPoint: Identifiable {
        let date: Date
        let value: Double
        let segment: Int
        var id: Date { date }
    }

    static func rolling(_ days: [Day], metric: Metric, window: Int, calendar: Calendar = .current) -> [TrendPoint] {
        let samples = days.sorted { $0.date < $1.date }.compactMap { day in day[metric].map { (day.date, $0) } }
        var head = 0
        var segment = 0
        var sum = 0.0
        var result: [TrendPoint] = []
        for (index, item) in samples.enumerated() {
            guard let start = calendar.date(byAdding: .day, value: -(window - 1), to: item.0) else { continue }
            while head < index && samples[head].0 < start { sum -= samples[head].1; head += 1 }
            sum += item.1
            let count = index - head + 1
            guard count >= 2 else { continue }
            if let previous = result.last, (calendar.dateComponents([.day], from: previous.date, to: item.0).day ?? 0) >= window {
                segment += 1
            }
            result.append(TrendPoint(date: item.0, value: sum / Double(count), segment: segment))
        }
        return result
    }

    static func baseline(days: [Day], before date: Date, metric: Metric, calendar: Calendar = .current,
                         lookback: Int = 28, minimum: Int = 7) -> (median: Double, count: Int)? {
        guard let start = calendar.date(byAdding: .day, value: -lookback, to: date) else { return nil }
        let values = days.filter { $0.date >= start && $0.date < date }.compactMap { $0[metric] }.sorted()
        guard values.count >= minimum, !values.isEmpty else { return nil }
        let middle = values.count / 2
        let median = values.count.isMultiple(of: 2) ? (values[middle - 1] + values[middle]) / 2 : values[middle]
        return (median, values.count)
    }

    static func addSleep(_ segments: [SleepSegment], into days: inout [Date: Day], from first: Date, through now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        var byDay: [Date: [SleepSegment]] = [:]
        for segment in segments {
            var day = max(first, calendar.startOfDay(for: segment.start))
            while day <= today,
                  let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day),
                  let next = calendar.date(byAdding: .day, value: 1, to: day) {
                byDay[day, default: []].append(segment)
                if segment.end <= evening { break }
                day = next
            }
        }
        for (day, segments) in byDay {
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day),
                  let begin = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: previous),
                  let finish = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day),
                  begin < min(finish, now) else { continue }
            let stages = sleep(segments, clippedTo: DateInterval(start: begin, end: min(finish, now)))
            guard !stages.isEmpty else { continue }
            days[day, default: Day(date: day)].sleep = stages
            let asleep = stages.filter { $0.stage.sleeping }
            if !asleep.isEmpty { days[day]?.values[.sleep] = asleep.reduce(0) { $0 + $1.minutes } }
        }
    }

    static func walkingIntervals(_ samples: [WalkingSample], within window: DateInterval) -> [WalkingInterval] {
        var result: [WalkingInterval] = []
        for sample in samples.sorted(by: { $0.start < $1.start }) {
            let start = max(sample.start, window.start)
            let end = min(sample.end, window.end)
            guard start <= end, start < window.end, sample.end >= window.start,
                  sample.speed.isFinite, sample.speed > 0 else { continue }
            if var last = result.last, start.timeIntervalSince(last.end) <= 180 {
                last.end = max(last.end, end)
                last.speedTotal += sample.speed
                last.sampleCount += 1
                result[result.count - 1] = last
            } else {
                result.append(.init(start: start, end: end, speedTotal: sample.speed, sampleCount: 1))
            }
        }
        return result
    }

    static func sleep(_ input: [SleepSegment], clippedTo window: DateInterval) -> [SleepSegment] {
        struct Change {
            let stage: SleepStage
            let delta: Int
        }
        var changes: [Date: [Change]] = [:]
        for segment in input {
            let start = max(segment.start, window.start)
            let end = min(segment.end, window.end)
            guard start < end else { continue }
            changes[start, default: []].append(Change(stage: segment.stage, delta: 1))
            changes[end, default: []].append(Change(stage: segment.stage, delta: -1))
        }
        var active: [SleepStage: Int] = [:]
        var result: [SleepSegment] = []
        var previous: Date?
        for boundary in changes.keys.sorted() {
            if let previous, let stage = SleepStage.allCases
                .filter({ active[$0, default: 0] > 0 })
                .max(by: { $0.priority < $1.priority }) {
                if let last = result.last, last.stage == stage, last.end == previous {
                    result[result.count - 1] = SleepSegment(start: last.start, end: boundary, stage: stage)
                } else {
                    result.append(SleepSegment(start: previous, end: boundary, stage: stage))
                }
            }
            for change in changes[boundary, default: []] {
                active[change.stage, default: 0] += change.delta
            }
            previous = boundary
        }
        return result
    }

    static func average(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    static func comparison(days: [Day], ending date: Date, metric: Metric, calendar: Calendar = .current) -> (delta: Double, recentCount: Int, priorCount: Int)? {
        // Compare completed calendar days, even when today's data is already available.
        guard let recentStart = calendar.date(byAdding: .day, value: -7, to: date),
              let priorStart = calendar.date(byAdding: .day, value: -14, to: date) else { return nil }
        let recent = days.filter { $0.date >= recentStart && $0.date < date }.compactMap { $0[metric] }
        let prior = days.filter { $0.date >= priorStart && $0.date < recentStart }.compactMap { $0[metric] }
        guard recent.count >= 4, prior.count >= 4, let a = average(recent), let b = average(prior) else { return nil }
        return (a - b, recent.count, prior.count)
    }

    static func streak(days: [Day], ending date: Date, goal: Double, calendar: Calendar = .current) -> Int {
        let lookup = Dictionary(uniqueKeysWithValues: days.map { ($0.date, $0) })
        var cursor = date
        if calendar.isDateInToday(date), (lookup[date]?[.steps] ?? 0) < goal {
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        var count = 0
        while let steps = lookup[cursor]?[.steps], steps >= goal {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return count
    }

    static func csv(_ days: [Day], calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let header = (["date"] + Metric.allCases.map(\.rawValue) + ["workouts"]).joined(separator: ",")
        let rows = days.map { day in
            ([formatter.string(from: day.date)] + Metric.allCases.map { metric in
                day[metric].map { String($0) } ?? ""
            } + [String(day.workouts.count)]).joined(separator: ",")
        }
        return ([header] + rows).joined(separator: "\n") + "\n"
    }
}

enum Demo {
    static func days(today: Date = .now, calendar: Calendar = .current) -> [Day] {
        (0..<365).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: today)) else { return nil }
            let variation = sin(Double(offset) * 1.67)
            let steps = offset == 0 ? 8432 : 8250 + 2350 * variation - Double(offset % 8) * 220
            let sleepMinutes = offset == 0 ? 447 : 435 + 41 * sin(Double(offset) * 0.84)
            let start = date.addingTimeInterval(-24 * 60 + Double(offset % 5) * 450)
            let stages: [(SleepStage, Double)] = [(.core, 0.14), (.deep, 0.17), (.core, 0.15), (.rem, 0.13), (.core, 0.14), (.deep, 0.05), (.rem, 0.12), (.core, 0.10)]
            var cursor = start
            var segments: [SleepSegment] = []
            for (index, pair) in stages.enumerated() {
                if index == 4 {
                    segments.append(.init(start: cursor, end: cursor.addingTimeInterval(9 * 60), stage: .awake))
                    cursor = cursor.addingTimeInterval(9 * 60)
                }
                let end = cursor.addingTimeInterval(pair.1 * sleepMinutes * 60)
                segments.append(.init(start: cursor, end: end, stage: pair.0))
                cursor = end
            }
            var workouts: [Workout] = []
            if offset % 3 != 2 {
                workouts.append(.init(id: UUID(), title: "Outdoor walk", start: date.addingTimeInterval(9 * 3600 + 18 * 60), minutes: 28, distance: 2.25, walking: true))
            }
            if offset % 4 == 0 {
                workouts.append(.init(id: UUID(), title: "Strength training", start: date.addingTimeInterval(15 * 3600 + 42 * 60), minutes: 36, distance: nil, walking: false))
            }
            return Day(date: date, values: [
                .steps: steps.rounded(), .distance: steps * 0.00073, .exercise: 42 + 13 * variation,
                .energy: 483 + 101 * variation, .restingEnergy: 1550 + 52 * variation, .floors: 9 + 4 * variation, .sleep: sleepMinutes,
                .restingHeart: 58 + 3 * variation, .heart: 75 + 6 * variation, .hrv: 51 + 10 * variation,
                .breathing: 14.4 + variation, .oxygen: 97.4 + variation, .fitness: 43.1 + variation,
                .speed: 4.7 + 0.4 * variation
            ], sleep: segments, workouts: workouts)
        }
    }

    static func hours(day: Day, calendar: Calendar = .current) -> [Hour] {
        let shape: [Double] = [0,0,0,0,0,0,25,185,410,1850,1320,430,720,581,386,837,1011,464,213,0,0,0,0,0]
        let total = shape.reduce(0, +)
        return shape.enumerated().compactMap { index, weight in
            calendar.date(byAdding: .hour, value: index, to: day.date).map {
                Hour(date: $0, steps: (weight / total * (day[.steps] ?? 0)).rounded())
            }
        }
    }
}
