import Foundation

enum FocusKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case research = "Research", coursework = "Classes", anki = "Anki", work = "Work",
         distraction = "Distraction", personal = "Personal", unknown = "Unclassified"

    static var screenCategories: [Self] { allCases.filter { $0 != .anki } }
    var screenCategory: Self { self == .anki ? .coursework : self }
    var id: Self { self }
    var productive: Bool { [.research, .coursework, .anki, .work].contains(self) }
}

struct ActivityIdentity: Codable, Hashable, Sendable {
    let app: String
    let bundle: String
    let host: String?

    var isAnki: Bool {
        let app = self.app.lowercased()
        let bundle = self.bundle.lowercased()
        return app == "anki" || app == "ankimobile" || app == "ankimobile flashcards"
            || bundle == "net.ankiweb.dtop" || bundle.contains("ankimobile")
    }

    var name: String { host ?? app }
    var key: String { host.map { "site:" + $0.lowercased() } ?? ("app:" + bundle.lowercased()) }
    var manualBlockID: UUID? {
        bundle.hasPrefix("manual.") ? UUID(uuidString: String(bundle.dropFirst(7))) : nil
    }
}

enum FocusClassification {
    static let classSites = ["brightspace.com", "d2l.com", "canvaslms.com", "instructure.com", "amboss.com"]
    static let researchSites = ["pubmed.ncbi.nlm.nih.gov", "pmc.ncbi.nlm.nih.gov", "scholar.google.com", "arxiv.org",
                                "biorxiv.org", "medrxiv.org", "zotero.org", "nature.com", "sciencedirect.com", "clinicaltrials.gov"]
    static let distractionSites = ["instagram.com", "reddit.com", "tiktok.com", "x.com", "twitter.com",
                                   "facebook.com", "snapchat.com", "twitch.tv", "netflix.com", "threads.com"]
    static let workSites = ["docs.google.com", "notion.so", "overleaf.com", "github.com", "slack.com"]

    static func classify(_ identity: ActivityIdentity, rules: [String: FocusKind] = [:]) -> FocusKind {
        let label = identity.app.lowercased()
        let bundle = identity.bundle.lowercased()
        if identity.isAnki { return .coursework }
        if let direct = rules[identity.key] { return direct.screenCategory }
        let host = identity.host?.lowercased() ?? ""
        func matches(_ domains: [String]) -> Bool {
            domains.contains { host == $0 || host.hasSuffix("." + $0) }
        }
        if matches(classSites) { return .coursework }
        if matches(researchSites) { return .research }
        if matches(distractionSites) { return .distraction }
        if matches(workSites) { return .work }
        if let appRule = rules["app:" + bundle] { return appRule.screenCategory }
        if label.contains("zotero") || label == "rstudio" { return .research }
        if ["instagram", "reddit", "tiktok", "x", "facebook", "snapchat", "netflix", "threads", "twitch"].contains(label) { return .distraction }
        if label.contains("brightspace") || label == "canvas student" || label.contains("amboss") { return .coursework }
        if ["xcode", "visual studio code", "microsoft word", "microsoft excel", "powerpoint", "pages", "keynote", "numbers", "slack", "notion",
            "terminal", "iterm2", "xcode-beta"].contains(label) { return .work }
        return .unknown
    }
}

enum ActivityDevice: String, CaseIterable, Identifiable, Codable, Sendable {
    case mac = "Mac", iPhone = "iPhone"
    var id: Self { self }
}

struct PhoneFocusSession: Codable, Equatable, Sendable {
    let start: Date
    let end: Date
    let identity: ActivityIdentity
    var id: String { "\(start.timeIntervalSinceReferenceDate)|\(identity.key)" }
}

struct PhoneFocusArchive: Codable, Sendable {
    let deviceID: String
    var sessions: [String: PhoneFocusSession] = [:]
    var lastChecked: Date?
    var lastPushed: Date? = nil

    @discardableResult mutating func merge(_ incoming: [PhoneFocusSession], now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(-90 * 86_400)
        let expired = sessions.filter { $0.value.end <= cutoff }
        for key in expired.keys { sessions.removeValue(forKey: key) }
        var changed = !expired.isEmpty
        for session in incoming where session.end > cutoff && sessions[session.id] != session {
            sessions[session.id] = session
            changed = true
        }
        lastChecked = now
        return changed
    }
}

struct ActivityBucket: Codable, Identifiable, Sendable {
    let hour: Date
    let identity: ActivityIdentity
    var seconds: Double
    var device: ActivityDevice? = nil
    var origin: ActivityDevice { device ?? .mac }
    var id: String {
        let key = "\(hour.timeIntervalSince1970)|\(identity.key)"
        return origin == .mac ? key : "iPhone|" + key
    }
}

enum ActivityClock {
    static func split(from start: Date, to end: Date, identity: ActivityIdentity, calendar: Calendar = .current, device: ActivityDevice? = nil) -> [ActivityBucket] {
        var result: [ActivityBucket] = []
        var cursor = start
        while cursor < end, let hour = calendar.dateInterval(of: .hour, for: cursor), hour.end > cursor {
            let finish = min(hour.end, end)
            result.append(.init(hour: hour.start, identity: identity, seconds: finish.timeIntervalSince(cursor), device: device))
            cursor = finish
        }
        return result
    }
}

struct FocusTask: Codable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var kind: FocusKind
    var estimate: Int
    var due: Date?
    var scheduled: Date?
    var completed = false
    var changed: Date?
}

struct FocusSession: Codable, Identifiable, Sendable {
    var id = UUID()
    let taskID: UUID
    let start: Date
    let end: Date
    var seconds: Double { max(0, end.timeIntervalSince(start)) }
}

struct RunningFocus: Codable, Sendable {
    let taskID: UUID
    let start: Date
}

struct AnkiDaySummary: Codable, Equatable, Sendable {
    let day: Date
    let updated: Date
    let answers: Int
    let uniqueCards: Int
    let due: Int?
    let goal: Int?
    let seconds: Double
    let secondsPerAnswer: Double?
    let matureRetention: Double?
    let youngRetention: Double?
    var newCards: Int? = nil
    var totalDue: Int? = nil
}

struct FocusDayActivity: Sendable {
    var categories: [FocusKind: Double] = [:]
    var workByHour: [Date: Double] = [:]
    var scoredDistraction: Double = 0
    var distractionCount: Int = 0
    var activeHours: Double = 0
    var distractionsPerHour: Double? { activeHours > 0 ? Double(distractionCount) / activeHours : nil }

    init() {}

    init(state: WorkspaceState, date: Date, wakeTime: Date? = nil, calendar: Calendar = .current, device: ActivityDevice? = nil) {
        let dayInterval = calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 86_400)
        var exemptWindows: [DateInterval] = []
        if let nightCutoff = calendar.date(bySettingHour: 22, minute: 30, second: 0, of: dayInterval.start),
           nightCutoff < dayInterval.end {
            exemptWindows.append(DateInterval(start: nightCutoff, end: dayInterval.end))
        }
        if let wakeTime {
            let wakeEnd = wakeTime.addingTimeInterval(30 * 60)
            let clampedStart = max(dayInterval.start, wakeTime)
            let clampedEnd = min(dayInterval.end, wakeEnd)
            if clampedEnd > clampedStart {
                exemptWindows.append(DateInterval(start: clampedStart, end: clampedEnd))
            }
        }

        func exemptFraction(for interval: DateInterval) -> Double {
            guard interval.duration > 0 else { return 0 }
            let exempt = exemptWindows.reduce(0.0) { total, window in
                let start = max(interval.start, window.start)
                let end = min(interval.end, window.end)
                return total + max(0, end.timeIntervalSince(start))
            }
            return min(1, exempt / interval.duration)
        }

        func isExempt(_ timestamp: Date) -> Bool {
            exemptWindows.contains { timestamp >= $0.start && timestamp < $0.end }
        }

        var classifiedHours = Set<Date>()
        var macDistractionBuckets = 0
        for bucket in state.dailyActivity(date, calendar: calendar) where device == nil || bucket.origin == device {
            let category = FocusClassification.classify(bucket.identity, rules: state.rules)
            record(bucket, category: category)
            if category != .unknown && bucket.seconds > 0 {
                classifiedHours.insert(bucket.hour)
            }
            if category == .distraction && bucket.origin == .mac {
                let hourInterval = DateInterval(start: bucket.hour, duration: 3600)
                let activeFraction = max(0, 1 - exemptFraction(for: hourInterval))
                scoredDistraction += bucket.seconds * activeFraction
                if activeFraction > 0 && bucket.seconds > 0 {
                    macDistractionBuckets += 1
                }
            }
        }

        var phoneDistractionCount = 0
        if device == nil || device == .iPhone {
            for session in state.phoneSessions(on: date, calendar: calendar) {
                let category = FocusClassification.classify(session.identity, rules: state.rules)
                if category == .distraction {
                    let span = DateInterval(start: max(session.start, dayInterval.start), end: min(session.end, dayInterval.end))
                    let activeFraction = max(0, 1 - exemptFraction(for: span))
                    scoredDistraction += span.duration * activeFraction
                    if !isExempt(session.start) {
                        phoneDistractionCount += 1
                    }
                }
            }
        }

        var macEventCount = 0
        var hasLoggedMacEvents = false
        if device == nil || device == .mac {
            let dayEvents = (state.distractionEvents ?? []).filter { $0 >= dayInterval.start && $0 < dayInterval.end }
            if !dayEvents.isEmpty {
                hasLoggedMacEvents = true
                macEventCount = dayEvents.filter { !isExempt($0) }.count
            } else {
                macEventCount = macDistractionBuckets
            }
        }

        if hasLoggedMacEvents || device == .iPhone {
            distractionCount = macEventCount + phoneDistractionCount
        } else {
            distractionCount = macEventCount + phoneDistractionCount
        }
        activeHours = max(Double(classifiedHours.count), classified / 3600.0)
    }

    mutating func record(_ bucket: ActivityBucket, category: FocusKind) {
        categories[category, default: 0] += bucket.seconds
        if category.productive { workByHour[bucket.hour, default: 0] += bucket.seconds }
    }

    var total: Double { categories.values.reduce(0, +) }
    var productive: Double { categories.filter { $0.key.productive }.values.reduce(0, +) }
    var distraction: Double { categories[.distraction] ?? 0 }
    var unknown: Double { categories[.unknown] ?? 0 }
    var classified: Double { max(0, total - unknown) }
}

struct ScreenTimeDay: Sendable {
    struct AppRow: Identifiable, Sendable {
        let identity: ActivityIdentity
        let device: ActivityDevice
        let kind: FocusKind
        var seconds: Double
        var id: String { device.rawValue + "|" + identity.key }
    }

    struct ChartBar: Identifiable, Sendable {
        let hour: Date
        let kind: FocusKind
        let minutes: Double
        var id: String { "\(hour.timeIntervalSince1970)|\(kind.rawValue)" }
    }

    struct ViewData: Sendable {
        var summary = FocusDayActivity()
        var bars: [ChartBar] = []
        var rows: [AppRow] = []
        var hourlyRows: [Date: [AppRow]] = [:]
        var tick = 15.0

        init() {}

        fileprivate init(_ buckets: [ClassifiedBucket]) {
            var hours: [Date: [FocusKind: Double]] = [:]
            var apps: [String: AppRow] = [:]
            var perHour: [Date: [String: AppRow]] = [:]
            for item in buckets {
                let bucket = item.bucket
                summary.record(bucket, category: item.kind)
                hours[bucket.hour, default: [:]][item.kind, default: 0] += bucket.seconds
                let row = AppRow(identity: bucket.identity, device: bucket.origin, kind: item.kind, seconds: 0)
                apps[row.id, default: row].seconds += bucket.seconds
                perHour[bucket.hour, default: [:]][row.id, default: row].seconds += bucket.seconds
            }
            let peak = hours.values.map { $0.values.reduce(0, +) }.max() ?? 0
            tick = max(15, (peak / 3600).rounded(.up) * 15)
            bars = hours.keys.sorted().flatMap { hour in
                FocusKind.screenCategories.compactMap { kind in
                    hours[hour]?[kind].map { ChartBar(hour: hour, kind: kind, minutes: $0 / 60) }
                }
            }
            rows = apps.values.sorted(by: Self.rowOrder)
            hourlyRows = perHour.mapValues { $0.values.sorted(by: Self.rowOrder) }
        }

        private static func rowOrder(_ lhs: AppRow, _ rhs: AppRow) -> Bool {
            lhs.seconds == rhs.seconds ? lhs.id < rhs.id : lhs.seconds > rhs.seconds
        }
    }

    fileprivate struct ClassifiedBucket {
        let bucket: ActivityBucket
        let kind: FocusKind
    }

    private let combined: ViewData
    private let byDevice: [ActivityDevice: ViewData]

    init(state: WorkspaceState, date: Date, calendar: Calendar = .current) {
        var kinds: [ActivityIdentity: FocusKind] = [:]
        let buckets = state.dailyActivity(date, calendar: calendar).map { bucket in
            let key = bucket.identity
            let kind = kinds[key] ?? FocusClassification.classify(bucket.identity, rules: state.rules)
            kinds[key] = kind
            return ClassifiedBucket(bucket: bucket, kind: kind)
        }
        combined = ViewData(buckets)
        byDevice = Dictionary(grouping: buckets, by: { $0.bucket.origin }).mapValues(ViewData.init)
    }

    func view(for device: ActivityDevice?) -> ViewData {
        guard let device else { return combined }
        return byDevice[device] ?? ViewData()
    }
}

struct AppleScreenTimeReport: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable, Identifiable {
        let name: String
        let seconds: Int
        var id: String { name }
    }

    let day: Date
    let device: String
    let seconds: Int
    let rows: [Row]
}

struct DailyTaskSnapshot: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let title: String
        let kind: FocusKind
        let estimate: Int
        let completed: Bool
        let loggedSeconds: Double
        var due: Date? = nil
    }
    let day: Date
    let updated: Date
    let items: [Item]
}

struct ManualFocusBlock: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var kind: FocusKind
    var start: Date
    var end: Date
    var seconds: Double { max(0, end.timeIntervalSince(start)) }
}

struct WorkspaceState: Codable, Sendable {
    var activities: [String: ActivityBucket] = [:]
    var manualBlocks: [ManualFocusBlock]?
    var distractionEvents: [Date]?
    var ankiDays: [Date: AnkiDaySummary]?
    var phoneImportEnabled: Bool?
    var phoneSourceID: String?
    var phoneArchive: PhoneFocusArchive?
    var pairedPhoneEvents: [UUID: [PhoneUsageEvent]]?
    var appleReportDevice: String?
    var appleReports: [Date: AppleScreenTimeReport]?
    var rules: [String: FocusKind] = [:]
    var tasks: [FocusTask] = []
    var taskHistory: [Date: DailyTaskSnapshot]?
    var sessions: [FocusSession] = []
    var running: RunningFocus?
    var taskTombstones: [UUID: Date]?
    var ruleTimes: [String: Date]?
    var goals: SharedGoals?

    func phoneSessions(on date: Date, calendar: Calendar = .current) -> [PhoneFocusSession] {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        if phoneImportEnabled == true, let archive = phoneArchive, archive.deviceID == phoneSourceID {
            return archive.sessions.values.compactMap { session in
                guard session.start < day.end, session.end > day.start else { return nil }
                return .init(start: max(session.start, day.start), end: min(session.end, day.end), identity: session.identity)
            }
        }
        return pairedPhoneEvents?.values.flatMap { PhoneUsageEvent.sessions($0, during: day) } ?? []
    }

    func dailyActivity(_ date: Date, calendar: Calendar = .current) -> [ActivityBucket] {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        let mac = activities.values.filter { $0.hour >= day.start && $0.hour < day.end && $0.seconds > 0 }
        var phone: [String: ActivityBucket] = [:]
        for session in phoneSessions(on: date, calendar: calendar) {
            for bucket in ActivityClock.split(from: max(session.start, day.start), to: min(session.end, day.end),
                                              identity: session.identity, calendar: calendar, device: .iPhone) {
                if phone[bucket.id] == nil { phone[bucket.id] = bucket }
                else { phone[bucket.id]?.seconds += bucket.seconds }
            }
        }
        let manual = (manualBlocks ?? []).flatMap { block -> [ActivityBucket] in
            guard block.end > day.start && block.start < day.end && block.seconds > 0 else { return [] }
            let identity = ActivityIdentity(app: block.title, bundle: "manual.\(block.id.uuidString)", host: nil)
            return ActivityClock.split(from: max(block.start, day.start), to: min(block.end, day.end),
                                       identity: identity, calendar: calendar, device: .mac)
        }
        return mac + phone.values + manual
    }

    mutating func addActivity(_ bucket: ActivityBucket) {
        activities[bucket.id, default: .init(hour: bucket.hour, identity: bucket.identity, seconds: 0)].seconds += bucket.seconds
    }

    mutating func endTimer(at end: Date) {
        guard let running else { return }
        if end > running.start {
            sessions.append(.init(taskID: running.taskID, start: running.start, end: end))
        }
        self.running = nil
    }
}

enum WorkspaceFile {
    static func defaultURL() -> URL {
        let location = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return location.appendingPathComponent("Daymark", isDirectory: true).appendingPathComponent("focus.json")
    }

    static func read(_ url: URL) throws -> WorkspaceState {
        guard FileManager.default.fileExists(atPath: url.path) else { return WorkspaceState() }
        return try JSONDecoder().decode(WorkspaceState.self, from: Data(contentsOf: url))
    }

    static func write(_ state: WorkspaceState, url: URL) throws {
        var folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try? folder.setResourceValues(resources)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
    }
}

struct SharedGoals: Codable, Equatable, Sendable {
    let steps: Int
    let sleep: Int
    let energy: Int
    let exercise: Int
    let changed: Date
}

struct WorkspaceSync: Codable, Sendable {
    let sent: Date
    let activities: [String: ActivityBucket]
    let rules: [String: FocusKind]
    let ruleTimes: [String: Date]
    let tasks: [FocusTask]
    let taskTombstones: [UUID: Date]
    let sessions: [FocusSession]
    let goals: SharedGoals?
    var ankiDays: [Date: AnkiDaySummary]? = nil
    var manualBlocks: [ManualFocusBlock]? = nil
    var distractionEvents: [Date]? = nil
    var taskHistory: [Date: DailyTaskSnapshot]? = nil
    var tipsByDate: [String: String]? = nil
    var researchByDate: [String: DailyResearchReport]? = nil
    var phoneImportEnabled: Bool? = nil
    var phoneSourceID: String? = nil
    var phoneArchive: PhoneFocusArchive? = nil
}

extension WorkspaceState {
    func share(now: Date = .now, tipsByDate: [String: String]? = nil, researchByDate: [String: DailyResearchReport]? = nil) -> WorkspaceSync {
        let limit = Calendar.current.date(byAdding: .day, value: -90, to: now) ?? now
        let phoneLimit = Calendar.current.date(byAdding: .day, value: -14, to: now) ?? now
        let recentArchive = phoneArchive.map { archive in
            PhoneFocusArchive(
                deviceID: archive.deviceID,
                sessions: archive.sessions.filter { $0.value.end >= phoneLimit },
                lastChecked: archive.lastChecked,
                lastPushed: archive.lastPushed
            )
        }
        return .init(sent: now, activities: activities.filter { $0.value.hour >= limit },
                     rules: rules, ruleTimes: ruleTimes ?? [:], tasks: tasks, taskTombstones: taskTombstones ?? [:],
                     sessions: sessions, goals: goals, ankiDays: ankiDays?.filter { $0.key >= limit },
                     manualBlocks: manualBlocks?.filter { $0.end >= limit },
                     distractionEvents: distractionEvents?.filter { $0 >= limit },
                     taskHistory: taskHistory?.filter { $0.key >= limit },
                     tipsByDate: tipsByDate, researchByDate: researchByDate,
                     phoneImportEnabled: phoneImportEnabled, phoneSourceID: phoneSourceID,
                     phoneArchive: recentArchive)
    }

    mutating func merge(_ other: WorkspaceSync) {
        var tombstones = taskTombstones ?? [:]
        tombstones.merge(other.taskTombstones, uniquingKeysWith: max)
        taskTombstones = tombstones
        var taskMap = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { lhs, rhs in
            (lhs.changed ?? .distantPast) >= (rhs.changed ?? .distantPast) ? lhs : rhs
        })
        for task in other.tasks {
            if let current = taskMap[task.id], (current.changed ?? .distantPast) >= (task.changed ?? .distantPast) { continue }
            taskMap[task.id] = task
        }
        tasks = taskMap.values.filter { task in
            guard let removed = tombstones[task.id] else { return true }
            return (task.changed ?? .distantPast) > removed
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        let existing = Set(tasks.map(\.id))
        var attempts = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { lhs, _ in lhs })
        for session in other.sessions where existing.contains(session.taskID) {
            if attempts[session.id] == nil { attempts[session.id] = session }
        }
        sessions = attempts.values.filter { existing.contains($0.taskID) }
            .sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }
        if let running, !existing.contains(running.taskID) { self.running = nil }
        if let remote = other.ankiDays {
            var summaries = ankiDays ?? [:]
            summaries.merge(remote, uniquingKeysWith: { $0.updated >= $1.updated ? $0 : $1 })
            ankiDays = summaries
        }
        if let remoteBlocks = other.manualBlocks {
            var map = Dictionary((manualBlocks ?? []).map { ($0.id, $0) }, uniquingKeysWith: { lhs, _ in lhs })
            for block in remoteBlocks where map[block.id] == nil { map[block.id] = block }
            manualBlocks = Array(map.values).sorted { $0.start < $1.start }
        }
        if let remoteEvents = other.distractionEvents {
            let combined = Set((distractionEvents ?? []) + remoteEvents)
            distractionEvents = Array(combined).sorted()
        }
        if let remoteHistory = other.taskHistory {
            var history = taskHistory ?? [:]
            history.merge(remoteHistory, uniquingKeysWith: { $0.updated >= $1.updated ? $0 : $1 })
            taskHistory = history
        }
        if let remoteEnabled = other.phoneImportEnabled, phoneImportEnabled == nil || remoteEnabled {
            phoneImportEnabled = remoteEnabled
        }
        if let remoteSource = other.phoneSourceID, phoneSourceID == nil || other.phoneArchive != nil {
            phoneSourceID = remoteSource
        }
        if let remoteArchive = other.phoneArchive {
            if var current = phoneArchive, current.deviceID == remoteArchive.deviceID {
                current.merge(Array(remoteArchive.sessions.values), now: other.sent)
                current.lastPushed = [current.lastPushed, remoteArchive.lastPushed].compactMap { $0 }.max()
                phoneArchive = current
            } else if (remoteArchive.lastChecked ?? .distantPast) >= (phoneArchive?.lastChecked ?? .distantPast) {
                phoneArchive = remoteArchive
            }
        }
        activities.merge(other.activities) { lhs, rhs in lhs.seconds >= rhs.seconds ? lhs : rhs }
        for (key, rule) in other.rules {
            let incoming = other.ruleTimes[key] ?? .distantPast
            if rules[key] == nil || incoming > (ruleTimes?[key] ?? .distantPast) {
                rules[key] = rule
                if ruleTimes == nil { ruleTimes = [:] }
                ruleTimes?[key] = incoming
            }
        }
        if let incoming = other.goals, goals.map({ incoming.changed > $0.changed }) ?? true { goals = incoming }
    }
}

enum DaymarkLocal {
    static func load<T: Decodable>(_ type: T.Type, file: String) -> T? {
        let url = WorkspaceFile.defaultURL().deletingLastPathComponent().appendingPathComponent(file)
        guard let bytes = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: bytes)
    }

    static func store<T: Encodable>(_ value: T, file: String) throws {
        var folder = WorkspaceFile.defaultURL().deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        try JSONEncoder().encode(value).write(to: folder.appendingPathComponent(file), options: .atomic)
    }

    static func remove(_ file: String) {
        try? FileManager.default.removeItem(at: WorkspaceFile.defaultURL().deletingLastPathComponent().appendingPathComponent(file))
    }
}
