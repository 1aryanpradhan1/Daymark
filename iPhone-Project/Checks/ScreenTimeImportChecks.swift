import Foundation

@main
enum ScreenTimeImportChecks {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 23, minute: 54))!
        let now = start.addingTimeInterval(3600)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let phone = "11112222-AAAA-3333-BBBB-444455556666"
        let other = "00012222-AAAA-3333-BBBB-444455556666"
        let instagram = "com.burbn.instagram"
        let safari = "com.apple.mobilesafari"
        let first = event(instagram, start, true)
        let browserStart = event(safari, start.addingTimeInterval(660), true)
        let browserEnd = event(safari, start.addingTimeInterval(780), false)
        for name in ["local", "remote/" + phone, "remote/" + other, "remote/" + phone + "/tombstone"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try newSegment([browserStart, first, first, browserEnd], corrupt: false)
            .write(to: root.appendingPathComponent("remote/\(phone)/20261124"))
        try newSegment([first], corrupt: true).write(to: root.appendingPathComponent("remote/\(phone)/20261125"))
        try oldSegment([event(safari, start, true), event(safari, start.addingTimeInterval(80), false)])
            .write(to: root.appendingPathComponent("remote/\(other)/20261124"))
        try newSegment([first, browserEnd], corrupt: false).write(to: root.appendingPathComponent("local/20261124"))
        try newSegment([event("com.reddit.Reddit", now, true)], corrupt: false)
            .write(to: root.appendingPathComponent("remote/\(phone)/tombstone/1"))
        let initial = try ScreenTimeImport.read(source: root, selected: nil, now: now)
        precondition(initial.devices.count == 2 && initial.sessions.isEmpty)
        let imported = try ScreenTimeImport.read(source: root, selected: phone, now: now)
        precondition(imported.skippedFiles == 1)
        precondition(imported.sessions.count == 2 && imported.devices.first?.recentApps == ["Safari", "Instagram"])
        precondition(imported.sessions[0].start == start && imported.sessions[0].end == start.addingTimeInterval(660))
        let versionOne = try ScreenTimeImport.read(source: root, selected: other, now: now)
        precondition(versionOne.sessions.count == 1 && versionOne.sessions[0].end == start.addingTimeInterval(80))

        var archive = PhoneFocusArchive(deviceID: phone)
        archive.merge(imported.sessions, now: now)
        archive.merge(imported.sessions, now: now)
        precondition(archive.sessions.count == 2)
        // An earlier explicit stop can arrive on a later sync. Update that session in place.
        var corrected = imported.sessions
        corrected[0] = .init(start: start, end: start.addingTimeInterval(540), identity: corrected[0].identity)
        archive.merge(corrected, now: now)
        precondition(archive.sessions.count == 2)
        var state = WorkspaceState()
        state.phoneArchive = archive
        state.phoneSourceID = phone
        state.phoneImportEnabled = true
        let desktop = ActivityIdentity(app: "Pages", bundle: "com.apple.iWork.Pages", host: nil)
        for bucket in ActivityClock.split(from: start, to: start.addingTimeInterval(1200), identity: desktop, calendar: calendar) {
            state.addActivity(bucket)
        }
        let midnight = calendar.startOfDay(for: now)
        let next = state.dailyActivity(midnight, calendar: calendar)
        precondition(next.filter { $0.origin == .iPhone }.reduce(0) { $0 + $1.seconds } == 300)
        precondition(next.filter { $0.origin == .mac }.reduce(0) { $0 + $1.seconds } == 840)
        precondition(FocusDayActivity(state: state, date: midnight, calendar: calendar).total == 1140)
        let day = ScreenTimeDay(state: state, date: midnight, calendar: calendar)
        precondition(day.view(for: nil).summary.total == 1140)
        precondition(day.view(for: .iPhone).summary.total == 300)
        precondition(day.view(for: .mac).summary.total == 840)
        precondition(day.view(for: nil).hourlyRows[midnight]?.count == 3)
        precondition(day.view(for: .iPhone).rows.allSatisfy { $0.device == .iPhone })
        precondition(day.view(for: nil).bars.reduce(0) { $0 + $1.minutes } == 19)
        precondition(state.share(now: now).activities.values.allSatisfy { $0.origin == .mac })
        let encoded = try JSONEncoder().encode(state)
        var decoded = try JSONDecoder().decode(WorkspaceState.self, from: encoded)
        precondition(decoded.dailyActivity(midnight, calendar: calendar).count == next.count)
        decoded.phoneImportEnabled = false
        precondition(decoded.dailyActivity(midnight, calendar: calendar).allSatisfy { $0.origin == .mac })
        let base = calendar.startOfDay(for: now)
        let captured = try [
            PhoneUsageEvent(time: base, kind: .opened, label: "Safari"),
            PhoneUsageEvent(time: base.addingTimeInterval(60), kind: .site, label: "nyusom.brightspace.com"),
            PhoneUsageEvent(time: base.addingTimeInterval(120), kind: .site, label: "reddit.com"),
            PhoneUsageEvent(time: base.addingTimeInterval(180), kind: .opened, label: "Instagram"),
            PhoneUsageEvent(time: base.addingTimeInterval(181), kind: .closed, label: "Safari"),
            PhoneUsageEvent(time: base.addingTimeInterval(240), kind: .closed, label: "Instagram")
        ]
        let safe = PhoneUsageEvent.recent(captured + captured.reversed(), now: now)
        precondition(safe.count == 6)
        precondition((try? PhoneUsageEvent(time: base, kind: .site, label: "https://reddit.com/comments/a")) == nil)
        var paired = state
        paired.phoneImportEnabled = true
        paired.pairedPhoneEvents = [UUID(): safe]
        let phoneBuckets = paired.dailyActivity(base, calendar: calendar).filter { $0.origin == .iPhone }
        precondition(phoneBuckets.reduce(0.0) { $0 + $1.seconds } == 240)
        precondition(phoneBuckets.contains { $0.identity.host == "reddit.com" && $0.seconds == 60 })
        precondition(phoneBuckets.contains { $0.identity.host == "nyusom.brightspace.com" && $0.seconds == 60 })
        precondition(phoneBuckets.contains { $0.identity.app == "Instagram" && $0.seconds == 60 })
        let capture = PhoneUsageTransfer(device: UUID(), sent: now, events: safe)
        let packet = try JSONEncoder().encode(capture)
        let copy = try JSONDecoder().decode(PhoneUsageTransfer.self, from: packet)
        precondition(copy.device == capture.device && copy.events == capture.events)
        print("Passed SEGB v1 and v2, CRC checks, remote selection, late corrections, hourly attribution, persistence, and local-only iPhone imports.")
    }

    private static func event(_ app: String, _ at: Date, _ focused: Bool) -> (Date, Data) {
        var payload = Data([24, focused ? 1 : 0, 33])
        append(at.timeIntervalSinceReferenceDate.bitPattern, to: &payload)
        let name = Array(app.utf8)
        payload.append(contentsOf: [50, UInt8(name.count)])
        payload.append(contentsOf: name)
        return (at, payload)
    }

    private static func newSegment(_ events: [(Date, Data)], corrupt: Bool) -> Data {
        var output = Data("SEGB".utf8)
        append(UInt32(events.count), to: &output)
        output.append(Data(repeating: 0, count: 24))
        var trailer = Data()
        for (time, payload) in events {
            var crc = UInt32.max
            for byte in payload {
                crc ^= UInt32(byte)
                for _ in 0..<8 {
                    let polynomial: UInt32 = crc & 1 == 1 ? 0xedb88320 : 0
                    crc = (crc >> 1) ^ polynomial
                }
            }
            crc ^= UInt32.max
            append(corrupt ? crc ^ 1 : crc, to: &output)
            append(UInt32(0), to: &output)
            output.append(payload)
            append(UInt32(output.count - 32), to: &trailer)
            append(UInt32(1), to: &trailer)
            append(time.timeIntervalSinceReferenceDate.bitPattern, to: &trailer)
            while output.count % 4 != 0 { output.append(0) }
        }
        output.append(trailer)
        return output
    }

    private static func oldSegment(_ events: [(Date, Data)]) -> Data {
        var output = Data(repeating: 0, count: 52)
        output.append(contentsOf: "SEGB".utf8)
        for (time, payload) in events {
            append(UInt32(payload.count), to: &output)
            append(UInt32(1), to: &output)
            append(time.timeIntervalSinceReferenceDate.bitPattern, to: &output)
            output.append(Data(repeating: 0, count: 16))
            output.append(payload)
            while output.count % 8 != 0 { output.append(0) }
        }
        var length = Data()
        append(UInt32(output.count), to: &length)
        output.replaceSubrange(0..<4, with: length)
        return output
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to bytes: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }
}
