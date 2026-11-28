import Foundation

struct PhoneUsageEvent: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case opened, closed, site, leftSite
    }

    enum InputError: LocalizedError {
        case invalidLabel
        var errorDescription: String? { "Enter an app name or an allowed website domain." }
    }

    let id: UUID
    let time: Date
    let kind: Kind
    let label: String

    init(id: UUID = UUID(), time: Date = .now, kind: Kind, label: String) throws {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.utf8.count <= 253,
              label.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw InputError.invalidLabel
        }
        if kind == .site || kind == .leftSite {
            guard Self.validHost(label) else { throw InputError.invalidLabel }
        }
        self.id = id
        self.time = time
        self.kind = kind
        self.label = label
    }

    private static func validHost(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count > 1 && parts.allSatisfy { part in
            !part.isEmpty && part.count <= 63 && part.first != "-" && part.last != "-" &&
            part.utf8.allSatisfy { (45...46).contains($0) || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
        }
    }

    static func recent(_ events: [Self], now: Date = .now) -> [Self] {
        let cutoff = now.addingTimeInterval(-14 * 86_400)
        var ids = Set<UUID>()
        return Array(events.filter {
            $0.time >= cutoff && $0.time <= now.addingTimeInterval(120) &&
            (try? Self(id: $0.id, time: $0.time, kind: $0.kind, label: $0.label)) == $0 &&
            ids.insert($0.id).inserted
        }.sorted {
            if $0.time != $1.time { return $0.time < $1.time }
            if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.id.uuidString < $1.id.uuidString
        }.suffix(2_400))
    }

    #if !DAYMARK_SAFARI_EXTENSION
    static func sessions(_ events: [Self], during day: DateInterval) -> [PhoneFocusSession] {
        let sorted = events.filter { $0.time >= day.start.addingTimeInterval(-14_400) &&
            $0.time <= day.end.addingTimeInterval(14_400) }
        var app: Self?
        var site: Self?
        var slices: [Self] = []
        var result: [PhoneFocusSession] = []

        func finish(_ app: Self, at end: Date, implicit: Bool = false) {
            let maxDuration: TimeInterval = implicit ? 120 : 14_400
            guard (1...maxDuration).contains(end.timeIntervalSince(app.time)), day.start < end, day.end > app.time else { return }
            let safari = app.label.caseInsensitiveCompare("Safari") == .orderedSame
            let bundle = safari ? "com.apple.mobilesafari" : "iphone.shortcut." + app.label.lowercased()
            var cursor = app.time
            var host = safari ? site?.label.lowercased() : nil
            func add(until boundary: Date) {
                let start = max(cursor, day.start)
                let stop = min(boundary, day.end)
                if stop > start {
                    result.append(.init(start: start, end: stop, identity: .init(app: app.label, bundle: bundle, host: host)))
                }
                cursor = boundary
            }
            if safari {
                for event in slices where event.time >= app.time && event.time < end {
                    if event.kind == .leftSite && host != event.label.lowercased() { continue }
                    let next = event.kind == .site ? event.label.lowercased() : nil
                    if next == host { continue }
                    add(until: event.time)
                    host = next
                }
            }
            add(until: end)
        }

        for event in sorted {
            switch event.kind {
            case .opened:
                if let current = app {
                    if current.label.caseInsensitiveCompare(event.label) == .orderedSame { continue }
                    finish(current, at: event.time, implicit: true)
                }
                app = event
                // An extension event can precede Safari’s app-open automation slightly.
                site = slices.last.flatMap { recent in
                    recent.kind == .site && event.time.timeIntervalSince(recent.time) <= 3 ? recent : nil
                }
                slices.removeAll(keepingCapacity: true)
            case .closed:
                if let current = app, current.label.caseInsensitiveCompare(event.label) == .orderedSame {
                    finish(current, at: event.time)
                    app = nil
                    site = nil
                    slices.removeAll(keepingCapacity: true)
                }
            case .site, .leftSite:
                slices.append(event)
            }
        }
        return result
    }
    #endif
}

struct PhoneUsageTransfer: Codable, Sendable {
    let device: UUID
    let sent: Date
    let events: [PhoneUsageEvent]
}

#if os(iOS) && !DAYMARK_SAFARI_EXTENSION
enum PhoneUsageInbox {
    static let group = "group.app.daymark.personalhealth"
    private static let defaultsKey = "daymark.phoneCaptureDevice"
    static var safariAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil
    }

    private static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "PhoneUsage", directoryHint: .isDirectory)
    }

    private static var safariDirectory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appending(path: "PhoneUsage", directoryHint: .isDirectory)
    }

    static func record(_ event: PhoneUsageEvent) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(event).write(to: directory.appending(path: event.id.uuidString + ".json"),
                                              options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    @MainActor static func snapshot() -> PhoneUsageTransfer? {
        let now = Date()
        let events = PhoneUsageEvent.recent([directory, safariDirectory].compactMap { $0 }.flatMap { folder in
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                                     options: [.skipsHiddenFiles])) ?? []
            return files.compactMap { url -> PhoneUsageEvent? in
                guard url.pathExtension == "json", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                      let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                      let size = values.fileSize, size <= 2_048 else { return nil }
                if let modified = values.contentModificationDate, now.timeIntervalSince(modified) > 15 * 86_400 {
                    try? FileManager.default.removeItem(at: url)
                    return nil
                }
                guard let bytes = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(PhoneUsageEvent.self, from: bytes)
            }
        }, now: now)
        return packet(events: events, now: now)
    }

    @MainActor static func packet(events: [PhoneUsageEvent], now: Date = .now) -> PhoneUsageTransfer? {
        guard !events.isEmpty else { return nil }
        let defaults = UserDefaults.standard
        let id = defaults.string(forKey: defaultsKey).flatMap(UUID.init(uuidString:)) ?? UUID()
        if defaults.string(forKey: defaultsKey) == nil { defaults.set(id.uuidString, forKey: defaultsKey) }
        return .init(device: id, sent: now, events: events)
    }
}
#endif
