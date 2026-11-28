import Foundation

struct ScoreGoals {
    let steps: Int
    let sleep: Int
    let energy: Int
    let exercise: Int
}

struct WellnessScore: Identifiable {
    struct Component: Identifiable {
        let title: String
        let detail: String
        let points: Double?
        let weight: Double
        var children: [Component] = []
        var id: String { title }
    }

    let title: String
    let icon: String
    let explanation: String
    let components: [Component]
    var required: Set<String> = []
    var id: String { title }
    var points: Int? {
        let available = components.filter { $0.points != nil }
        let weight = available.reduce(0) { $0 + $1.weight }
        guard weight > 0, required.isSubset(of: Set(available.map(\.title))) else { return nil }
        return Int((available.reduce(0) { $0 + ($1.points ?? 0) * $1.weight } / weight).rounded())
    }
    var coverage: String { "\(components.filter { $0.points != nil }.count) of \(components.count) inputs recorded" }
}

enum WellnessScores {
    static func forDay(_ day: Day, history: [Day], goals: ScoreGoals, productivity: WellnessScore? = nil, hours: [Hour] = [], calendar: Calendar = .current) -> [WellnessScore] {
        let sleep = sleepScore(day, history: history, goal: goals.sleep, calendar: calendar)
        func extras(_ inputs: [(Metric, Double, BaselineStyle)]) -> [WellnessScore.Component] {
            inputs.map { metric, weight, style in
                baselineComparison(metric, day: day, history: history, calendar: calendar, weight: weight, style: style)
            }
        }
        let calories = WellnessScore(title: "Calories & active burn", icon: "flame.fill", explanation: "Active calories against your goal and total recorded calories compared with your recent median.", components: [
            target(.energy, day: day, goal: goals.energy, weight: 55),
            baselineComparison(.totalEnergy, day: day, history: history, calendar: calendar, weight: 45, style: .progress)
        ])
        let training = WellnessScore(title: "Exercise and workouts", icon: "figure.run", explanation: "Exercise goal, recorded workout time, and cycling or swimming distance when available.", components: [
            target(.exercise, day: day, goal: goals.exercise, weight: 100)
        ] + extras([(.workoutTime, 20, .progress), (.cycleDistance, 8, .progress), (.swimDistance, 8, .progress)]))
        let intensity = objectiveIntensity(day: day, hours: hours)
        let move = WellnessScore(title: "Daily movement", icon: "figure.walk.motion", explanation: "Step goal with distance, standing time, move time, and flights compared with your history.", components: [
            target(.steps, day: day, goal: goals.steps, weight: 55),
            baselineComparison(.distance, day: day, history: history, calendar: calendar, weight: 25, style: .progress)
        ] + extras([(.stand, 10, .progress), (.moveTime, 10, .progress), (.floors, 8, .progress)]))
        let recovery = WellnessScore(title: "Recovery signals", icon: "heart.text.clipboard", explanation: "Resting pulse, HRV, post-exercise heart rate recovery and walking heart rate relative to your own medians.", components: [
            baselineComparison(.restingHeart, day: day, history: history, calendar: calendar, weight: 50, style: .lowerResting),
            baselineComparison(.hrv, day: day, history: history, calendar: calendar, weight: 50, style: .higherHRV)
        ] + extras([(.heartRecovery, 20, .progress), (.walkPulse, 15, .absoluteConsistency(6))]))
        let vitals = WellnessScore(title: "Vitals consistency", icon: "waveform.path.ecg", explanation: "How close daily breathing, oxygen, pulse and sleeping wrist temperature are to your own medians.", components: [
            baselineComparison(.breathing, day: day, history: history, calendar: calendar, weight: 50, style: .breathingConsistency),
            baselineComparison(.oxygen, day: day, history: history, calendar: calendar, weight: 50, style: .oxygenConsistency)
        ] + extras([(.heart, 15, .absoluteConsistency(6)), (.wristTemp, 20, .absoluteConsistency(50))]))
        let fitness = WellnessScore(title: "Cardio fitness", icon: "figure.mixed.cardio",
            explanation: "How your recorded VO₂ max compares with your recent personal median. Equal to or above your median earns 100.",
            components: [baselineComparison(.fitness, day: day, history: history, calendar: calendar, weight: 100, style: .progress)])
        let sport = WellnessScore(title: "Sport consistency", icon: "figure.run", explanation: "How running, cycling and swimming metrics compare with your own recent sessions.",
            components: extras([(.runningSpeed, 15, .relativeConsistency), (.runningPower, 15, .relativeConsistency),
                (.runningStride, 10, .relativeConsistency), (.groundContact, 10, .relativeConsistency),
                (.verticalOscillation, 8, .relativeConsistency), (.cycleSpeed, 10, .relativeConsistency),
                (.cyclePower, 10, .relativeConsistency), (.cycleCadence, 10, .relativeConsistency),
                (.swimStrokes, 8, .relativeConsistency)]))
        let habits = WellnessScore(title: "Routine consistency", icon: "sun.horizon", explanation: "Daylight, logged water, energy and body mass relative to your own recorded routine. Stable readings do not indicate a healthy range.",
            components: extras([(.daylight, 25, .relativeConsistency), (.water, 25, .relativeConsistency), (.weight, 18, .absoluteConsistency(6)),
                                (.restingEnergy, 15, .relativeConsistency), (.totalEnergy, 17, .relativeConsistency)]))
        let sleepRecovery = combine("Sleep & recovery", icon: "moon.stars",
            explanation: "Sleep is the main input. Recovery and vital signs contribute meaningfully when recorded.",
            parts: [(sleep, 60), (recovery, 28), (vitals, 12)], required: [sleep.title])
        let exercise = combine("Exercise", icon: "figure.run",
            explanation: "Total and active calories, exercise intensity, exercise time, and daily movement.",
            parts: [(calories, 35), (intensity, 30), (training, 20), (move, 8), (fitness, 4), (sport, 3)], required: [training.title])
        let categoryWeight = 95.0 / 3.0
        var overallParts: [(WellnessScore, Double)] = [(sleepRecovery, categoryWeight), (exercise, categoryWeight)]
        if let productivity { overallParts.append((productivity, categoryWeight)) }
        overallParts.append((habits, 5))
        let overall = combine("Daily overall", icon: "sun.max",
            explanation: "Equal weight across sleep and recovery, exercise, and productivity, with routine consistency when available.",
            parts: overallParts, required: [sleepRecovery.title, exercise.title])
        return [overall, sleepRecovery, exercise]
    }

    static func productivity(_ activity: FocusDayActivity, anki: AnkiDaySummary?) -> WellnessScore {
        let hasActivity = activity.classified >= 15 * 60
        let study = (activity.categories[.coursework] ?? 0) + (activity.categories[.research] ?? 0)
        let otherWork = activity.categories[.work] ?? 0
        let workShare = hasActivity ? (study + otherWork * 0.5) / activity.classified : nil
        let distractionShare = hasActivity ? activity.scoredDistraction / activity.classified : nil
        let distractionRate = hasActivity ? activity.distractionsPerHour : nil
        let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0))
        let focus = WellnessScore.Component(
            title: "Focus share",
            detail: workShare.map { "\($0.formatted(percent)) weighted focus share · target 65%" } ?? "Needs 15 classified minutes",
            points: workShare.flatMap { clamp($0 / 0.65 * 100) }, weight: 50)
        let distractionFreq = WellnessScore.Component(
            title: "Distraction frequency",
            detail: distractionRate.map { String(format: "%.1f distractions/hr · 0 at 6/hr (10:30 PM & wake+30m exempt)", $0) } ?? "Needs 15 classified minutes",
            points: distractionRate.flatMap { clamp((1 - $0 / 6.0) * 100) }, weight: 15)
        let distractionTime = WellnessScore.Component(
            title: "Distraction share",
            detail: distractionShare.map { "\($0.formatted(percent)) of classified time · 0 at 35% (10:30 PM & wake+30m exempt)" } ?? "Needs 15 classified minutes",
            points: distractionShare.flatMap { clamp((1 - $0 / 0.35) * 100) }, weight: 10)
        let reviews: WellnessScore.Component
        if let anki {
            let newCount = anki.newCards ?? 0
            let dueDone = max(0, anki.uniqueCards - newCount)
            let totalDueCount = anki.totalDue ?? anki.due.map { dueDone + $0 }
            let duePoints: Double
            let dueDetail: String
            if let totalDueCount, totalDueCount > 0 {
                duePoints = clamp(Double(dueDone) / Double(totalDueCount) * 100) ?? 0
                dueDetail = "\(dueDone.formatted()) of \(totalDueCount.formatted()) due cards"
            } else if totalDueCount == 0 {
                duePoints = 100
                dueDetail = "All due cards complete (0 due)"
            } else {
                let goal = anki.goal.flatMap { $0 > 0 ? $0 : nil } ?? 100
                duePoints = clamp(Double(anki.uniqueCards) / Double(goal) * 100) ?? 0
                dueDetail = "\(anki.uniqueCards.formatted()) of \(goal.formatted()) cards"
            }
            let newPoints = clamp(Double(newCount) / 100.0 * 100) ?? 0
            let combinedAnki = 0.80 * duePoints + 0.20 * newPoints
            let dueChild = WellnessScore.Component(title: "Due cards share", detail: dueDetail, points: duePoints, weight: 80)
            let newChild = WellnessScore.Component(title: "New cards unlocked", detail: "\(newCount.formatted()) of 100 new cards", points: newPoints, weight: 20)
            reviews = WellnessScore.Component(
                title: "Anki cards studied",
                detail: "\(dueDetail) (80%) · \(newCount.formatted())/100 new (20%)",
                points: combinedAnki, weight: 25, children: [dueChild, newChild])
        } else {
            reviews = WellnessScore.Component(
                title: "Anki cards studied",
                detail: "No Anki snapshot for this date",
                points: nil, weight: 25)
        }
        return WellnessScore(title: "Productivity", icon: "scope",
            explanation: "Uses classified screen activity (exempting distractions after 10:30 PM and 30 min after waking), distraction frequency, and Anki due-share + new cards.",
            components: [focus, distractionFreq, distractionTime, reviews])
    }

    private static func combine(_ title: String, icon: String, explanation: String,
                                parts: [(WellnessScore, Double)], required: Set<String>) -> WellnessScore {
        let components = parts.map { part, weight in
            WellnessScore.Component(title: part.title, detail: part.points.map { "\($0) / 100 · \(part.coverage)" } ?? "Unavailable for this date",
                                    points: part.points.map(Double.init), weight: weight, children: part.components)
        }
        return WellnessScore(title: title, icon: icon, explanation: explanation, components: components, required: required)
    }

    private enum BaselineStyle {
        case progress, lowerResting, higherHRV, breathingConsistency, oxygenConsistency, relativeConsistency
        case absoluteConsistency(Double)
    }

    private static func target(_ metric: Metric, day: Day, goal: Int, weight: Double) -> WellnessScore.Component {
        let value = day[metric]
        let current = value.map { metric.format($0) } ?? "No measurement"
        let unit = metric == .sleep ? "" : " \(metric.unit)"
        return .init(title: metric.title, detail: "\(current) / \(metric.format(Double(goal)))\(unit)",
                     points: value.flatMap { goal > 0 ? clamp($0 / Double(goal) * 100) : nil }, weight: weight)
    }

    private static func baselineComparison(_ metric: Metric, day: Day, history: [Day], calendar: Calendar,
                                           weight: Double, style: BaselineStyle) -> WellnessScore.Component {
        guard let value = day[metric], value.isFinite else {
            return .init(title: metric.title, detail: "No measurement", points: nil, weight: weight)
        }
        let sparse: Set<Metric> = [.fitness, .walkTest, .steadiness, .heartRecovery, .runningSpeed, .runningPower, .runningStride,
            .groundContact, .verticalOscillation, .cycleSpeed, .cyclePower, .cycleCadence, .swimStrokes, .swimDistance, .cycleDistance]
        let preferred = Analysis.baseline(days: history, before: day.date, metric: metric, calendar: calendar)
        let alternate = sparse.contains(metric) ? Analysis.baseline(days: history, before: day.date, metric: metric, calendar: calendar, lookback: 90, minimum: 3) : nil
        guard let base = preferred ?? alternate else {
            return .init(title: metric.title, detail: "Needs more recorded history", points: nil, weight: weight)
        }
        let median = base.median
        let points: Double
        switch style {
        case .progress: points = median > 0 ? 100 * value / median : .nan
        case .lowerResting: points = 100 - max(0, value - median) * 8
        case .higherHRV: points = median > 0 ? 100 - max(0, 1 - value / median) * 200 : .nan
        case .breathingConsistency: points = 100 - abs(value - median) * 18
        case .oxygenConsistency: points = 100 - abs(value - median) * 25
        case .relativeConsistency: points = median > 0 ? 100 - 100 * abs(value - median) / median : .nan
        case .absoluteConsistency(let rate): points = 100 - abs(value - median) * rate
        }
        return .init(title: metric.title, detail: "\(metric.format(value)) vs usual \(metric.format(median)) \(metric.unit) · \(base.count) days",
                     points: clamp(points), weight: weight)
    }

    private static func objectiveIntensity(day: Day, hours: [Hour]) -> WellnessScore {
        // Objective intensity benchmarks for a 25-year-old male (est. HRmax = 195 bpm).
        let hrComponent: WellnessScore.Component
        let hrHours = hours.compactMap { hour -> (hr: Double, minutes: Double)? in
            guard let hr = hour[.heart], hr.isFinite else { return nil }
            let ex = hour[.exercise] ?? 0
            return (hr, ex)
        }
        if !hrHours.isEmpty {
            let peakHR = hrHours.map(\.hr).max() ?? 0
            let weightedMinutes = hrHours.reduce(0.0) { total, item in
                let mins = item.minutes > 0 ? item.minutes : (item.hr >= 120 ? 10 : 0)
                let zoneMultiplier: Double = switch item.hr {
                case 170...: 2.2
                case 150..<170: 1.6
                case 135..<150: 1.0
                case 120..<135: 0.5
                default: 0.0
                }
                return total + mins * zoneMultiplier
            }
            // 20 zone-weighted minutes = 100 pts (e.g., 10 min @ 150 bpm = 16 weighted min = 80 pts; 5 min @ 130 bpm = 2.5 weighted min = 13 pts).
            let zonePoints = clamp(weightedMinutes / 20.0 * 100) ?? 0
            let peakPoints = clamp((peakHR - 110.0) / (175.0 - 110.0) * 100) ?? 0
            let combined = 0.75 * zonePoints + 0.25 * peakPoints
            hrComponent = .init(
                title: "Heart rate zones",
                detail: "Peak \(Int(peakHR.rounded())) bpm · \(weightedMinutes.formatted(.number.precision(.fractionLength(1)))) zone-weighted min (target 20)",
                points: clamp(combined), weight: 45)
        } else {
            hrComponent = .init(title: "Heart rate zones", detail: "Needs hourly heart rate data", points: nil, weight: 45)
        }

        let effortComponent: WellnessScore.Component
        if let effort = day[.effort], effort.isFinite {
            // 1.5 MET = 0 pts (sedentary), 8.0+ MET = 100 pts (vigorous training).
            effortComponent = .init(
                title: "Physical effort",
                detail: "\(effort.formatted(.number.precision(.fractionLength(1)))) MET · target 8.0 MET",
                points: clamp((effort - 1.5) / 6.5 * 100), weight: 30)
        } else {
            effortComponent = .init(title: "Physical effort", detail: "No measurement", points: nil, weight: 30)
        }

        let burnRateComponent: WellnessScore.Component
        if let kcal = day[.energy], let exMin = day[.exercise], exMin >= 5 {
            let rate = kcal / exMin
            // 2 kcal/min = 0 pts, 12+ kcal/min = 100 pts (vigorous output for a 25 y/o man).
            burnRateComponent = .init(
                title: "Active burn rate",
                detail: "\(rate.formatted(.number.precision(.fractionLength(1)))) kcal/min · target 12.0 kcal/min",
                points: clamp((rate - 2.0) / 10.0 * 100), weight: 25)
        } else {
            burnRateComponent = .init(title: "Active burn rate", detail: "Needs at least 5 exercise minutes", points: nil, weight: 25)
        }

        return WellnessScore(
            title: "Exercise intensity",
            icon: "bolt.heart",
            explanation: "Objective intensity benchmarks for a 25-year-old male (195 bpm est. max HR): HR zone-weighted minutes, MET effort, and active kcal/min.",
            components: [hrComponent, effortComponent, burnRateComponent])
    }

    private static func sleepScore(_ day: Day, history: [Day], goal: Int, calendar: Calendar) -> WellnessScore {
        let duration = target(.sleep, day: day, goal: goal, weight: 65)
        let first = calendar.date(byAdding: .day, value: -28, to: day.date) ?? day.date
        let priorTimes = history.filter { $0.date >= first && $0.date < day.date }
            .compactMap { bedtime($0, calendar: calendar) }.sorted()
        let timing: WellnessScore.Component
        if priorTimes.count >= 7, let current = bedtime(day, calendar: calendar) {
            let mid = priorTimes.count / 2
            let median = priorTimes.count.isMultiple(of: 2) ? (priorTimes[mid - 1] + priorTimes[mid]) / 2 : priorTimes[mid]
            let gap = abs(current - median)
            let minutes = min(gap, 1440 - gap)
            timing = .init(title: "Bedtime consistency", detail: "\(Metric.duration(minutes)) from usual bedtime · \(priorTimes.count) nights",
                           points: clamp(100 - minutes / 1.8), weight: 12)
        } else {
            timing = .init(title: "Bedtime consistency", detail: "Needs a recorded bedtime and seven prior nights", points: nil, weight: 12)
        }
        let asleep = day.sleep.filter { $0.stage.sleeping }
        let recordedAwake = day.sleep.filter { $0.stage == .awake }.reduce(0) { $0 + $1.minutes }
        let stageMinutes = asleep.reduce(0) { $0 + $1.minutes }
        let continuity: WellnessScore.Component
        if recordedAwake > 0, stageMinutes > 0 {
            continuity = .init(title: "Recorded sleep continuity", detail: "\(Metric.duration(recordedAwake)) recorded awake in the sleep window",
                               points: clamp(100 * stageMinutes / (stageMinutes + recordedAwake)), weight: 15)
        } else {
            continuity = .init(title: "Recorded sleep continuity", detail: "Needs a recorded awake segment and asleep time", points: nil, weight: 15)
        }
        let patterns: [(Metric, Double, BaselineStyle)] = [(.remTime, 6, .relativeConsistency),
            (.deepTime, 6, .relativeConsistency), (.coreTime, 4, .relativeConsistency), (.wristTemp, 6, .absoluteConsistency(32))]
        let recordedPatterns = patterns.map { metric, weight, style in
            baselineComparison(metric, day: day, history: history, calendar: calendar, weight: weight, style: style)
        }
        return WellnessScore(title: "Sleep", icon: "moon.stars", explanation: "Time asleep, bedtime, continuity and how your recorded stages and wrist temperature compare with your baseline.", components: [duration, timing, continuity] + recordedPatterns)
    }

    private static func bedtime(_ day: Day, calendar: Calendar) -> Double? {
        guard let first = day.sleep.first(where: { $0.stage.sleeping }) else { return nil }
        let components = calendar.dateComponents([.hour, .minute], from: first.start)
        guard let hour = components.hour, let minute = components.minute else { return nil }
        return Double((hour * 60 + minute + 360) % 1440)
    }

    private static func clamp(_ value: Double) -> Double? {
        value.isFinite ? min(100, max(0, value)) : nil
    }
}
