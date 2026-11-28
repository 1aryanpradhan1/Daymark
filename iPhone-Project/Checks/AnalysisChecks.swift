import Foundation

@main
enum AnalysisChecks {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let spring = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8))!
        let next = calendar.date(byAdding: .day, value: 1, to: spring)!
        precondition(next.timeIntervalSince(spring) == 23 * 3600, "DST fixture")

        let window = DateInterval(start: spring, end: spring.addingTimeInterval(120 * 60))
        func sleepSegment(_ a: Int, _ b: Int, _ stage: SleepStage) -> SleepSegment {
            .init(start: spring.addingTimeInterval(Double(a) * 60),
                  end: spring.addingTimeInterval(Double(b) * 60), stage: stage)
        }
        let inputs = [sleepSegment(-30, 140, .unspecified), sleepSegment(15, 90, .core),
                      sleepSegment(30, 45, .awake), sleepSegment(15, 90, .core)]
        let stages = Analysis.sleep(inputs, clippedTo: window)
        precondition(stages.map(\.stage) == [.unspecified, .core, .awake, .core, .unspecified])
        precondition(stages.filter { $0.stage.sleeping }.reduce(0) { $0 + $1.minutes } == 105)
        precondition(stages.first?.start == window.start && stages.last?.end == window.end)

        func walk(_ a: Double, _ b: Double, _ speed: Double) -> WalkingSample {
            .init(start: spring.addingTimeInterval(a), end: spring.addingTimeInterval(b), speed: speed)
        }
        let walks = Analysis.walkingIntervals([walk(400, 550, 4), walk(-30, 35, 4), walk(120, 130, 6),
                                               walk(700, 710, 0), walk(800, 810, .infinity)], within: window)
        precondition(walks.count == 2)
        precondition(walks[0].start == spring && walks[0].averageSpeed == 5 && walks[0].sampleCount == 2)

        let days = (0 ..< 15).map { index in
            Day(date: calendar.date(byAdding: .day, value: index - 14, to: spring)!,
                values: [.steps: index == 14 ? 1 : index >= 7 ? 9000 : 7000])
        }
        precondition(Analysis.comparison(days: days, ending: spring, metric: .steps, calendar: calendar)?.delta == 2000)
        precondition(Analysis.comparison(days: Array(days.suffix(7)), ending: spring, metric: .steps, calendar: calendar) == nil)
        precondition(Analysis.streak(days: days, ending: days[13].date, goal: 8000, calendar: calendar) == 7)
        let csv = Analysis.csv([Day(date: spring, values: [.steps: 123, .energy: 0])], calendar: calendar)
        precondition(csv.contains("\n2026-03-08,123.0,,,0.0,"))
        precondition(Demo.days(today: spring, calendar: calendar).count == 365)
        let baseline = Analysis.baseline(days: days, before: spring, metric: .steps, calendar: calendar)
        precondition(baseline?.median == 8000 && baseline?.count == 14)
        precondition(Analysis.baseline(days: Array(days.suffix(7)), before: spring, metric: .steps, calendar: calendar) == nil)
        try checkImport()
        checkScores(day: spring, calendar: calendar)
        try checkSyncPacket(day: spring)
        try checkProductivityAndBackground(day: spring, calendar: calendar)
        print("Passed sleep overlap, DST, walking, sparse trends, median baseline, goals, CSV Apple Health XML, scoring, and encrypted sync-packet checks.")
    }
    static func checkProductivityAndBackground(day: Date, calendar: Calendar) throws {
        var state = WorkspaceState()
        let empty = FocusDayActivity(state: state, date: day, calendar: calendar)
        precondition(WellnessScores.productivity(empty, anki: nil).points == nil)
        state.addActivity(.init(hour: day, identity: .init(app: "Anki", bundle: "net.ankiweb.dtop", host: nil), seconds: 1800))
        state.addActivity(.init(hour: day, identity: .init(app: "Reddit", bundle: "reddit", host: nil), seconds: 600))
        let activity = FocusDayActivity(state: state, date: day, calendar: calendar)
        precondition(activity.categories[.coursework] == 1800 && activity.distraction == 600)
        precondition(WellnessScores.productivity(activity, anki: nil).points == 67)
        let anki = AnkiDaySummary(day: day, updated: day, answers: 65, uniqueCards: 60,
                                  due: 40, goal: nil, seconds: 900, secondsPerAnswer: 14,
                                  matureRetention: 0.95, youngRetention: 0.85)
        precondition(WellnessScores.productivity(activity, anki: anki).points == 65)
        state.ankiDays = [day: anki]
        var remote = WorkspaceState()
        let data = try JSONEncoder().encode(state.share(now: day))
        remote.merge(try JSONDecoder().decode(WorkspaceSync.self, from: data))
        precondition(remote.ankiDays?[day] == anki)

        let older = calendar.date(byAdding: .day, value: -2, to: day)!
        let previous = SyncSnapshot(updated: older, days: [Day(date: older, values: [.steps: 500]), Day(date: day, values: [.steps: 100])],
                                    detailDay: day, hours: [], walks: [])
        let recent = SyncSnapshot(updated: day, days: [Day(date: day, values: [.steps: 200])],
                                  detailDay: day, hours: [], walks: [], replacingFrom: day)
        let merged = recent.applying(to: previous, oldest: older)
        precondition(merged.days.map { $0[.steps] } == [500, 200] && merged.replacingFrom == nil)
    }

    static func checkImport() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("xml")
        defer { try? FileManager.default.removeItem(at: file) }
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE HealthData [<!ELEMENT HealthData (Record)*>]>
        <HealthData locale="en_US">
          <Record type="HKQuantityTypeIdentifierStepCount" sourceName="Watch" startDate="2026-03-04 09:01:00 +0000" endDate="2026-03-04 09:09:00 +0000" value="420" unit="count"/>
          <Record type="HKQuantityTypeIdentifierStepCount" sourceName="Watch" startDate="2026-03-04 09:01:00 +0000" endDate="2026-03-04 09:09:00 +0000" value="420" unit="count"/>
          <Record type="HKQuantityTypeIdentifierStepCount" sourceName="iPhone" startDate="2026-03-04 09:02:00 +0000" endDate="2026-03-04 09:08:00 +0000" value="500" unit="count"/>
          <Record type="HKQuantityTypeIdentifierStepCount" sourceName="iPhone" startDate="2026-03-06 10:00:00 +0000" endDate="2026-03-06 10:01:00 +0000" value="0" unit="count"/>
          <Record type="HKQuantityTypeIdentifierActiveEnergyBurned" sourceName="Watch" startDate="2026-03-04 10:00:00 +0000" endDate="2026-03-04 10:15:00 +0000" value="150" unit="kcal"/>
          <Record type="HKQuantityTypeIdentifierBasalEnergyBurned" sourceName="Watch" startDate="2026-03-04 10:00:00 +0000" endDate="2026-03-04 10:15:00 +0000" value="510" unit="kcal"/>
          <Record type="HKQuantityTypeIdentifierActiveEnergyBurned" sourceName="Watch" startDate="2026-03-06 11:00:00 +0000" endDate="2026-03-06 11:15:00 +0000" value="40" unit="kcal"/>
          <Record type="HKCategoryTypeIdentifierSleepAnalysis" sourceName="Watch" startDate="2026-03-03 23:00:00 +0000" endDate="2026-03-04 06:00:00 +0000" value="HKCategoryValueSleepAnalysisAsleepCore"/>
          <Record type="HKCategoryTypeIdentifierSleepAnalysis" sourceName="iPhone" startDate="2026-03-03 23:30:00 +0000" endDate="2026-03-04 01:00:00 +0000" value="HKCategoryValueSleepAnalysisAsleep"/>
          <Record type="HKQuantityTypeIdentifierAppleSleepingWristTemperature" sourceName="Watch" startDate="2026-03-04 06:00:00 +0000" endDate="2026-03-04 06:00:00 +0000" value="95" unit="degF"/>
          <Record type="HKQuantityTypeIdentifierTimeInDaylight" sourceName="Watch" startDate="2026-03-04 10:00:00 +0000" endDate="2026-03-04 10:25:00 +0000" value="25" unit="min"/>
          <Record type="HKQuantityTypeIdentifierBodyFatPercentage" sourceName="Watch" startDate="2026-03-05 10:00:00 +0000" endDate="2026-03-05 10:00:00 +0000" value="75" unit="kg"/>
        </HealthData>
        """
        try xml.write(to: file, atomically: true, encoding: .utf8)
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!
        let imported = try HealthExport.read(url: file, now: now, calendar: calendar)
        precondition(imported.days.map { calendar.component(.day, from: $0.date) } == [4, 6])
        let first = imported.days[0], last = imported.days[1]
        precondition(first[.steps] == 420 && last[.steps] == 0)
        precondition(first[.totalEnergy] == 660 && last[.restingEnergy] == nil && last[.totalEnergy] == nil)
        precondition(first[.sleep] == 420 && last[.sleep] == nil)
        precondition(first[.coreTime] == 420 && first[.wristTemp] == 35 && first[.daylight] == 25)
        let hours = imported.hours[first.date] ?? []
        precondition(hours.count == 2 && hours.first?[.steps] == 420)
        precondition(hours.last?[.energy] == 150 && hours.last?[.restingEnergy] == 510 && hours.last?[.steps] == nil)
        try "<HealthData/>".write(to: file, atomically: true, encoding: .utf8)
        do {
            _ = try HealthExport.read(url: file, now: now, calendar: calendar)
            preconditionFailure("Empty exports should not create history")
        } catch HealthExportError.empty {}
    }

    static func checkScores(day: Date, calendar: Calendar) {
        let goals = ScoreGoals(steps: 10000, sleep: 480, energy: 400, exercise: 30)
        let empty = WellnessScores.forDay(Day(date: day), history: [], goals: goals, calendar: calendar)
        precondition(empty.allSatisfy { $0.points == nil })
        let partial = WellnessScores.forDay(Day(date: day, values: [.sleep: 360, .steps: 0]), history: [], goals: goals, calendar: calendar)
        precondition(partial.map(\.title) == ["Daily overall", "Sleep & recovery", "Exercise"])
        precondition(partial[0].points == nil && partial[1].points == 75 && partial[2].points == nil)
        let move = partial[2].components.first { $0.title == "Movement" }
        precondition(move?.points == 0 && move?.children.first?.points == 0)
        let recorded = Day(date: day, values: [.sleep: 480, .steps: 5000, .energy: 400, .exercise: 30])
        let scores = WellnessScores.forDay(recorded, history: [], goals: goals, calendar: calendar)
        precondition(scores[0].points == 94 && scores[1].points == 100 && scores[2].points == 88)
        let prior = (1...8).map { offset in
            Day(date: calendar.date(byAdding: .day, value: -offset, to: day)!,
                values: [.restingHeart: 60, .hrv: 40, .oxygen: 96, .breathing: 14, .fitness: 40])
        }
        let body = WellnessScores.forDay(Day(date: day, values: [.restingHeart: 65, .hrv: 40, .fitness: 36]),
                                        history: prior, goals: goals, calendar: calendar)
        precondition(body[1].components.first { $0.title == "Recovery signals" }?.points == 90)
        precondition(body[1].components.first { $0.title == "Vitals consistency" }?.points == nil)
        precondition(body[2].components.first { $0.title == "Cardio fitness" }?.points == 90)
    }

    static func checkSyncPacket(day: Date) throws {
        let key = PairingCode.random()
        let parsed = PairingCode(key.display.lowercased())!
        precondition(parsed.discoveryID == key.discoveryID && PairingCode("BAD") == nil)
        let snapshot = SyncSnapshot(updated: Date(), days: [Day(date: day, values: [.steps: 0, .sleep: 460])],
                                    detailDay: day, hours: [], walks: [])
        let appEvent = try PhoneUsageEvent(kind: .opened, label: "Safari")
        let phone = PhoneUsageTransfer(device: UUID(), sent: .now, events: [appEvent])
        let activityPacket = try key.seal(.phoneUsage(phone))
        if case .phoneUsage(let decoded) = try parsed.open(activityPacket) {
            precondition(decoded.device == phone.device && decoded.events == [appEvent])
        } else {
            preconditionFailure("Expected paired iPhone activity")
        }
        var encrypted = try key.seal(.snapshot(snapshot))
        precondition((try? PairingCode.random().open(encrypted)) == nil)
        if case .snapshot(let decoded) = try parsed.open(encrypted) {
            precondition(decoded.days.count == 1 && decoded.days[0][.steps] == 0 && decoded.days[0][.energy] == nil)
        } else { preconditionFailure("Incorrect packet type") }
        encrypted[encrypted.index(before: encrypted.endIndex)] ^= 1
        precondition((try? parsed.open(encrypted)) == nil)
    }

}
