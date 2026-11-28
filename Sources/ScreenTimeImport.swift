import Foundation

#if os(macOS)

// SEGB/App.InFocus format adapted from SonyCore's biome-screentime-exporter (MIT).
// The license is packaged in Resources/SonyCore-Biome-LICENSE.txt.
enum ScreenTimeImport {
    struct Device: Identifiable, Equatable, Sendable {
        let id: String
        let latest: Date?
        let lastModified: Date?
        let recentApps: [String]
        var label: String { "Device " + String(id.replacingOccurrences(of: "-", with: "").prefix(8)).uppercased() }
        var lastPushed: Date? { [latest, lastModified].compactMap { $0 }.max() }
    }

    struct Result: Sendable {
        let devices: [Device]
        let sessions: [PhoneFocusSession]
        let skippedFiles: Int
    }

    enum ImportError: LocalizedError {
        case incompatible
        var errorDescription: String? { "Daymark could not recognize the Screen Time file format." }
    }

    private struct Event: Hashable {
        let time: Date
        let bundle: String
        let entered: Bool
    }

    static var source: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Biome/streams/restricted/App.InFocus", isDirectory: true)
    }

    static func read(source: URL = source, selected: String?, now: Date = .now) throws -> Result {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let roots = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        guard let remote = roots.first(where: { $0.lastPathComponent == "remote" }) else {
            return .init(devices: [], sessions: [], skippedFiles: 0)
        }
        let deviceFolders = try fm.contentsOfDirectory(at: remote, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        let cutoff = now.addingTimeInterval(-90 * 86_400 - 4 * 3600)
        var devices: [Device] = []
        var selectedSessions: [PhoneFocusSession] = []
        var skipped = 0
        for folder in deviceFolders {
            let id = folder.lastPathComponent
            guard id.count >= 8, id.count <= 80,
                  id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }),
                  let properties = try? folder.resourceValues(forKeys: keys),
                  properties.isDirectory == true, properties.isSymbolicLink != true else { continue }
            let files = try segmentFiles(in: folder, properties: keys)
            let lastModified = files.compactMap {
                try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }.max()
            // Read full history for the chosen device. Other device previews use only the latest segments.
            let scanned = id == selected ? files[...] : files.suffix(8)
            var events: [Event] = []
            for file in scanned {
                do {
                    let data = try Data(contentsOf: file)
                    events += try readEvents(data).filter { $0.time >= cutoff && $0.time <= now }
                } catch is ImportError {
                    skipped += 1
                } catch {
                    if (error as NSError).code == NSFileReadNoSuchFileError { continue }
                    throw error
                }
            }
            let ordered = Set(events).sorted { left, right in
                if left.time != right.time { return left.time < right.time }
                if left.entered != right.entered { return !left.entered }
                return left.bundle < right.bundle
            }
            var recent: [String] = []
            for event in ordered.reversed() where event.entered && !isSystemBundle(event.bundle) {
                let name = appName(event.bundle)
                if !recent.contains(name) { recent.append(name) }
                if recent.count == 4 { break }
            }
            devices.append(.init(id: id, latest: ordered.last?.time, lastModified: lastModified, recentApps: recent))
            if id == selected { selectedSessions = sessions(ordered) }
        }
        return .init(devices: devices.sorted {
            let left = $0.latest ?? .distantPast
            let right = $1.latest ?? .distantPast
            return left == right ? $0.id < $1.id : left > right
        }, sessions: selectedSessions, skippedFiles: skipped)
    }

    private static func segmentFiles(in root: URL, properties: Set<URLResourceKey>) throws -> [URL] {
        var problem: Error?
        guard let contents = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(properties),
            options: .skipsHiddenFiles, errorHandler: { _, error in problem = error; return false }) else { return [] }
        var files: [(UInt64, URL)] = []
        for case let url as URL in contents {
            let name = url.lastPathComponent
            if name == "tombstone" { contents.skipDescendants(); continue }
            guard name.utf8.allSatisfy({ (48...57).contains($0) }), let timestamp = UInt64(name),
                  let values = try? url.resourceValues(forKeys: properties),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  (values.fileSize ?? Int.max) <= 64 * 1024 * 1024 else { continue }
            files.append((timestamp, url))
        }
        if let problem { throw problem }
        return files.sorted { $0.0 < $1.0 }.map(\.1)
    }

    private static let systemApps: Set<String> = [
        "com.apple.springboard.stand-by", "com.apple.loginwindow", "com.apple.ScreenSaver.Engine",
        "com.apple.springboard", "com.apple.springboard.today-view", "com.apple.springboard.home-screen",
        "com.apple.springboard.spotlight", "com.apple.control-center", "com.apple.notificationcenterui",
        "com.apple.InCallService", "com.apple.Siri", "com.apple.lockscreen"
    ]

    private static func isSystemBundle(_ bundle: String) -> Bool {
        let lower = bundle.lowercased()
        if systemApps.contains(bundle) || systemApps.contains(where: { $0.lowercased() == lower }) { return true }
        return lower.hasPrefix("com.apple.springboard.")
    }

    private static func sessions(_ events: [Event]) -> [PhoneFocusSession] {
        var active: Event?
        var result: [PhoneFocusSession] = []
        for event in events {
            guard let current = active else {
                if event.entered { active = event }
                continue
            }
            if event.entered == (event.bundle == current.bundle) { continue }
            let length = event.time.timeIntervalSince(current.time)
            if (1...14_400).contains(length) && !isSystemBundle(current.bundle) {
                result.append(.init(start: current.time, end: event.time,
                                    identity: .init(app: appName(current.bundle), bundle: current.bundle, host: nil)))
            }
            active = event.entered ? event : nil
        }
        return result
    }

    private static func appName(_ bundle: String) -> String {
        let name = bundle.lowercased()
        switch name {
        case "app.daymark.personalhealth": return "Daymark"
        case "com.apple.mobilesafari": return "Safari"
        case "com.apple.mobilesms": return "Messages"
        case "com.apple.mobilephone": return "Phone"
        case "com.apple.mobilemail": return "Mail"
        case "com.apple.mobilecal": return "Calendar"
        case "com.apple.mobilenotes": return "Notes"
        case "com.apple.mobileslideshow": return "Photos"
        case "com.apple.camera": return "Camera"
        case "com.apple.mobiletimer": return "Clock"
        case "com.apple.findmy": return "Find My"
        case "com.apple.maps": return "Maps"
        case "com.apple.weather": return "Weather"
        case "com.apple.health": return "Health"
        case "com.apple.fitness": return "Fitness"
        case "com.apple.appstore": return "App Store"
        case "com.apple.shortcuts": return "Shortcuts"
        case "com.apple.podcasts": return "Podcasts"
        case "com.apple.music": return "Music"
        case "com.apple.preferences": return "Settings"
        case "com.burbn.instagram": return "Instagram"
        case "com.reddit.reddit": return "Reddit"
        case "com.google.ios.youtube": return "YouTube"
        case "com.google.docs": return "Google Docs"
        case "com.google.chrome.ios": return "Chrome"
        case "com.google.gmail": return "Gmail"
        case "com.zhiliaoapp.musically": return "TikTok"
        case "com.toyopagroup.picaboo": return "Snapchat"
        case "com.atebits.tweetie2": return "X"
        case "com.facebook.facebook": return "Facebook"
        case "com.burbn.barcelona": return "Threads"
        case "com.linkedin.linkedin": return "LinkedIn"
        case "com.openai.chat": return "ChatGPT"
        case "com.anthropic.claude": return "Claude"
        case "com.microsoft.office.outlook": return "Outlook"
        case "com.spotify.client": return "Spotify"
        case "com.tinyspeck.chatlyio": return "Slack"
        case "notion.id", "com.notion.id": return "Notion"
        case "com.hammerandchisel.discord", "com.discord": return "Discord"
        case "org.zotero.ios": return "Zotero"
        case "com.instructure.icanvas": return "Canvas Student"
        case _ where name.contains("ankimobile"): return "Anki"
        case _ where name.contains("brightspace") || name.hasPrefix("com.d2l."): return "Brightspace"
        case _ where name.contains("amboss"): return "AMBOSS"
        default:
            let raw = bundle.split(separator: ".").last.map(String.init) ?? bundle
            return raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    private static let magic: [UInt8] = [0x53, 0x45, 0x47, 0x42]

    private static func readEvents(_ data: Data) throws -> [Event] {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard raw.count >= 32 else { return [] }
            func int32(_ index: Int) -> Int { Int(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: index, as: Int32.self))) }
            func double(_ index: Int) -> Double {
                Double(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: index, as: UInt64.self)))
            }
            var output: [Event] = []
            if raw.prefix(4).elementsEqual(magic) {
                let count = int32(4)
                guard count >= 0, count <= (raw.count - 32) / 16 else { throw ImportError.incompatible }
                let trailer = raw.count - count * 16
                let records = (0..<count).map { trailer + $0 * 16 }.filter { int32($0) > 0 }.sorted { int32($0) < int32($1) }
                var start = 32
                var live = 0
                var invalid = 0
                for record in records {
                    let end = 32 + int32(record)
                    guard end <= trailer, end - start >= 8 else { throw ImportError.incompatible }
                    if int32(record + 4) == 1 {
                        live += 1
                        let payload = UnsafeRawBufferPointer(rebasing: raw[(start + 8)..<end])
                        let crc = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: start, as: UInt32.self))
                        if crc32(payload) == crc {
                            if let item = event(payload, time: double(record + 8)) { output.append(item) }
                        } else { invalid += 1 }
                    }
                    start = (end + 3) & ~3
                }
                if invalid > max(3, live / 20) || (live > 0 && invalid == live) { throw ImportError.incompatible }
            } else if raw.count >= 56 && raw[52..<56].elementsEqual(magic) {
                let limit = min(int32(0), raw.count)
                var start = 56
                while start + 32 <= limit {
                    let length = int32(start)
                    guard length > 0 else { break }
                    let end = start + 32 + length
                    guard end <= limit else { throw ImportError.incompatible }
                    let payload = UnsafeRawBufferPointer(rebasing: raw[(start + 32)..<end])
                    if int32(start + 4) == 1, let item = event(payload, time: double(start + 8)) { output.append(item) }
                    start = (end + 7) & ~7
                }
            } else {
                throw ImportError.incompatible
            }
            return output
        }
    }

    private static func event(_ data: UnsafeRawBufferPointer, time fallback: Double) -> Event? {
        var cursor = 0
        var flag: UInt64?
        var stamp: Double?
        var bundle: String?
        func varint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard cursor < data.count else { return nil }
                let byte = data[cursor]
                cursor += 1
                guard shift < 63 || byte <= 1 else { return nil }
                value |= UInt64(byte & 0x7f) << shift
                if byte < 128 { return value }
            }
            return nil
        }
        while cursor < data.count {
            guard let tag = varint(), tag >> 3 != 0 else { return nil }
            let field = tag >> 3
            switch tag & 7 {
            case 0:
                guard let value = varint() else { return nil }
                if field == 3 && flag == nil { flag = value }
            case 1:
                guard data.count - cursor >= 8 else { return nil }
                if field == 4 && stamp == nil {
                    stamp = Double(bitPattern: UInt64(littleEndian: data.loadUnaligned(fromByteOffset: cursor, as: UInt64.self)))
                }
                cursor += 8
            case 2:
                guard let size = varint(), size <= UInt64(data.count - cursor) else { return nil }
                let end = cursor + Int(size)
                if field == 6, bundle == nil, size <= 512 {
                    let name = String(bytes: data[cursor..<end], encoding: .utf8)
                    if let name, name.utf8.count > 2, name.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) { bundle = name }
                }
                cursor = end
            case 5:
                guard data.count - cursor >= 4 else { return nil }
                cursor += 4
            default: return nil
            }
        }
        let time = stamp ?? fallback
        guard let bundle, let flag, flag <= 1, time.isFinite, (4.0e8...1.6e9).contains(time) else { return nil }
        return .init(time: Date(timeIntervalSinceReferenceDate: time), bundle: bundle, entered: flag == 1)
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        (0..<8).reduce(UInt32(value)) { crc, _ in (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
    }

    private static func crc32(_ data: UnsafeRawBufferPointer) -> UInt32 {
        data.reduce(UInt32.max) { crc, byte in
            (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 255)]
        } ^ UInt32.max
    }
}
#endif
