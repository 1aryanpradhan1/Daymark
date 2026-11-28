import Foundation
import SwiftUI
#if os(iOS)
import CoreMotion
import BackgroundTasks
import UIKit
#endif

struct TrackedWalk: Codable, Identifiable {
    var id = UUID()
    let start: Date
    let seconds: TimeInterval
    let steps: Int
    let meters: Double?
}

enum DashboardSource: String {
    case none = "No data connected"
    case health = "Apple Health"
    case paired = "Synced from iPhone"
    case imported = "Apple Health export"
    case sample = "Sample preview"
}

@MainActor
final class DashboardModel: ObservableObject {
    @Published var day = Calendar.current.startOfDay(for: .now)
    @Published private(set) var days: [Day] = []
    @Published private(set) var hours: [Hour] = []
    @Published private(set) var detections: [WalkingInterval] = []
    @Published private(set) var source: DashboardSource = .none
    @Published private(set) var lastSync: Date?
    @Published private(set) var loading = false
    @Published var message: String?
    @Published private(set) var trackedWalks: [TrackedWalk] = []
    @Published private(set) var walkStart: Date?
    @Published private(set) var walkSteps = 0
    @Published private(set) var walkMeters: Double?
    @Published private(set) var loadingHours = false

    let nearby = NearbySync()
    private let reader = HealthReader()
    private let defaults = UserDefaults.standard
    private var knownToday = Calendar.current.startOfDay(for: .now)
    private var importSnapshot: HealthSnapshot?
    private var pairedSnapshot: SyncSnapshot?
    private var previousSource: DashboardSource = .none
    private var hoursRequest = UUID()
    private var dayDetailCache: [Date: (hours: [Hour], walks: [WalkingInterval])] = [:]
    private var liveDays: [Day] = []
    #if os(iOS)
    private let pedometer = CMPedometer()
    static let backgroundRefreshID = (Bundle.main.bundleIdentifier ?? "app.daymark.personalhealth") + ".refresh"
    private var observingHealth = false
    private var backgroundRefreshing = false
    private var lastBackgroundAttempt = Date.distantPast
    #endif

    init() {
        nearby.onSnapshot = { [weak self] snapshot in self?.receive(snapshot) }
        importSnapshot = DaymarkLocal.load(HealthSnapshot.self, file: "health-import.json")
        pairedSnapshot = DaymarkLocal.load(SyncSnapshot.self, file: "health-paired.json")
        if canConnect, defaults.bool(forKey: "daymark.healthEnabled") {
            source = .health
        } else if let imported = importSnapshot, defaults.string(forKey: "daymark.healthSource") == DashboardSource.imported.rawValue {
            source = .imported; days = imported.days.filter { $0.date >= Self.dataCutoff }
        } else if let paired = pairedSnapshot {
            source = .paired; days = paired.days.filter { $0.date >= Self.dataCutoff }; lastSync = paired.updated
        } else if let imported = importSnapshot {
            source = .imported; days = imported.days.filter { $0.date >= Self.dataCutoff }
        }
        if let data = defaults.data(forKey: "daymark.walks"),
           let walks = try? JSONDecoder().decode([TrackedWalk].self, from: data) { trackedWalks = walks }
    }

    static let dataCutoff: Date = {
        let key = "daymark.firstLaunchDate"
        let defaults = UserDefaults.standard
        let today = Calendar.current.startOfDay(for: .now)
        if let saved = defaults.object(forKey: key) as? Date {
            return Calendar.current.startOfDay(for: saved)
        }
        defaults.set(today, forKey: key)
        return today
    }()
    var today: Date { Calendar.current.startOfDay(for: .now) }
    var oldest: Date { max(Self.dataCutoff, Calendar.current.date(byAdding: .day, value: -364, to: today) ?? today) }
    var selected: Day { days.first { $0.date == day } ?? Day(date: day) }
    var canConnect: Bool { reader.available }
    var latestRecordedDate: Date? { days.last?.date }
    var visibleWalks: [TrackedWalk] {
        trackedWalks.filter { Calendar.current.isDate($0.start, inSameDayAs: day) }
    }

    func move(_ offset: Int) {
        guard let date = Calendar.current.date(byAdding: .day, value: offset, to: day),
              date >= oldest, date <= today else { return }
        day = date
    }

    func start() async {
        if source == .health { await refresh() }
    }

    func connect() async {
        guard canConnect, !loading else { return }
        loading = true
        defer { loading = false }
        message = nil
        do {
            try await reader.authorize()
            defaults.set(true, forKey: "daymark.healthEnabled")
            #if os(iOS)
            observeBackgroundHealth()
            scheduleBackgroundRefresh()
            #endif
            setSource(.health, days: [])
            liveDays = []
            try await readHealth()
        } catch {
            message = error.localizedDescription
        }
    }

    func showSample() async {
        guard !loading, source != .sample else { return }
        previousSource = source
        setSource(.sample, days: Demo.days(today: today))
        await loadHours()
    }

    func leaveSample() async {
        guard source == .sample else { return }
        switch previousSource {
        case .imported: setSource(.imported, days: importSnapshot?.days ?? [])
        case .health: setSource(.health, days: liveDays)
        case .paired: setSource(.paired, days: pairedSnapshot?.days ?? [])
        default: setSource(.none, days: [])
        }
        if source == .health { await refresh() }
        else { await loadHours() }
    }

    func importHealth(_ url: URL) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let snapshot = try await Task.detached(priority: .userInitiated) {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                return try HealthExport.read(url: url)
            }.value
            try DaymarkLocal.store(snapshot, file: "health-import.json")
            importSnapshot = snapshot
            setSource(.imported, days: snapshot.days)
            await loadHours()
        } catch {
            message = error.localizedDescription
        }
    }

    private func setSource(_ source: DashboardSource, days: [Day]) {
        hoursRequest = UUID()
        if self.source == .health && source != .health { nearby.dropPending() }
        self.source = source
        if source != .sample { defaults.set(source.rawValue, forKey: "daymark.healthSource") }
        self.days = days.filter { $0.date >= Self.dataCutoff }
        message = nil
        day = today
        hours = []
        detections = []
        loadingHours = false
    }

    func refresh() async {
        guard source == .health, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            try await readHealth()
            message = nil
        } catch {
            message = error.localizedDescription
            // Avoid showing cached health data after access has been removed.
            if error is HealthReadError {
                if nearby.active {
                    nearby.publish(.init(updated: .now, days: [], detailDay: today, hours: [], walks: []))
                }
                liveDays = []
                days = []
                hoursRequest = UUID()
                loadingHours = false
                dayDetailCache = [:]
                hours = []
                detections = []
                lastSync = nil
            }
        }
    }

    func activate() async {
        let newToday = today
        if knownToday != newToday {
            if day == knownToday || day < oldest { day = newToday }
            knownToday = newToday
            if source == .sample {
                days = Demo.days(today: newToday)
                await loadHours()
            }
        }
        nearby.resume()
        if source == .health, lastSync.map({ Date().timeIntervalSince($0) > 15 }) ?? true { await refresh() }
    }

    private func readHealth() async throws {
        liveDays = try await reader.history()
        days = liveDays.filter { $0.date >= Self.dataCutoff }
        dayDetailCache = [:]
        lastSync = .now
        await loadHours()
        if nearby.active { await sendSnapshot() }
    }

    func hourlyHealth(on input: Date) async -> [Hour] {
        let date = Calendar.current.startOfDay(for: input)
        switch source {
        case .none: return []
        case .sample:
            return days.first(where: { $0.date == date }).map { Demo.hours(day: $0) } ?? []
        case .imported: return importSnapshot?.hours[date] ?? []
        case .paired:
            return date == pairedSnapshot?.detailDay ? pairedSnapshot?.hours ?? [] : pairedSnapshot?.historicalHours?[date] ?? []
        case .health:
            if let details = dayDetailCache[date] { return details.hours }
            return (try? await reader.hours(day: date)) ?? []
        }
    }

    private func sendSnapshot() async {
        guard source == .health, nearby.active else { return }
        let date = today
        let values = liveDays
        let recentDate = Calendar.current.date(byAdding: .day, value: -1, to: date)
        var archive = dayDetailCache.mapValues(\.hours)
        if let recentDate, archive[recentDate] == nil {
            archive[recentDate] = try? await reader.hours(day: recentDate)
        }
        async let hourly = hourlyHealth(on: date)
        async let fetched = try? reader.walkingIntervals(day: date)
        let (hourValues, walkValues) = await (hourly, fetched)
        guard source == .health, nearby.active else { return }
        archive.removeValue(forKey: date)
        nearby.publish(.init(updated: .now, days: values, detailDay: date, hours: hourValues, walks: walkValues ?? [],
                             historicalHours: archive))
    }

    #if os(iOS)
    func observeBackgroundHealth() {
        guard !observingHealth, canConnect, defaults.bool(forKey: "daymark.healthEnabled") else { return }
        observingHealth = true
        reader.observeChanges { [weak self] in
            await self?.refreshFromHealthObserver()
        }
    }

    private func refreshFromHealthObserver() async {
        if UIApplication.shared.applicationState != .active { await refreshHealthInBackground() }
    }

    func scheduleBackgroundRefresh() {
        guard nearby.isPaired else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundRefreshID)
        let minutes = defaults.integer(forKey: "daymark.refreshMinutes") == 10 ? 10 : 5
        request.earliestBeginDate = Date().addingTimeInterval(Double(minutes * 60))
        try? BGTaskScheduler.shared.submit(request)
    }

    func refreshHealthInBackground() async {
        guard nearby.isPaired, !backgroundRefreshing,
              Date().timeIntervalSince(lastBackgroundAttempt) >= 45 else { return }
        backgroundRefreshing = true
        lastBackgroundAttempt = .now
        defer { backgroundRefreshing = false }
        if let capture = PhoneUsageInbox.snapshot() { await NearbySync.sendPhoneUsage(capture) }
        guard source == .health, !loading else { return }
        let date = today
        let first = Calendar.current.date(byAdding: .day, value: -1, to: date) ?? date
        guard let recent = try? await reader.history(lookbackDays: 2),
              !Task.isCancelled else { return }
        async let hourly = try? reader.hours(day: date)
        async let previous = try? reader.hours(day: first)
        async let walking = try? reader.walkingIntervals(day: date)
        let (hours, yesterday, walks) = await (hourly, previous, walking)
        guard source == .health, !Task.isCancelled, let hours else { return }
        let snapshot = SyncSnapshot(updated: .now, days: recent, detailDay: date, hours: hours, walks: walks ?? [],
                                    historicalHours: yesterday.map { [first: $0] }, replacingFrom: first)
        await nearby.publishBackground(snapshot)
    }
    #endif

    func pairToMac(_ entered: String) async {
        nearby.browse(code: entered)
        if source == .health {
            #if os(iOS)
            scheduleBackgroundRefresh()
            #endif
            await refresh()
        }
    }

    func stopPairing() {
        nearby.stop()
        #if os(iOS)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundRefreshID)
        #endif
        pairedSnapshot = nil
        DaymarkLocal.remove("health-paired.json")
        if source == .paired {
            setSource(importSnapshot == nil ? .none : .imported, days: importSnapshot?.days ?? [])
            Task { await loadHours() }
        }
        if previousSource == .paired { previousSource = importSnapshot == nil ? .none : .imported }
    }

    private func receive(_ incoming: SyncSnapshot) {
        var snapshot = incoming
        if let previous = pairedSnapshot, snapshot.updated <= previous.updated { return }
        snapshot = incoming.applying(to: pairedSnapshot, oldest: oldest)
        if !snapshot.days.isEmpty {
            var history = pairedSnapshot?.historicalHours ?? [:]
            if let previous = pairedSnapshot, previous.detailDay != snapshot.detailDay { history[previous.detailDay] = previous.hours }
            history.merge(snapshot.historicalHours ?? [:]) { _, newer in newer }
            let oldest = self.oldest
            snapshot.historicalHours = history.filter { $0.key >= oldest && $0.key != snapshot.detailDay }
        }
        pairedSnapshot = snapshot
        do { try DaymarkLocal.store(snapshot, file: "health-paired.json") }
        catch { message = "Daymark couldn’t keep this synced summary for the next launch." }
        lastSync = snapshot.updated
        if source == .sample { previousSource = .paired; return }
        if source != .paired { setSource(.paired, days: snapshot.days) }
        else { days = snapshot.days.filter { $0.date >= Self.dataCutoff } }
        hours = day == snapshot.detailDay ? snapshot.hours : snapshot.historicalHours?[day] ?? []
        detections = day == snapshot.detailDay ? snapshot.walks : []
    }

    func loadHours() async {
        let request = UUID()
        hoursRequest = request
        let date = day
        if source == .sample {
            loadingHours = false
            hours = Demo.hours(day: selected).filter { Calendar.current.isDate($0.date, inSameDayAs: date) }
            detections = selected.workouts.filter(\.walking).map {
                .init(start: $0.start, end: $0.start.addingTimeInterval($0.minutes * 60), speedTotal: 4.7, sampleCount: 1)
            }
            return
        }
        if source == .imported {
            loadingHours = false
            hours = importSnapshot?.hours[date] ?? []
            detections = importSnapshot?.walks[date] ?? []
            return
        }
        if source == .paired {
            loadingHours = false
            hours = date == pairedSnapshot?.detailDay ? pairedSnapshot?.hours ?? [] : pairedSnapshot?.historicalHours?[date] ?? []
            detections = date == pairedSnapshot?.detailDay ? pairedSnapshot?.walks ?? [] : []
            return
        }
        guard source == .health else { return }
        if let cached = dayDetailCache[date] {
            loadingHours = false
            hours = cached.hours
            detections = cached.walks
            return
        }
        loadingHours = true
        hours = []
        detections = []
        defer { if hoursRequest == request { loadingHours = false } }
        async let hoursQuery = try? reader.hours(day: date)
        async let walksQuery = try? reader.walkingIntervals(day: date)
        let (hourValues, walkValues) = await (hoursQuery, walksQuery)
        guard hoursRequest == request, source == .health, !Task.isCancelled else { return }
        hours = hourValues ?? []
        detections = walkValues ?? []
        if let hourValues, let walkValues { dayDetailCache[date] = (hourValues, walkValues) }
    }

    func beginWalk() {
        #if os(iOS)
        guard CMPedometer.isStepCountingAvailable() else {
            message = "Live walking requires an iPhone with step counting."
            return
        }
        guard walkStart == nil else { return }
        let start = Date()
        walkStart = start
        walkSteps = 0
        walkMeters = nil
        pedometer.startUpdates(from: start) { [weak self] data, error in
            let count = data?.numberOfSteps.intValue
            let meters = data?.distance?.doubleValue
            let failure = error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, self.walkStart == start else { return }
                if let failure {
                    self.pedometer.stopUpdates()
                    self.walkStart = nil
                    self.message = "Motion data is unavailable. Check Motion & Fitness permissions in Settings. \(failure)"
                    return
                }
                if let count { self.walkSteps = count; self.walkMeters = meters }
            }
        }
        #else
        message = "Live walking is available on iPhone."
        #endif
    }

    func endWalk() {
        #if os(iOS)
        guard let start = walkStart else { return }
        let end = Date()
        walkStart = nil
        pedometer.stopUpdates()
        let lastSteps = walkSteps
        let lastMeters = walkMeters
        // The historical query includes buffered steps since the last live update.
        pedometer.queryPedometerData(from: start, to: end) { [weak self] data, _ in
            let steps = max(data?.numberOfSteps.intValue ?? 0, lastSteps)
            let meters = data?.distance?.doubleValue ?? lastMeters
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.trackedWalks.insert(.init(start: start, seconds: end.timeIntervalSince(start), steps: steps, meters: meters), at: 0)
                if let encoded = try? JSONEncoder().encode(self.trackedWalks) { self.defaults.set(encoded, forKey: "daymark.walks") }
            }
        }
        #endif
    }

    func deleteWalk(_ id: UUID) {
        trackedWalks.removeAll { $0.id == id }
        if let encoded = try? JSONEncoder().encode(trackedWalks) { defaults.set(encoded, forKey: "daymark.walks") }
    }
}
