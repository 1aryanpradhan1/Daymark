import Foundation
import SwiftUI

enum BriefingKind: String, CaseIterable, Identifiable {
    case insights, research
    var id: Self { self }
    var title: String { self == .insights ? "Nightly insights" : "Daily research" }
}

struct BriefingEntry: Codable, Identifiable {
    let date: Date
    let kindKey: String
    let body: String
    var id: String { "\(kindKey)-\(date.timeIntervalSince1970)" }

    var links: [BriefingLink] { BriefingLink.extract(from: body) }
}

struct BriefingLink: Identifiable {
    let title: String
    let url: URL
    var id: String { url.absoluteString }

    static func extract(from text: String) -> [Self] {
        var found: [Self] = []
        let ns = text as NSString
        let span = NSRange(location: 0, length: ns.length)
        let regex = try? NSRegularExpression(pattern: #"\[([^\]\r\n]+)\]\((https?://[^\s]+?)\)"#)
        for m in regex?.matches(in: text, range: span) ?? [] {
            let value = ns.substring(with: m.range(at: 2))
            if let url = URL(string: value), url.host != nil {
                found.append(Self(title: ns.substring(with: m.range(at: 1)), url: url))
            }
        }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for m in detector?.matches(in: text, range: span) ?? [] {
            if let url = m.url, ["http", "https"].contains(url.scheme ?? ""), url.host != nil {
                found.append(Self(title: url.host ?? url.absoluteString, url: url))
            }
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0.id.trimmingCharacters(in: CharacterSet(charactersIn: ".)"))).inserted }
    }
}

enum BriefingRow: Equatable {
    case heading(String), bullet(String), numbered(String, String), paragraph(String)

    static func parse(_ markdown: String) -> [Self] {
        markdown.split(whereSeparator: \.isNewline).compactMap { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            if let marker = text.firstIndex(of: " "), text[..<marker].count <= 6,
               text[..<marker].allSatisfy({ $0 == "#" }) {
                return .heading(String(text[text.index(after: marker)...]))
            }
            if ["- ", "* ", "+ "].contains(where: { text.hasPrefix($0) }) {
                return .bullet(String(text.dropFirst(2)))
            }
            if let marker = text.range(of: ". "), !text[..<marker.lowerBound].isEmpty,
               text[..<marker.lowerBound].allSatisfy(\.isNumber) {
                return .numbered(String(text[..<marker.upperBound]).trimmingCharacters(in: .whitespaces),
                                 String(text[marker.upperBound...]))
            }
            return .paragraph(text)
        }
    }
}

struct DailyResearchReport: Codable, Equatable, Sendable {
    let report_date: String
    let items: [Paper]

    struct Paper: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let section: String
        let title: String
        let summary: String
        let source_url: String
        let source_title: String
        let source_type: String?
        let evidence_note: String?
        let published_date: String?

        var url: URL? {
            guard let url = URL(string: source_url), ["http", "https"].contains(url.scheme ?? ""),
                  url.host != nil else { return nil }
            return url
        }
    }
}

@MainActor
final class BriefingStore: ObservableObject {
    @Published private(set) var items: [BriefingEntry] = DaymarkLocal.load([BriefingEntry].self, file: "briefings.json") ?? []
    @Published private(set) var scheduledTips: String?
    @Published private(set) var scheduledTipsByDate: [String: String] = DaymarkLocal.load([String: String].self, file: "synced-tips.json") ?? [:]
    @Published private(set) var scheduledResearch: DailyResearchReport?
    @Published private(set) var scheduledResearchByDate: [String: DailyResearchReport] = DaymarkLocal.load([String: DailyResearchReport].self, file: "synced-research.json") ?? [:]
    @Published private(set) var message: String?
    @Published private(set) var folderName: String?
    private var folder: URL?
    private let file = "briefings.json"

    init() {
        scheduledResearch = scheduledResearchByDate.keys.sorted(by: >).first.flatMap { scheduledResearchByDate[$0] }
        if let bookmark = UserDefaults.standard.data(forKey: "daymark.briefingFolder") {
            var stale = false
            #if os(macOS)
            folder = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
            #else
            folder = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            #endif
            folderName = folder?.lastPathComponent
        } else if !UserDefaults.standard.bool(forKey: "daymark.briefingFolderDisconnected") {
            #if os(macOS)
            let inbox = WorkspaceFile.defaultURL().deletingLastPathComponent().appendingPathComponent("Briefing Inbox", isDirectory: true)
            if (try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)) != nil {
                folder = inbox
                folderName = inbox.lastPathComponent
            }
            #endif
        }
    }

    var folderPath: String? { folder?.path }

    func selectFolder(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            #if os(macOS)
            let flags: URL.BookmarkCreationOptions = [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
            #else
            let flags: URL.BookmarkCreationOptions = []
            #endif
            let bookmark = try url.bookmarkData(options: flags, includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(bookmark, forKey: "daymark.briefingFolder")
            folder = url
            folderName = url.lastPathComponent
            UserDefaults.standard.removeObject(forKey: "daymark.briefingFolderDisconnected")
            message = nil
            scan()
        } catch {
            message = "Daymark couldn’t remember this folder. You can still paste updates."
        }
    }

    func clearFolder() {
        folder = nil
        folderName = nil
        message = nil
        UserDefaults.standard.removeObject(forKey: "daymark.briefingFolder")
        UserDefaults.standard.set(true, forKey: "daymark.briefingFolderDisconnected")
    }

    private static var reportCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    var reportDate: Date { Self.reportCalendar.startOfDay(for: .now) }

    func today(_ kind: BriefingKind) -> BriefingEntry? {
        entry(kind, for: reportDate)
    }

    func entry(_ kind: BriefingKind, for date: Date) -> BriefingEntry? {
        let dateKey = Self.dateKey(date, calendar: .current)
        return items.first {
            $0.kindKey == kind.rawValue && Self.dateKey($0.date, calendar: .current) == dateKey
        }
    }

    func tips(for date: Date) -> String? {
        let key = Self.dateKey(date, calendar: .current)
        if let scheduled = scheduledTipsByDate[key] { return scheduled }
        return entry(.insights, for: date)?.body
    }

    func researchReport(for date: Date) -> DailyResearchReport? {
        let key = Self.dateKey(date, calendar: .current)
        return scheduledResearchByDate[key]
    }

    var latestResearchDate: Date? {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.dateFormat = "yyyy-MM-dd"
        let scheduledLatest = scheduledResearch.flatMap { fmt.date(from: $0.report_date) }
        let entryLatest = latest(.research)?.date
        switch (scheduledLatest, entryLatest) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    func latest(_ kind: BriefingKind) -> BriefingEntry? {
        items.first { $0.kindKey == kind.rawValue }
    }

    private static func dateKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func mergeSynced(tips: [String: String]?, research: [String: DailyResearchReport]?) {
        var tipsChanged = false
        if let tips {
            var next = scheduledTipsByDate
            for (k, v) in tips where !v.isEmpty && next[k] != v {
                next[k] = v
                tipsChanged = true
            }
            if tipsChanged {
                scheduledTipsByDate = next
                try? DaymarkLocal.store(next, file: "synced-tips.json")
            }
        }
        var researchChanged = false
        if let research {
            var next = scheduledResearchByDate
            for (k, v) in research where next[k] != v {
                next[k] = v
                researchChanged = true
            }
            if researchChanged {
                scheduledResearchByDate = next
                scheduledResearch = next.keys.sorted(by: >).first.flatMap { next[$0] }
                try? DaymarkLocal.store(next, file: "synced-research.json")
            }
        }
    }

    private func scanScheduledOutputs() {
        #if os(macOS)
        let date = Self.dateKey(reportDate, calendar: Self.reportCalendar)
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Codex")
        let tipsFolder = root.appendingPathComponent("2026-11-20/new-chat-2/outputs/tips", isDirectory: true)
        let researchFolder = root.appendingPathComponent("2026-11-22/new-chat/outputs/research", isDirectory: true)
        let tipsByDate = Self.allScheduledTips(in: tipsFolder)
        let researchByDate = Self.allScheduledResearch(in: researchFolder)
        let matchingTips = tipsByDate[date]
        let latestReport = researchByDate.keys.sorted(by: >).first.flatMap { researchByDate[$0] }
        if scheduledTipsByDate != tipsByDate { scheduledTipsByDate = tipsByDate }
        if scheduledResearchByDate != researchByDate { scheduledResearchByDate = researchByDate }
        if scheduledTips != matchingTips { scheduledTips = matchingTips }
        if scheduledResearch != latestReport { scheduledResearch = latestReport }
        #endif
    }

    static func allScheduledTips(in folder: URL) -> [String: String] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: .skipsHiddenFiles
        )) ?? []
        var result: [String: String] = [:]
        for url in files where url.pathExtension == "md" {
            let date = url.deletingPathExtension().lastPathComponent
            guard parseFilename(date + "-insights") != nil,
                  let data = scheduledFile(url),
                  let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { continue }
            result[date] = text
        }
        return result
    }

    static func allScheduledResearch(in folder: URL) -> [String: DailyResearchReport] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: .skipsHiddenFiles
        )) ?? []
        let decoder = JSONDecoder()
        var result: [String: DailyResearchReport] = [:]
        for url in files where url.pathExtension == "json" {
            let date = url.deletingPathExtension().lastPathComponent
            guard parseFilename(date + "-research") != nil,
                  let data = scheduledFile(url),
                  let report = try? decoder.decode(DailyResearchReport.self, from: data),
                  report.report_date == date else { continue }
            result[date] = report
        }
        return result
    }

    static func latestScheduledResearch(in folder: URL) -> DailyResearchReport? {
        let all = allScheduledResearch(in: folder)
        return all.keys.sorted(by: >).first.flatMap { all[$0] }
    }

    private static func scheduledFile(_ url: URL) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) < 512_000 else { return nil }
        return try? Data(contentsOf: url)
    }

    func scan() {
        scanScheduledOutputs()
        guard let folder else { return }
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { message = "The briefing folder is unavailable."; return }
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard ["md", "txt"].contains(url.pathExtension.lowercased()),
                  let filename = Self.parseFilename(url.deletingPathExtension().lastPathComponent),
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  size.isRegularFile == true, (size.fileSize ?? .max) < 512_000,
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            save(text, date: filename.date, kind: filename.kind)
        }
    }

    static func parseFilename(_ name: String) -> (date: Date, kind: BriefingKind)? {
        guard name.count > 11, let kind = BriefingKind(rawValue: String(name.dropFirst(11))),
              name.dropFirst(10).first == "-" else { return nil }
        let dateText = String(name.prefix(10))
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.dateFormat = "yyyy-MM-dd"
        guard let date = fmt.date(from: dateText), fmt.string(from: date) == dateText else { return nil }
        return (Calendar.current.startOfDay(for: date), kind)
    }

    func save(_ value: String, date: Date, kind: BriefingKind) {
        let body = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, body.utf8.count < 512_000 else { return }
        let item = BriefingEntry(date: Calendar.current.startOfDay(for: date), kindKey: kind.rawValue, body: body)
        if items.first(where: { $0.id == item.id })?.body == item.body { return }
        var next = items.filter { $0.id != item.id }
        next.append(item)
        next.sort { $0.date > $1.date }
        do { try DaymarkLocal.store(next, file: file); items = next; message = nil }
        catch { message = "Daymark couldn’t save this briefing." }
    }
}

struct BriefingEditor: View {
    let kind: BriefingKind
    let save: (String, Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State var date: Date
    @State private var bodyText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add \(kind.title.lowercased())").font(.headline)
            DatePicker("Briefing date", selection: $date, displayedComponents: .date)
            TextEditor(text: $bodyText).frame(minHeight: 155)
                .accessibilityLabel("Paste the ChatGPT result here")
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.2)).allowsHitTesting(false))
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save briefing") { save(bodyText, date); dismiss() }
                    .buttonStyle(.borderedProminent)
                    .disabled(bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(idealWidth: 505)
    }
}

extension BriefingKind: Equatable {}
