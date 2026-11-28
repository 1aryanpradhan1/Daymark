import Foundation
import SwiftUI
#if os(macOS)
import AppKit
import CoreGraphics
#endif

@MainActor
final class FocusWorkspace: ObservableObject {
    @Published private(set) var state = WorkspaceState()
    @Published private(set) var tracking = false
    @Published private(set) var websiteTracking = false
    @Published var errorMessage: String?
    @Published private(set) var ankiPath = UserDefaults.standard.string(forKey: "daymark.ankiCollection")

    #if os(macOS)
    @Published private(set) var phoneDevices: [ScreenTimeImport.Device] = []
    @Published private(set) var phoneImportStatus: String?
    @Published private(set) var phoneImportRunning = false
    private var phoneImportToken = UUID()
    private var lastPhoneImportAttempt = Date.distantPast
    #endif

    private(set) var screenTimeRevision: UInt64 = 0
    private let file: URL
    private let persistenceQueue = DispatchQueue(label: "Daymark.workspace-storage", qos: .utility)
    private var safeToSave = true
    private var timer: Timer?
    private var lastPersist = Date()
    #if os(macOS)
    private var activationObserver: NSObjectProtocol?
    private var previousSample: (date: Date, identity: ActivityIdentity)?
    private var website: (bundle: String, host: String?)?
    private var websiteRequestActive = false
    private var lastWebsiteRequest = Date.distantPast
    private var lastAnkiSummaryRead = Date.distantPast
    private var readingAnkiSummary = false
    #endif

    init(url: URL = WorkspaceFile.defaultURL()) {
        file = url
        do { state = try WorkspaceFile.read(url) }
        catch {
            errorMessage = "Could not read the saved workspace. Daymark left the original file in place."
            safeToSave = false
        }
        #if os(macOS)
        websiteTracking = UserDefaults.standard.bool(forKey: "daymark.webActivity")
        if UserDefaults.standard.bool(forKey: "daymark.macActivity") { setTracking(true) }
        #endif
    }

    func setTracking(_ enabled: Bool) {
        #if os(macOS)
        guard enabled != tracking else { return }
        tracking = enabled
        UserDefaults.standard.set(enabled, forKey: "daymark.macActivity")
        timer?.invalidate()
        previousSample = nil
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        if enabled {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in Task { @MainActor in self?.sampleMac() } }
            let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.sampleMac() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            sampleMac()
        } else {
            timer = nil
            website = nil
            save()
        }
        #endif
    }

    func setWebsiteTracking(_ enabled: Bool) {
        #if os(macOS)
        websiteTracking = enabled
        UserDefaults.standard.set(enabled, forKey: "daymark.webActivity")
        website = nil
        previousSample = nil
        #endif
    }

    func classify(_ bucket: ActivityBucket) -> FocusKind { FocusClassification.classify(bucket.identity, rules: state.rules) }

    func setRule(_ rule: FocusKind, for activity: ActivityIdentity) {
        screenTimeRevision &+= 1
        state.rules[activity.key] = rule
        if state.ruleTimes == nil { state.ruleTimes = [:] }
        state.ruleTimes?[activity.key] = .now
        save()
    }

    func addManualBlock(title: String, kind: FocusKind, start: Date, end: Date) {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, end > start else { return }
        let block = ManualFocusBlock(title: cleaned, kind: kind, start: start, end: end)
        screenTimeRevision &+= 1
        if state.manualBlocks == nil { state.manualBlocks = [] }
        state.manualBlocks?.append(block)
        let ruleKey = "app:manual.\(block.id.uuidString)"
        state.rules[ruleKey] = kind.screenCategory
        if state.ruleTimes == nil { state.ruleTimes = [:] }
        state.ruleTimes?[ruleKey] = .now
        save()
    }

    func deleteManualBlock(_ id: UUID) {
        screenTimeRevision &+= 1
        state.manualBlocks?.removeAll { $0.id == id }
        let ruleKey = "app:manual.\(id.uuidString)"
        state.rules.removeValue(forKey: ruleKey)
        state.ruleTimes?.removeValue(forKey: ruleKey)
        save()
    }

    func upsert(_ task: FocusTask) {
        var task = task
        task.changed = .now
        if let index = state.tasks.firstIndex(where: { $0.id == task.id }) { state.tasks[index] = task }
        else { state.tasks.append(task) }
        if task.completed && state.running?.taskID == task.id { state.endTimer(at: .now) }
        recordTaskSnapshot(persist: false)
        save()
    }

    func delete(_ task: FocusTask) {
        if state.running?.taskID == task.id { state.endTimer(at: .now) }
        if state.taskTombstones == nil { state.taskTombstones = [:] }
        state.taskTombstones?[task.id] = .now
        state.tasks.removeAll { $0.id == task.id }
        state.sessions.removeAll { $0.taskID == task.id }
        recordTaskSnapshot(persist: false)
        save()
    }

    func toggleTimer(for task: FocusTask) {
        let wasRunning = state.running?.taskID == task.id
        let now = Date()
        state.endTimer(at: now)
        if !wasRunning && !task.completed { state.running = RunningFocus(taskID: task.id, start: now) }
        recordTaskSnapshot(persist: false)
        save()
    }

    func recordTaskSnapshot(for date: Date = .now, persist: Bool = true) {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: date)
        let items = state.tasks.map { task in
            DailyTaskSnapshot.Item(
                id: task.id,
                title: task.title,
                kind: task.kind,
                estimate: task.estimate,
                completed: task.completed,
                loggedSeconds: recordedSeconds(for: task, at: date),
                due: task.due ?? task.scheduled
            )
        }
        var history = state.taskHistory ?? [:]
        history[day] = DailyTaskSnapshot(day: day, updated: date, items: items)
        let cutoff = calendar.date(byAdding: .day, value: -180, to: day) ?? day
        state.taskHistory = history.filter { $0.key >= cutoff }
        if persist { checkpoint() }
    }

    func recordedSeconds(for task: FocusTask, at date: Date = .now) -> Double {
        let completed = state.sessions.filter { $0.taskID == task.id }.reduce(0) { $0 + $1.seconds }
        guard let active = state.running, active.taskID == task.id else { return completed }
        return completed + max(0, date.timeIntervalSince(active.start))
    }

    func setAnkiCollection(_ url: URL?) {
        #if os(macOS)
        if ankiPath != url?.path {
            lastAnkiSummaryRead = .distantPast
            state.ankiDays = nil
        }
        #endif
        ankiPath = url?.path
        UserDefaults.standard.set(ankiPath, forKey: "daymark.ankiCollection")
    }

    func updateGoals(steps: Int, sleep: Int, energy: Int, exercise: Int) {
        if let old = state.goals, old.steps == steps, old.sleep == sleep, old.energy == energy, old.exercise == exercise { return }
        state.goals = .init(steps: steps, sleep: sleep, energy: energy, exercise: exercise, changed: .now)
        save()
    }

    var latestPhoneShortcutEvent: PhoneUsageEvent? {
        guard let captures = state.pairedPhoneEvents else { return nil }
        let events: [PhoneUsageEvent] = captures.values.flatMap { $0 }
        let shortcuts = events.filter { $0.kind == .opened || $0.kind == .closed }
        return shortcuts.max { $0.time < $1.time }
    }

    var lastScreenTimeSync: Date? {
        #if os(macOS)
        let biomePush = state.phoneArchive?.lastPushed
            ?? phoneDevices.first(where: { $0.id == state.phoneSourceID })?.lastPushed
            ?? state.phoneArchive?.sessions.values.map(\.end).max()
        return biomePush ?? latestPhoneShortcutEvent?.time
        #else
        return state.phoneArchive?.lastPushed ?? latestPhoneShortcutEvent?.time
        #endif
    }

    func receivePhoneUsage(_ capture: PhoneUsageTransfer) {
        var saved = state.pairedPhoneEvents ?? [:]
        let previous = saved[capture.device] ?? []
        let merged = PhoneUsageEvent.recent(previous + capture.events)
        guard merged != previous else { return }
        saved[capture.device] = merged
        state.pairedPhoneEvents = saved
        screenTimeRevision &+= 1
        save()
    }

    func merge(_ remote: WorkspaceSync) {
        screenTimeRevision &+= 1
        state.merge(remote)
        save()
    }

    #if os(macOS)
    func setPhoneImport(_ enabled: Bool) {
        screenTimeRevision &+= 1
        state.phoneImportEnabled = enabled
        save()
        if enabled {
            Task { await refreshPhoneActivity(force: true) }
        } else {
            phoneImportToken = UUID()
            phoneImportRunning = false
            phoneDevices = []
            phoneImportStatus = nil
        }
    }

    func selectPhoneSource(_ deviceID: String?) {
        guard state.phoneSourceID != deviceID else { return }
        screenTimeRevision &+= 1
        state.phoneSourceID = deviceID
        save()
        Task { await refreshPhoneActivity(force: true) }
    }

    func refreshPhoneActivity(force: Bool = false) async {
        guard state.phoneImportEnabled == true,
              force || (!phoneImportRunning && Date().timeIntervalSince(lastPhoneImportAttempt) >= 120) else { return }
        let token = UUID()
        phoneImportToken = token
        phoneImportRunning = true
        let now = Date()
        lastPhoneImportAttempt = now
        let selected = state.phoneSourceID
        let previousArchive = state.phoneArchive
        let result = await Task.detached(priority: .utility) {
            Result {
                let data = try ScreenTimeImport.read(selected: selected, now: now)
                guard let selected, data.devices.contains(where: { $0.id == selected }) else {
                    return (scan: data, archive: nil as PhoneFocusArchive?, changed: false)
                }
                var archive = previousArchive.flatMap { $0.deviceID == selected ? $0 : nil }
                    ?? PhoneFocusArchive(deviceID: selected)
                let changed = archive.merge(data.sessions, now: now)
                return (scan: data, archive: Optional(archive), changed: changed)
            }
        }.value
        guard phoneImportToken == token, state.phoneImportEnabled == true, state.phoneSourceID == selected else { return }
        phoneImportRunning = false
        switch result {
        case .failure(let error):
            let nsError = error as NSError
            if nsError.code == NSFileReadNoPermissionError || (nsError.domain == NSPOSIXErrorDomain && [1, 13].contains(nsError.code)) {
                phoneImportStatus = "Allow Daymark in Full Disk Access, then quit and reopen it."
            } else if nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError {
                phoneImportStatus = "No Screen Time stream on this Mac yet. Turn on Share Across Devices on both devices."
            } else {
                phoneImportStatus = "Screen Time could not be read. Previously imported activity is still available."
            }
        case .success(let result):
            let data = result.scan
            if phoneDevices != data.devices { phoneDevices = data.devices }
            guard !data.devices.isEmpty else {
                phoneImportStatus = "Waiting for Apple to sync a device. Check Share Across Devices on your iPhone and Mac."
                return
            }
            guard var archive = result.archive, let device = data.devices.first(where: { $0.id == archive.deviceID }) else {
                phoneImportStatus = "Choose your iPhone’s source below. Apple identifies synced sources by ID."
                return
            }
            archive.lastPushed = [archive.lastPushed, device.lastPushed].compactMap { $0 }.max()
            if result.changed || state.phoneArchive?.deviceID != archive.deviceID || state.phoneArchive?.lastPushed != archive.lastPushed {
                screenTimeRevision &+= 1
            }
            state.phoneArchive = archive
            checkpoint()
            let suffix = data.skippedFiles > 0 ? " Some stream files were unreadable." : ""
            if let latest = device.latest {
                phoneImportStatus = "Latest iPhone event: \(latest.formatted(date: .abbreviated, time: .shortened))." + suffix
            } else {
                phoneImportStatus = "No readable recent events for this source yet." + suffix
            }
        }
    }

    func updateAnkiSummary() async {
        guard !readingAnkiSummary, Date().timeIntervalSince(lastAnkiSummaryRead) >= 900 else { return }
        lastAnkiSummaryRead = .now
        readingAnkiSummary = true
        defer { readingAnkiSummary = false }
        let path = ankiPath
        let url = path.map { URL(fileURLWithPath: $0) }
        guard let progress = try? await Task.detached(priority: .utility, operation: {
            try AnkiReader.read(url, dailyOnly: true)
        }).value, ankiPath == path else { return }
        let day = progress.collectionHistory.first { $0.date == progress.day } ?? AnkiDay(date: progress.day)
        let summary = AnkiDaySummary(day: progress.day, updated: .now, answers: day.answers,
                                     uniqueCards: day.unique.count, due: progress.forecast?.first?.total,
                                     goal: progress.cardGoal, seconds: day.seconds, secondsPerAnswer: day.secondsPerAnswer,
                                     matureRetention: day.mature.rate, youngRetention: day.young.rate,
                                     newCards: progress.newCardsToday, totalDue: progress.totalDueToday)
        var history = state.ankiDays ?? [:]
        let oldest = Calendar.current.date(byAdding: .day, value: -89, to: progress.day) ?? progress.day
        history[progress.day] = summary
        state.ankiDays = history.filter { $0.key >= oldest }
        if let dueCount = progress.totalDueToday ?? progress.forecast?.first?.total, dueCount > 0 {
            ensureDailyAnkiTask(day: progress.day, dueCount: dueCount)
        }
        checkpoint()
    }

    private func ensureDailyAnkiTask(day: Date, dueCount: Int) {
        let calendar = Calendar.current
        let normalized = calendar.startOfDay(for: day)
        let lastCreated = UserDefaults.standard.object(forKey: "daymark.lastAutoAnkiTaskDay") as? Date
        if let lastCreated, calendar.isDate(lastCreated, inSameDayAs: normalized) { return }
        let alreadyExists = state.tasks.contains { task in
            task.kind == .anki && (
                (task.scheduled.map { calendar.isDate($0, inSameDayAs: normalized) } ?? false) ||
                (task.due.map { calendar.isDate($0, inSameDayAs: normalized) } ?? false)
            )
        }
        UserDefaults.standard.set(normalized, forKey: "daymark.lastAutoAnkiTaskDay")
        guard !alreadyExists else { return }
        let minutes = min(1440, max(5, Int((Double(dueCount) * 15.0 / 60.0).rounded())))
        let task = FocusTask(title: "Anki reviews (\(dueCount) due)", kind: .anki, estimate: minutes, due: normalized, scheduled: normalized)
        upsert(task)
    }
    #endif

    func save() {
        guard safeToSave else { return }
        let snapshot = state
        let destination = file
        do {
            try persistenceQueue.sync { try WorkspaceFile.write(snapshot, url: destination) }
            lastPersist = .now
        } catch { errorMessage = "Daymark couldn’t save the local workspace. \(error.localizedDescription)" }
    }

    func checkpoint() {
        guard safeToSave else { return }
        let snapshot = state
        let destination = file
        lastPersist = .now
        persistenceQueue.async { [weak self] in
            do { try WorkspaceFile.write(snapshot, url: destination) }
            catch {
                let message = "Daymark couldn’t save the local workspace. \(error.localizedDescription)"
                Task { @MainActor in self?.errorMessage = message }
            }
        }
    }

    #if os(macOS)
    private func sampleMac() {
        guard tracking else { return }
        let now = Date()
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        guard idle < 75, !locked, let app = NSWorkspace.shared.frontmostApplication,
              let bundle = app.bundleIdentifier else {
            previousSample = nil
            website = nil
            if now.timeIntervalSince(lastPersist) > 120 { checkpoint() }
            return
        }
        if let previousSample, (0.2...25).contains(now.timeIntervalSince(previousSample.date)) {
            screenTimeRevision &+= 1
            let buckets = ActivityClock.split(from: previousSample.date, to: now, identity: previousSample.identity)
            for bucket in buckets { state.addActivity(bucket) }
        }
        if website?.bundle != bundle { website = nil }
        if websiteTracking && !websiteRequestActive && now.timeIntervalSince(lastWebsiteRequest) >= 30,
           let browser = BrowserDomain.supported[bundle] {
            websiteRequestActive = true
            lastWebsiteRequest = now
            Task {
                let host = await Task.detached(priority: .utility) { BrowserDomain.read(bundle: bundle, engine: browser) }.value
                websiteRequestActive = false
                if tracking && websiteTracking && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundle {
                    website = (bundle, host)
                    if let previousSample, previousSample.identity.bundle == bundle {
                        self.previousSample = (previousSample.date, .init(app: previousSample.identity.app, bundle: bundle, host: host))
                    }
                }
            }
        }
        let currentIdentity = ActivityIdentity(app: app.localizedName ?? bundle, bundle: bundle, host: website?.host)
        if previousSample?.identity.key != currentIdentity.key,
           FocusClassification.classify(currentIdentity, rules: state.rules) == .distraction {
            let cutoff = now.addingTimeInterval(-90 * 86_400)
            var events = (state.distractionEvents ?? []).filter { $0 > cutoff }
            events.append(now)
            state.distractionEvents = events
        }
        previousSample = (now, currentIdentity)
        if now.timeIntervalSince(lastPersist) > 120 { checkpoint() }
    }
    #endif
}

#if os(macOS)
private enum BrowserDomain {
    static let supported: [String: String] = [
        "com.apple.Safari": "safari", "com.google.Chrome": "chrome", "com.brave.Browser": "chrome",
        "com.microsoft.edgemac": "chrome", "company.thebrowser.Browser": "chrome"
    ]

    static func read(bundle name: String, engine browser: String) -> String? {
        guard supported[name] == browser else { return nil }
        let expression = browser == "safari" ? "URL of current tab of front window" : "URL of active tab of front window"
        let script = "with timeout of 3 seconds\ntell application id \"\(name)\" to get \(expression)\nend timeout"
        let process = Process()
        let reader = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = reader
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let bytes = reader.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let location = String(data: bytes, encoding: .utf8),
              let parsed = URL(string: location.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(parsed.scheme?.lowercased() ?? "") else { return nil }
        return parsed.host?.lowercased()
    }
}
#endif
