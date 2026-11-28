import Foundation
#if os(macOS)
import SQLite3

struct AnkiDay: Codable, Identifiable {
    let date: Date
    var answers = 0
    var unique = Set<Int64>()
    var seconds: Double = 0
    var ratings = [0, 0, 0, 0]
    var mature = AnkiRetention()
    var young = AnkiRetention()
    var timedAnswers = 0
    var secondsPerAnswer: Double? { timedAnswers > 0 ? seconds / Double(timedAnswers) : nil }
    var id: Date { date }
}

struct AnkiRetention: Codable {
    var attempted = 0
    var passed = 0
    var rate: Double? { attempted > 0 ? Double(passed) / Double(attempted) : nil }

    mutating func record(ease: Int) {
        attempted += 1
        if ease > 1 { passed += 1 }
    }
}

struct AnkiForecastDay: Codable, Identifiable {
    let date: Date
    var reviews = 0
    var learning = 0
    var total: Int { reviews + learning }
    var id: Date { date }
}

struct AnkiProgress: Codable {
    let profile: String
    let day: Date
    let history: [AnkiDay]
    let collectionHistory: [AnkiDay]
    let forecast: [AnkiForecastDay]?
    let lifetimeTime: Double?
    let decks: [String]
    let cardGoal: Int?
    let timeGoal: Int?
    let usesUniqueCards: Bool
    let usesMorningGoal: Bool
    let matchingToday: Int
    let liveDueEstimate: Int?
    let liveDueMinutes: Int?
    let remainingMinutes: Int?
    let streak: Int
    let newCardsToday: Int
    let totalDueToday: Int?
}

struct CachedAnkiProgress: Codable {
    let updated: Date
    let path: String?
    let progress: AnkiProgress

    static func boundary(_ now: Date = .now, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        guard let cutoff = calendar.date(bySettingHour: 21, minute: 0, second: 0, of: today) else { return today }
        if now >= cutoff { return cutoff }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        return calendar.date(bySettingHour: 21, minute: 0, second: 0, of: yesterday) ?? yesterday
    }
}
enum AnkiReadError: LocalizedError {
    case unavailable, database
    var errorDescription: String? {
        switch self {
        case .unavailable: "No local Anki collection was found. Choose a collection.anki2 file."
        case .database: "Daymark couldn’t read this collection. Check the file and try refreshing after Anki finishes syncing."
        }
    }
}

enum AnkiReader {
    private static let deckScopeSQL = """
    (LOWER(COALESCE(d.name, '')) IN ('anking step deck', 'reviews')
     OR LOWER(COALESCE(d.name, '')) LIKE 'anking step deck' || CHAR(31) || '%'
     OR LOWER(COALESCE(d.name, '')) LIKE 'reviews' || CHAR(31) || '%'
     OR LOWER(COALESCE(o.name, '')) IN ('anking step deck', 'reviews')
     OR LOWER(COALESCE(o.name, '')) LIKE 'anking step deck' || CHAR(31) || '%'
     OR LOWER(COALESCE(o.name, '')) LIKE 'reviews' || CHAR(31) || '%')
    """

    static func findCollection() -> URL? {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Anki2")
        let profiles = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
        return profiles?.map { $0.appendingPathComponent("collection.anki2") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }.max { lhs, rhs in
                let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return left < right
            }
    }

    static func read(_ requested: URL?, now: Date = .now, calendar: Calendar = .current, dailyOnly: Bool = false) throws -> AnkiProgress {
        guard let file = requested ?? findCollection() else { throw AnkiReadError.unavailable }
        let hasScope = file.startAccessingSecurityScopedResource()
        defer { if hasScope { file.stopAccessingSecurityScopedResource() } }
        var db: OpaquePointer?
        let access = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX
        func openReadable(_ address: String) -> Bool {
            guard sqlite3_open_v2(address, &db, access, nil) == SQLITE_OK else { return false }
            var probe: OpaquePointer?
            defer { sqlite3_finalize(probe) }
            guard sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master LIMIT 1", -1, &probe, nil) == SQLITE_OK else { return false }
            let result = sqlite3_step(probe)
            return result == SQLITE_ROW || result == SQLITE_DONE
        }
        if !openReadable(file.absoluteString) {
            sqlite3_close(db); db = nil
            let wal = URL(fileURLWithPath: file.path + "-wal")
            let size = (try? wal.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size == 0, openReadable(file.absoluteString + "?immutable=1") else {
                sqlite3_close(db)
                throw AnkiReadError.database
            }
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1500)
        // Some Anki builds register this collation for display names. No query relies on its order.
        sqlite3_create_collation(db, "unicase", SQLITE_UTF8, nil) { _, aCount, a, bCount, b in
            guard let a, let b, aCount >= 0, bCount >= 0 else { return 0 }
            let left = String(decoding: UnsafeRawBufferPointer(start: a, count: Int(aCount)), as: UTF8.self)
            let right = String(decoding: UnsafeRawBufferPointer(start: b, count: Int(bCount)), as: UTF8.self)
            return Int32(left.caseInsensitiveCompare(right).rawValue)
        }

        let profile = file.deletingLastPathComponent()
        let config = json(profile.appendingPathComponent("daily_review_progress_bar.json"))
        let deckNames = ["AnKing Step Deck", "reviews"]
        let mode = config["goalMode"] as? String ?? "cards"
        let live = config["liveGoal"] as? Bool ?? false
        let dynamic = config["dynamicGoal"] as? Bool ?? false
        let configured = (config["dailyGoal"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        let morningGoal = mode == "cards" && dynamic && !live
        let uniqueGoal = morningGoal || (config["countLapsesSeparately"] as? Bool == false && (dynamic || live))
        let includeNew = config["includeNewInGoal"] as? Bool ?? true
        let rollover = loadRollover(db: db)
        func studyDay(_ date: Date) -> Date {
            let midnight = calendar.startOfDay(for: date)
            let cutoff = calendar.date(bySettingHour: rollover, minute: 0, second: 0, of: midnight) ?? midnight
            return date < cutoff ? calendar.date(byAdding: .day, value: -1, to: midnight) ?? midnight : midnight
        }
        let today = studyDay(now)
        let start = dailyOnly ? today : (calendar.date(byAdding: .day, value: -364, to: today) ?? today)
        let earliest = calendar.date(bySettingHour: rollover, minute: 0, second: 0, of: start) ?? start
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let morning = json(profile.appendingPathComponent("progress_bar_snapshots").appendingPathComponent(formatter.string(from: today) + ".json"))
        let morningCards = Set(morning["morning_cids"] as? [Int64] ?? [])
        let savedMorningGoal = (morning["scheduled"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        let cardGoal = mode == "cards" ? (morningGoal ? savedMorningGoal : live ? nil : configured) : nil
        let timeGoal = mode == "time" ? (config["timeGoalMinutes"] as? Int).flatMap { $0 > 0 ? $0 : nil } : nil

        let query = """
        SELECT r.id, r.cid, r.ease, r.time, r.type, d.name, r.lastIvl
        FROM revlog r
        LEFT JOIN cards c ON c.id = r.cid
        LEFT JOIN decks d ON d.id = c.did LEFT JOIN decks o ON o.id = c.odid
        WHERE r.id >= ? AND r.id <= ? AND r.type IN (0,1,2,3) AND r.ease BETWEEN 1 AND 4 AND \(deckScopeSQL)
        ORDER BY r.id
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { throw AnkiReadError.database }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(earliest.timeIntervalSince1970 * 1000))
        sqlite3_bind_int64(statement, 2, Int64(now.timeIntervalSince1970 * 1000))
        var days: [Date: AnkiDay] = [:]
        var collectionDays: [Date: AnkiDay] = [:]
        var retentionSeen = Set<Int64>()
        var cachedDay = start
        var nextCutoff = earliest
        var morningDone = Set<Int64>()
        var countedToday = 0
        var uniqueToday = Set<Int64>()
        var result: Int32 = SQLITE_ROW
        while true {
            result = sqlite3_step(statement)
            guard result == SQLITE_ROW else { break }
            let date = Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0)) / 1000)
            if date >= nextCutoff {
                cachedDay = studyDay(date)
                retentionSeen.removeAll(keepingCapacity: true)
                let tomorrow = calendar.date(byAdding: .day, value: 1, to: cachedDay) ?? date
                nextCutoff = calendar.date(bySettingHour: rollover, minute: 0, second: 0, of: tomorrow) ?? tomorrow
            }
            let cid = sqlite3_column_int64(statement, 1)
            let ease = Int(sqlite3_column_int(statement, 2))
            let seconds = Double(max(0, sqlite3_column_int64(statement, 3))) / 1000
            let type = sqlite3_column_int(statement, 4)
            let priorDays = sqlite3_column_int(statement, 6)
            collectionDays[cachedDay, default: AnkiDay(date: cachedDay)].answers += 1
            collectionDays[cachedDay]?.unique.insert(cid)
            collectionDays[cachedDay]?.seconds += seconds
            if seconds > 0 { collectionDays[cachedDay]?.timedAnswers += 1 }
            collectionDays[cachedDay]?.ratings[ease - 1] += 1
            if type == 1, priorDays > 0, retentionSeen.insert(cid).inserted {
                if priorDays >= 21 { collectionDays[cachedDay]?.mature.record(ease: ease) }
                else { collectionDays[cachedDay]?.young.record(ease: ease) }
            }
            days[cachedDay, default: AnkiDay(date: cachedDay)].answers += 1
            days[cachedDay]?.unique.insert(cid)
            days[cachedDay]?.seconds += seconds
            days[cachedDay]?.ratings[ease - 1] += 1
            if cachedDay == today {
                if morningCards.contains(cid) { morningDone.insert(cid) }
                if includeNew || sqlite3_column_int(statement, 4) != 0 || (!dynamic && !live) {
                    countedToday += 1
                    uniqueToday.insert(cid)
                }
            }
        }
        guard result == SQLITE_DONE else { throw AnkiReadError.database }
        let sorted = days.keys.sorted().compactMap { days[$0] }
        let todayData = days[today] ?? AnkiDay(date: today)
        let matching = morningGoal && !morningCards.isEmpty ? morningDone.count : uniqueGoal ? uniqueToday.count : countedToday
        let paceStart = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        let recent = sorted.filter { $0.date >= paceStart }
        let answers = recent.reduce(0) { $0 + $1.answers }
        let seconds = recent.reduce(0) { $0 + $1.seconds }
        let eta = cardGoal.flatMap { goal in
            answers > 0 && !uniqueGoal ? Int(ceil(Double(max(0, goal - matching)) * seconds / Double(answers) / 60)) : nil
        }
        let nextDay = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        let dueCutoff = calendar.date(bySettingHour: rollover, minute: 0, second: 0, of: nextDay) ?? nextDay
        let remainingDue = dueEstimate(db: db, studyDay: today, nextCutoff: dueCutoff,
                                       calendar: calendar, rollover: rollover)
        let due: Int? = live ? remainingDue : nil
        let todayStart = calendar.date(bySettingHour: rollover, minute: 0, second: 0, of: today) ?? today
        let newCardsToday = countNewCards(db: db, from: todayStart, to: now)
        let dueCardsDone = max(0, todayData.unique.count - newCardsToday)
        let totalDueToday = remainingDue.map { dueCardsDone + $0 }
        let dueMinutes: Int?
        if let due, answers > 0 {
            let secondsPerAnswer = seconds / Double(answers)
            dueMinutes = Int(ceil(Double(due) * secondsPerAnswer / 60))
        } else {
            dueMinutes = nil
        }
        var cursor = today
        if todayData.answers == 0, let previous = calendar.date(byAdding: .day, value: -1, to: today) { cursor = previous }
        var streak = 0
        while (days[cursor]?.answers ?? 0) > 0 {
            streak += 1
            guard let next = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = next
        }
        return AnkiProgress(profile: profile.lastPathComponent, day: today, history: sorted,
                            collectionHistory: collectionDays.values.sorted { $0.date < $1.date },
                            forecast: forecast(db: db, day: today, calendar: calendar, rollover: rollover),
                            lifetimeTime: dailyOnly ? nil : lifetimeTime(db: db, through: now), decks: deckNames,
                            cardGoal: cardGoal, timeGoal: timeGoal, usesUniqueCards: uniqueGoal, usesMorningGoal: morningGoal,
                            matchingToday: matching, liveDueEstimate: due, liveDueMinutes: dueMinutes, remainingMinutes: eta,
                            streak: streak, newCardsToday: newCardsToday, totalDueToday: totalDueToday)
    }

    private static func countNewCards(db: OpaquePointer?, from start: Date, to end: Date) -> Int {
        let sql = """
        SELECT COUNT(DISTINCT r.cid)
        FROM revlog r
        LEFT JOIN cards c ON c.id = r.cid
        LEFT JOIN decks d ON d.id = c.did LEFT JOIN decks o ON o.id = c.odid
        WHERE r.id >= ? AND r.id <= ? AND r.type = 0 AND \(deckScopeSQL)
          AND NOT EXISTS (SELECT 1 FROM revlog prev WHERE prev.cid = r.cid AND prev.id < ?)
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        let startMs = Int64(start.timeIntervalSince1970 * 1000)
        let endMs = Int64(end.timeIntervalSince1970 * 1000)
        sqlite3_bind_int64(stmt, 1, startMs)
        sqlite3_bind_int64(stmt, 2, endMs)
        sqlite3_bind_int64(stmt, 3, startMs)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private static func collectionDay(db: OpaquePointer?, studyDay: Date, calendar: Calendar, rollover: Int) -> Int? {
        var root: OpaquePointer?
        defer { sqlite3_finalize(root) }
        guard sqlite3_prepare_v2(db, "SELECT crt FROM col LIMIT 1", -1, &root, nil) == SQLITE_OK,
              sqlite3_step(root) == SQLITE_ROW else { return nil }
        let creation = Date(timeIntervalSince1970: Double(sqlite3_column_int64(root, 0)))
        let midnight = calendar.startOfDay(for: creation)
        let cutoff = calendar.date(bySettingHour: rollover, minute: 0, second: 0, of: midnight) ?? midnight
        let anchor = creation < cutoff ? calendar.date(byAdding: .day, value: -1, to: midnight) ?? midnight : midnight
        return calendar.dateComponents([.day], from: anchor, to: studyDay).day.flatMap { $0 >= 0 ? $0 : nil }
    }

    private static func dueEstimate(db: OpaquePointer?, studyDay: Date, nextCutoff: Date,
                                    calendar: Calendar, rollover: Int) -> Int? {
        guard let collectionDay = collectionDay(db: db, studyDay: studyDay, calendar: calendar, rollover: rollover) else { return nil }
        let sql = """
        SELECT d.name, COUNT(*) FROM cards c LEFT JOIN decks d ON d.id = c.did LEFT JOIN decks o ON o.id = c.odid
        WHERE \(deckScopeSQL) AND ((c.queue IN (2,3) AND (CASE WHEN c.odid > 0 AND c.odue > 0 THEN c.odue ELSE c.due END) <= ?)
           OR (c.queue IN (1,4) AND c.due < ?))
        GROUP BY d.id
        """
        var rows: OpaquePointer?
        defer { sqlite3_finalize(rows) }
        guard sqlite3_prepare_v2(db, sql, -1, &rows, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(rows, 1, Int64(collectionDay))
        sqlite3_bind_int64(rows, 2, Int64(nextCutoff.timeIntervalSince1970))
        var sum = 0
        while true {
            let status = sqlite3_step(rows)
            if status == SQLITE_DONE { return sum }
            guard status == SQLITE_ROW else { return nil }
            sum += Int(sqlite3_column_int64(rows, 1))
        }
    }

    private static func forecast(db: OpaquePointer?, day: Date, calendar: Calendar, rollover: Int) -> [AnkiForecastDay]? {
        guard let anchor = collectionDay(db: db, studyDay: day, calendar: calendar, rollover: rollover) else { return nil }
        let dates = (0..<30).compactMap { calendar.date(byAdding: .day, value: $0, to: day) }
        var chart = dates.map { AnkiForecastDay(date: $0) }
        guard chart.count == 30,
              let nextEnd = calendar.date(byAdding: .day, value: 30, to: day),
              let cutoff = calendar.date(bySettingHour: rollover, minute: 0, second: 0, of: nextEnd) else { return nil }
        let query = """
        SELECT queue, CASE WHEN queue = 2 AND odid > 0 AND odue > 0 THEN odue ELSE due END AS scheduled, COUNT(*)
        FROM cards c LEFT JOIN decks d ON d.id = c.did LEFT JOIN decks o ON o.id = c.odid
        WHERE \(deckScopeSQL) AND ((queue IN (2,3) AND (CASE WHEN queue = 2 AND odid > 0 AND odue > 0 THEN odue ELSE due END) < ?)
           OR (queue IN (1,4) AND due < ?))
        GROUP BY queue, scheduled
        """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(statement, 1, Int64(anchor + chart.count))
        sqlite3_bind_int64(statement, 2, Int64(cutoff.timeIntervalSince1970))
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return chart }
            guard status == SQLITE_ROW else { return nil }
            let queue = sqlite3_column_int(statement, 0)
            let due = sqlite3_column_int64(statement, 1)
            let count = Int(sqlite3_column_int64(statement, 2))
            let offset: Int
            if queue == 1 || queue == 4 {
                let date = Date(timeIntervalSince1970: Double(due))
                let midnight = calendar.startOfDay(for: date)
                let start = calendar.date(bySettingHour: rollover, minute: 0, second: 0, of: date) ?? midnight
                let reviewDate = date < start ? calendar.date(byAdding: .day, value: -1, to: midnight) ?? midnight : midnight
                offset = max(0, calendar.dateComponents([.day], from: day, to: reviewDate).day ?? 0)
            } else { offset = max(0, Int(due) - anchor) }
            if chart.indices.contains(offset) {
                if queue == 2 { chart[offset].reviews += count }
                else { chart[offset].learning += count }
            }
        }
    }

    private static func lifetimeTime(db: OpaquePointer?, through now: Date) -> Double? {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = """
        SELECT COALESCE(SUM(r.time), 0) FROM revlog r JOIN cards c ON c.id = r.cid
        LEFT JOIN decks d ON d.id = c.did LEFT JOIN decks o ON o.id = c.odid
        WHERE r.id <= ? AND r.type IN (0,1,2,3) AND r.ease BETWEEN 1 AND 4 AND r.time > 0 AND \(deckScopeSQL)
        """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(statement, 1, Int64(now.timeIntervalSince1970 * 1000))
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return Double(sqlite3_column_int64(statement, 0)) / 1000
    }

    private static func json(_ path: URL) -> [String: Any] {
        guard let bytes = try? Data(contentsOf: path), let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return [:] }
        return object
    }

    private static func loadRollover(db: OpaquePointer?) -> Int {
        let queries = ["SELECT val FROM config WHERE key = 'rollover'", "SELECT conf FROM col LIMIT 1"]
        for query in queries {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_ROW, let pointer = sqlite3_column_blob(statement, 0) else { continue }
            let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 0)))
            if let value = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? Int, (0...23).contains(value) { return value }
            if let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let value = config["rollover"] as? Int, (0...23).contains(value) { return value }
        }
        return 4
    }
}
#endif
