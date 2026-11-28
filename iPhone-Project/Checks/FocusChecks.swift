import Foundation

@main
enum FocusChecks {
    static func main() throws {
        let reddit = ActivityIdentity(app: "Safari", bundle: "com.apple.Safari", host: "old.reddit.com")
        let brightspace = ActivityIdentity(app: "Safari", bundle: "com.apple.Safari", host: "nyusom.brightspace.com")
        let exact = ActivityIdentity(app: "Chrome", bundle: "com.google.Chrome", host: "fakebrightspace.com")
        precondition(FocusClassification.classify(reddit) == .distraction)
        precondition(FocusClassification.classify(brightspace) == .coursework)
        precondition(FocusClassification.classify(exact) == .unknown)
        precondition(FocusClassification.classify(reddit, rules: [reddit.key: .research]) == .research)
        let anki = ActivityIdentity(app: "Anki", bundle: "net.ankiweb.dtop", host: nil)
        precondition(FocusClassification.classify(anki, rules: [anki.key: .personal]) == .coursework)
        let legacy = ActivityIdentity(app: "Study app", bundle: "app.study", host: nil)
        precondition(FocusClassification.classify(legacy, rules: [legacy.key: .anki]) == .coursework)
        precondition(!FocusKind.screenCategories.contains(.anki))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let overnight = calendar.date(from: .init(year: 2026, month: 11, day: 1))!
        let next = calendar.date(byAdding: .day, value: 1, to: overnight)!
        let split = ActivityClock.split(from: overnight, to: next, identity: brightspace, calendar: calendar)
        precondition(split.count == 25 && Set(split.map(\.hour)).count == 25)
        let boundary = overnight.addingTimeInterval(3600)
        let crossing = ActivityClock.split(from: boundary.addingTimeInterval(-2), to: boundary.addingTimeInterval(3), identity: reddit, calendar: calendar)
        precondition(crossing.map(\.seconds) == [2, 3])

        var state = WorkspaceState()
        for bucket in crossing { state.addActivity(bucket); state.addActivity(bucket) }
        precondition(state.activities.values.reduce(0) { $0 + $1.seconds } == 10)
        let task = FocusTask(title: "Draft", kind: .research, estimate: 30, due: next, scheduled: overnight)
        state.tasks = [task]
        state.running = .init(taskID: task.id, start: overnight)
        state.endTimer(at: overnight.addingTimeInterval(75))
        state.endTimer(at: overnight.addingTimeInterval(90))
        precondition(state.running == nil && state.sessions.first?.seconds == 75 && state.sessions.count == 1)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("focus.json")
        try WorkspaceFile.write(state, url: file)
        let reloaded = try WorkspaceFile.read(file)
        precondition(reloaded.tasks.first?.id == task.id && reloaded.activities.count == 2 && reloaded.sessions.count == 1)

        let oldWire = state.share(now: overnight)
        let after = overnight.addingTimeInterval(100)
        var peer = WorkspaceState()
        peer.merge(oldWire)
        peer.merge(oldWire)
        precondition(peer.tasks.count == 1 && peer.sessions.count == 1 && peer.activities.values.reduce(0) { $0 + $1.seconds } == 10)
        var edited = task
        edited.estimate = 45; edited.changed = after
        peer.tasks = [edited]
        state.merge(peer.share(now: after))
        precondition(state.tasks.first?.estimate == 45)
        peer.tasks = []
        peer.taskTombstones = [task.id: after.addingTimeInterval(1)]
        state.merge(peer.share(now: after.addingTimeInterval(1)))
        state.merge(oldWire)
        precondition(state.tasks.isEmpty && state.sessions.isEmpty)
        let fixed = CivilGrid.week(end: next, calendar: calendar)
        precondition(fixed.count == 7 && fixed.last == next && Set(fixed).count == 7)
        precondition(CivilGrid.month(next, calendar: calendar).count.isMultiple(of: 7))

        let original = CalendarItem(identifier: "sample", title: "Study", start: overnight, end: overnight.addingTimeInterval(3600),
                                    allDay: false, calendarID: "test", calendar: "Personal", location: "Private", editable: true)
        let overlapping = CalendarItem(identifier: "second", title: "Meet", start: overnight.addingTimeInterval(1800),
                                       end: overnight.addingTimeInterval(5100), allDay: false, calendarID: "test",
                                       calendar: "Personal", location: nil, editable: true)
        let placement = ScheduleLayout.timed([original, overlapping], on: overnight, calendar: calendar)
        precondition(placement.count == 2 && Set(placement.map(\.lane)).count == 2 && placement.allSatisfy { $0.lanes == 2 })
        let final = calendar.date(byAdding: .day, value: 1, to: next)!
        let span = CalendarItem(identifier: "multi", title: "Multi-day", start: overnight, end: final,
                                allDay: true, calendarID: "test", calendar: "Personal", location: nil, editable: false)
        precondition(ScheduleLayout.allDay([span], days: [overnight, next, final], calendar: calendar).first?.last == 1)
        let context = ["e1": original]
        let row = """
        {"action":"update","ref":"e1","title":"Study","start":"2026-11-02T09:00:00-05:00","end":"2026-11-02T10:00:00-05:00","allDay":false}
        """
        let result = try CalendarPrompt.parse("[\(row)]", context: context)
        precondition(result.first?.original == original && result.first?.location == nil)
        let contextText = CalendarPrompt.make(request: "Move study", context: context, anchor: overnight, zone: calendar.timeZone)
        precondition(contextText.contains("Study") && !contextText.contains("Private") && !contextText.contains("\"identifier\""))
        do {
            _ = try CalendarPrompt.parse("[\(row), \(row)]", context: context)
            preconditionFailure("Duplicate targets should be rejected")
        } catch CalendarPlanError.duplicate {}
        do {
            _ = try CalendarPrompt.parse("[\(row)]", context: [:])
            preconditionFailure("Unknown targets should be rejected")
        } catch CalendarPlanError.unknownReference {}
        let noChanges = try CalendarPrompt.parse("```json\n[]\n```", context: context)
        precondition(noChanges.isEmpty)
        print("Passed classification, fall-back DST and hourly splitting, timers and persistence, and Calendar draft validation.")
    }
}
