import SwiftUI
import Charts
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif os(iOS)
import BackgroundTasks
#endif

private let backdrop = DaymarkTheme.canvas
private let card = DaymarkTheme.surface
private let outline = DaymarkTheme.line
private let muted = DaymarkTheme.muted
private let mint = DaymarkTheme.accent
private let sleepTint = DaymarkTheme.sleep
private let coral = DaymarkTheme.warm
private let sunrise = DaymarkTheme.amber

enum DashboardTab: String, CaseIterable, Identifiable {
    case overview = "Overview", exercise = "Exercise", sleep = "Sleep", screen = "Productivity"
    case research = "Research", calendar = "Calendar", tasks = "To-do List", settings = "Settings"
    case trends = "Health Trends"
    static let top: [Self] = [.overview, .exercise, .sleep, .screen, .research, .calendar, .tasks, .settings]
    var id: Self { self }
    var topSelection: Self { self == .trends ? .exercise : self }
    var focus: FocusSection? {
        switch self {
        case .screen: .activity
        case .calendar: .calendar
        case .tasks: .tasks
        default: nil
        }
    }
    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"; case .sleep: "moon.stars"; case .trends: "chart.xyaxis.line"
        case .exercise: "figure.run"; case .screen: "desktopcomputer"
        case .research: "books.vertical"; case .calendar: "calendar"; case .tasks: "checklist"; case .settings: "gearshape"
        }
    }
}

@main
struct DaymarkApp: App {
    @StateObject private var dashboard: DashboardModel

    init() {
        let model = DashboardModel()
        #if os(iOS)
        model.observeBackgroundHealth()
        #endif
        _dashboard = StateObject(wrappedValue: model)
    }
    @StateObject private var focus = FocusWorkspace()
    @StateObject private var calendar = CalendarWorkspace()
    @StateObject private var briefings = BriefingStore()

    var body: some Scene {
        WindowGroup {
            Dashboard(model: dashboard, workspace: focus, calendar: calendar, briefings: briefings)
                .preferredColorScheme(.dark)
                #if os(macOS)
                .frame(minWidth: 650, minHeight: 570)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1190, height: 920)
        #else
        .backgroundTask(.appRefresh(DashboardModel.backgroundRefreshID)) {
            await dashboard.scheduleBackgroundRefresh()
            await dashboard.refreshHealthInBackground()
        }
        #endif
    }
}

private struct Dashboard: View {
    @ObservedObject var model: DashboardModel
    @ObservedObject var workspace: FocusWorkspace
    @ObservedObject var calendar: CalendarWorkspace
    @ObservedObject var briefings: BriefingStore
    @State private var agenda: [CalendarItem] = []
    @State private var briefingEditor: BriefingKind?
    @State private var chooseBriefingFolder = false
    @State private var focusDate = Calendar.current.startOfDay(for: .now)
    @Environment(\.scenePhase) private var phase
    @AppStorage("daymark.stepGoal") private var stepGoal = 10000
    @AppStorage("daymark.sleepGoal") private var sleepGoal = 480
    @AppStorage("daymark.energyGoal") private var energyGoal = 400
    @AppStorage("daymark.exerciseGoal") private var exerciseGoal = 30
    @AppStorage("daymark.lastTab") private var tab: DashboardTab = .overview
    @AppStorage("daymark.healthDate") private var rememberedHealth = 0.0
    @AppStorage("daymark.focusDate") private var rememberedFocus = 0.0
    @AppStorage("daymark.refreshMinutes") private var refreshMinutes = 5
    @State private var chooseAnki = false
    @State private var pairing = false
    @State private var inspectedScore: WellnessScore?
    @State private var datePicker = false
    @State private var metric: Metric = .steps
    @State private var range = 30
    @State private var goalOffset = 0
    @AppStorage("daymark.trendAverage") private var showTrendAverage = true
    @State private var trendSelection: Date?
    @State private var scoreTrendSelection: Date?
    @State private var scoreRange = 14
    @State private var showScoreAverage = true
    @State private var hourSelection: Date?
    @State private var hourHover: Date?
    @State private var exporting = false
    @State private var importing = false
    @State private var walkToDelete: UUID?
    @State private var showCommandPalette = false
    @State private var commandQuery = ""
    @AppStorage("daymark.showCompletedTasks") private var showCompletedTasks = false
    @State private var researchSectionFilter = "all"
    @State private var researchQuery = ""
    @AppStorage("daymark.savedResearchIDs") private var savedResearchRaw = ""
    @AppStorage("daymark.readResearchIDs") private var readResearchRaw = ""

    private var completedDays: [Day] {
        let start = Calendar.current.date(byAdding: .day, value: -(range - 1), to: model.day) ?? model.day
        return model.days.filter { $0.date >= start && $0.date <= model.day }
    }
    private var selected: Day { model.selected }
    private var scoreGoals: ScoreGoals { .init(steps: stepGoal, sleep: sleepGoal, energy: energyGoal, exercise: exerciseGoal) }
    private var scores: [WellnessScore] {
        let prod = productivityScore(model.day)
        return WellnessScores.forDay(selected, history: model.days, goals: scoreGoals, productivity: prod, hours: model.hours) + [prod]
    }

    private func wakeTime(for date: Date) -> Date? {
        model.days.first(where: { $0.date == date })?.sleep.filter { $0.stage.sleeping }.map(\.end).max()
    }

    private func productivityScore(_ date: Date) -> WellnessScore {
        WellnessScores.productivity(FocusDayActivity(state: workspace.state, date: date, wakeTime: wakeTime(for: date)),
                                    anki: workspace.state.ankiDays?[date])
    }

    private var screenLayout: some View {
        GeometryReader { geometry in
            let hasRail = geometry.size.width >= 900
            let railWidth: CGFloat = hasRail ? 194 : 0
            let availableWidth = geometry.size.width - railWidth
            let wide = availableWidth >= 740
            HStack(spacing: 0) {
                if hasRail { sidebar.frame(width: railWidth) }
                VStack(spacing: 0) {
                    if !hasRail {
                        compactBar
                        compactTabs
                    }
                    workspaceScroll(wide: wide)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func workspaceScroll(wide: Bool) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id("top")
                    LazyVStack(alignment: .leading, spacing: wide ? 23 : 17) {
                        header
                        if let message = model.message { status(message) }
                        if model.source == .sample && tab.focus == nil && tab != .settings { sampleBanner }
                        if model.source == .none && [.exercise, .sleep].contains(tab) { connectionCard }
                        if tab.topSelection == .exercise { exerciseNavigation }
                        tabContent(wide: wide)
                    }
                    .frame(maxWidth: tab == .calendar ? 1310 : 1160, alignment: .leading)
                    .padding(.horizontal, wide ? 31 : 16)
                    .padding(.top, wide ? 31 : 17)
                    .padding(.bottom, 38)
                    .frame(maxWidth: .infinity)
                }
            }
            .onChange(of: tab) { _, _ in
                scroll.scrollTo("top", anchor: .top)
                Task { @MainActor in
                    await Task.yield()
                    scroll.scrollTo("top", anchor: .top)
                    try? await Task.sleep(for: .milliseconds(60))
                    scroll.scrollTo("top", anchor: .top)
                }
            }
            .refreshable { await model.refresh() }
        }
    }

    @ViewBuilder private func tabContent(wide: Bool) -> some View {
        switch tab {
        case .overview: overview(wide: wide)
        case .exercise: exercisePage(wide: wide)
        case .sleep: sleep(wide: wide)
        case .trends: trends
        case .screen, .calendar, .tasks:
            if let section = tab.focus {
                FocusDesk(workspace: workspace, calendar: calendar, date: focusDate, navigate: moveDate,
                          section: section, selectDate: selectDate, openSettings: { tab = .settings })
            }
        case .research: researchPage(wide: wide)
        case .settings: settingsPage(wide: wide)
        }
    }

    private var activeDashboard: some View {
        screenLayout
        .foregroundStyle(DaymarkTheme.ink)
        .background(backdrop.ignoresSafeArea())
        .tint(mint)
        .task {
            if let previous = UserDefaults.standard.string(forKey: "daymark.lastTab"),
               ["Anki", "Screen Time"].contains(previous) { tab = .screen }
            if rememberedHealth > 0 {
                let value = Date(timeIntervalSince1970: rememberedHealth)
                if (model.oldest...model.today).contains(value) { model.day = value }
            }
            if rememberedFocus > 0 { focusDate = Date(timeIntervalSince1970: rememberedFocus) }
            model.nearby.onPhoneUsage = { [weak workspace] value in workspace?.receivePhoneUsage(value) }
            model.nearby.onWorkspace = { [weak workspace, weak briefings] value in
                workspace?.merge(value)
                briefings?.mergeSynced(tips: value.tipsByDate, research: value.researchByDate)
            }
            model.nearby.onConnect = { [weak workspace, weak model, weak briefings] in
                if let workspace {
                    #if os(macOS)
                    model?.nearby.publishWorkspace(workspace.state.share(tipsByDate: briefings?.scheduledTipsByDate,
                                                                       researchByDate: briefings?.scheduledResearchByDate))
                    #else
                    model?.nearby.publishWorkspace(workspace.state.share())
                    #endif
                }
            }
            if let saved = workspace.state.goals { applySharedGoals(saved) }
            else { publishGoals() }
            await model.start()
        }
        .task(id: model.day) {
            hourSelection = nil
            hourHover = nil
            trendSelection = nil
            await model.loadHours()
            agenda = calendar.dayEvents(model.day)
        }
        .task(id: calendar.available) { agenda = calendar.dayEvents(model.day) }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            agenda = calendar.dayEvents(model.day)
        }
        .task(id: syncSchedule) {
            guard syncSchedule.enabled else { return }
            while !Task.isCancelled {
                await refreshNow()
                do { try await Task.sleep(for: .seconds(syncSchedule.minutes * 60)) } catch { return }
            }
        }
        .task {
            while !Task.isCancelled {
                let calendar = Calendar.current
                let now = Date()
                let today = calendar.startOfDay(for: now)
                let target = calendar.date(bySettingHour: 23, minute: 58, second: 0, of: today) ?? today
                let nextFire = now < target ? target : (calendar.date(byAdding: .day, value: 1, to: target) ?? now.addingTimeInterval(86_400))
                let delay = max(1, nextFire.timeIntervalSince(now))
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                workspace.recordTaskSnapshot(for: nextFire)
            }
        }
        .onChange(of: phase) { _, phase in
            if phase != .active {
                workspace.save()
                #if os(iOS)
                if phase == .background { model.scheduleBackgroundRefresh() }
                #endif
            } else { Task { await refreshNow() } }
        }
        #if os(macOS)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            model.nearby.refreshReceiver(force: true)
        }
        #endif
        .onChange(of: model.day) { _, date in rememberedHealth = date == model.today ? 0 : date.timeIntervalSince1970 }
        .onChange(of: focusDate) { _, date in rememberedFocus = date == model.today ? 0 : date.timeIntervalSince1970 }
        .onChange(of: [stepGoal, sleepGoal, energyGoal, exerciseGoal]) { _, _ in publishGoals() }
        .onChange(of: workspace.state.goals) { _, value in if let value { applySharedGoals(value) } }
    }

    var body: some View {
        activeDashboard
        .sheet(isPresented: $pairing) { pairingPage }
        #if os(iOS)
        .sheet(item: $inspectedScore) { scoreDetails($0) }
        #else
        .overlay {
            if let score = inspectedScore {
                ZStack {
                    Color.black.opacity(0.55)
                        .ignoresSafeArea()
                        .onTapGesture { inspectedScore = nil }
                    scoreDetails(score)
                        .frame(maxWidth: 590, maxHeight: 650)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(outline).allowsHitTesting(false))
                        .shadow(color: .black.opacity(0.55), radius: 24, y: 8)
                        .padding(24)
                }
            }
        }
        #endif
        .sheet(isPresented: $showCommandPalette) { commandPaletteSheet }
        .sheet(item: $briefingEditor) { kind in
            BriefingEditor(kind: kind, save: { briefings.save($0, date: $1, kind: kind) }, date: displayDate)
        }
        .fileImporter(isPresented: $chooseBriefingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result { briefings.selectFolder(folder) }
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in workspace.save() }
        #endif
        .fileImporter(isPresented: $importing, allowedContentTypes: [.xml]) { result in
            switch result {
            case .success(let url): Task { await model.importHealth(url) }
            case .failure(let error): model.message = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $chooseAnki, allowedContentTypes: [.data]) { result in
            if case .success(let file) = result { workspace.setAnkiCollection(file) }
        }
        .fileExporter(isPresented: $exporting, document: CSVDocument(text: Analysis.csv(completedDays)), contentType: .commaSeparatedText, defaultFilename: "daymark-trends") { result in
            if case .failure(let error) = result { model.message = error.localizedDescription }
        }
        .confirmationDialog("Delete this walking session?", isPresented: Binding(get: { walkToDelete != nil }, set: { if !$0 { walkToDelete = nil } })) {
            Button("Delete session", role: .destructive) {
                if let id = walkToDelete { model.deleteWalk(id) }
                walkToDelete = nil
            }
        }
    }

    private struct SyncSchedule: Equatable {
        let enabled: Bool
        let minutes: Int
    }

    private var syncSchedule: SyncSchedule {
        #if os(macOS)
        let enabled = true
        #else
        let enabled = phase == .active
        #endif
        return .init(enabled: enabled, minutes: refreshMinutes == 10 ? 10 : 5)
    }

    private var phoneShortcutStatus: String {
        #if os(macOS)
        guard let event = workspace.latestPhoneShortcutEvent else { return "No iPhone shortcut events received yet." }
        return "Latest iPhone shortcut received: \(event.time.formatted(date: .abbreviated, time: .shortened))"
        #else
        guard let event = workspace.latestPhoneShortcutEvent else { return "No shortcut events recorded yet." }
        return "Latest shortcut recorded: \(event.label) · \(event.kind.rawValue) · \(event.time.formatted(date: .abbreviated, time: .shortened))"
        #endif
    }

    private func refreshNow(restartReceiver: Bool = false) async {
        workspace.recordTaskSnapshot(persist: false)
        workspace.checkpoint()
        briefings.scan()
        #if os(macOS)
        model.nearby.refreshSync(force: restartReceiver)
        #endif
        #if os(iOS)
        model.nearby.refreshSync(force: restartReceiver)
        if let capture = PhoneUsageInbox.snapshot() {
            workspace.receivePhoneUsage(capture)
            model.nearby.publishPhoneUsage(capture)
            Task { await NearbySync.sendPhoneUsage(capture) }
        }
        #endif
        await model.activate()
        #if os(macOS)
        async let phoneRefresh: Void = workspace.refreshPhoneActivity()
        await workspace.updateAnkiSummary()
        await phoneRefresh
        #else
        model.scheduleBackgroundRefresh()
        #endif
        #if os(macOS)
        model.nearby.publishWorkspace(workspace.state.share(tipsByDate: briefings.scheduledTipsByDate,
                                                            researchByDate: briefings.scheduledResearchByDate))
        #else
        model.nearby.publishWorkspace(workspace.state.share())
        #endif
        if tab == .calendar { calendar.refreshVisiblePeriod() }
        if tab == .overview { agenda = calendar.dayEvents(model.day) }
    }

    private func publishGoals() {
        workspace.updateGoals(steps: stepGoal, sleep: sleepGoal, energy: energyGoal, exercise: exerciseGoal)
    }

    private func applySharedGoals(_ value: SharedGoals) {
        stepGoal = min(40000, max(1000, value.steps))
        sleepGoal = min(720, max(240, value.sleep))
        energyGoal = min(2500, max(50, value.energy))
        exerciseGoal = min(180, max(5, value.exercise))
    }

    private var wordmark: some View {
        HStack(spacing: 10) {
            brandMark
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(mint.opacity(0.45)))
                .shadow(color: mint.opacity(0.25), radius: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Daymark").font(.system(size: 20, weight: .semibold))
                Text("ARYAN // OS").font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1.6).foregroundStyle(mint.opacity(0.85))
            }
        }
    }

    @ViewBuilder private var brandMark: some View {
        #if os(macOS)
        if let image = Self.markImage {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: "sun.horizon").foregroundStyle(mint)
        }
        #else
        Image("DaymarkMark").resizable().scaledToFit()
        #endif
    }

    #if os(macOS)
    private static let markImage = Bundle.main.url(forResource: "DaymarkMark", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }
    #endif

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 19) {
            wordmark.padding(.leading, 7).padding(.top, 4)
            Button {
                commandQuery = ""
                showCommandPalette = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "terminal").foregroundStyle(mint)
                    Text("Command").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("⌘K").font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(muted)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(DaymarkTheme.inset, in: RoundedRectangle(cornerRadius: 4))
                }
                .foregroundStyle(DaymarkTheme.ink)
                .padding(.horizontal, 10).frame(minHeight: 32)
                .background(DaymarkTheme.surface, in: RoundedRectangle(cornerRadius: DaymarkTheme.controlRadius))
                .overlay(RoundedRectangle(cornerRadius: DaymarkTheme.controlRadius).strokeBorder(outline))
            }
            .buttonStyle(DaymarkFeedback())
            .keyboardShortcut("k", modifiers: .command)
            VStack(spacing: 3) {
                ForEach([DashboardTab.overview, .exercise, .sleep, .screen]) { navigationItem($0) }
            }
            Divider().overlay(outline).padding(.horizontal, 7)
            VStack(spacing: 3) {
                ForEach([DashboardTab.calendar, .tasks, .research]) { navigationItem($0) }
            }
            Spacer(minLength: 12)
            VStack(spacing: 5) {
                navigationItem(.settings)
                HStack(spacing: 7) {
                    Circle().fill(sourceColor).frame(width: 6, height: 6)
                    Text(model.source.rawValue).font(.caption).foregroundStyle(muted)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    if model.loading { ProgressView().controlSize(.small).accessibilityLabel("Refreshing Health data") }
                }
                .padding(.horizontal, 10).padding(.bottom, 5)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 16)
        .frame(maxHeight: .infinity)
        .background(DaymarkTheme.rail)
        .overlay(alignment: .trailing) { Rectangle().fill(outline).frame(width: 1) }
    }

    private func navigationItem(_ item: DashboardTab) -> some View {
        let selected = tab.topSelection == item
        return Button { tab = item } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon).frame(width: 18)
                    .foregroundStyle(selected ? mint : muted)
                Text(item.rawValue).font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer(minLength: 0)
                if selected { Capsule().fill(mint).frame(width: 3, height: 15).accessibilityHidden(true) }
            }
            .foregroundStyle(selected ? DaymarkTheme.ink : muted)
            .padding(.horizontal, 10).frame(minHeight: 38)
            .background(selected ? mint.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: DaymarkTheme.controlRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(DaymarkFeedback())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var compactBar: some View {
        HStack(spacing: 10) {
            wordmark
            Spacer(minLength: 5)
            if model.source != .none {
                Circle().fill(sourceColor).frame(width: 7, height: 7)
                    .accessibilityLabel(model.source.rawValue)
            }
            if model.loading { ProgressView().controlSize(.small).accessibilityLabel("Refreshing Health data") }
            Menu {
                ForEach(DashboardTab.top) { item in
                    Button { tab = item } label: {
                        Label(item.rawValue, systemImage: item == tab.topSelection ? "checkmark" : item.icon)
                    }
                }
            } label: {
                Label("Navigate", systemImage: "line.3.horizontal")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(card, in: RoundedRectangle(cornerRadius: DaymarkTheme.controlRadius))
                    .contentShape(Rectangle())
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            #endif
            .accessibilityLabel("Navigate Daymark")
        }
        .padding(.horizontal, 16).padding(.vertical, 7)
        .background(DaymarkTheme.rail)
    }

    private var compactTabs: some View {
        HStack(spacing: 4) {
            ForEach([DashboardTab.overview, .sleep, .screen, .calendar]) { item in
                let active = tab.topSelection == item
                Button { tab = item } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.icon).font(.system(size: 13, weight: .semibold))
                        Text(item.rawValue).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(active ? mint : muted)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(active ? mint.opacity(0.085) : .clear, in: RoundedRectangle(cornerRadius: DaymarkTheme.controlRadius))
                    .contentShape(Rectangle())
                }
                .buttonStyle(DaymarkFeedback())
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(.horizontal, 13).padding(.bottom, 7)
        .background(DaymarkTheme.rail)
        .overlay(alignment: .bottom) { Rectangle().fill(outline).frame(height: 1) }
    }

    private var exerciseNavigation: some View {
        HStack(spacing: 8) {
            ForEach([DashboardTab.exercise, .trends]) { item in
                Button(item == .exercise ? "Daily activity" : item.rawValue) { tab = item }
                    .buttonStyle(.bordered)
                    .tint(tab == item ? mint : muted)
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
    }

    private func exercisePage(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: wide ? 4 : 2), spacing: 8) {
                goalTile(.steps, goal: stepGoal, color: mint)
                goalTile(.energy, goal: energyGoal, color: sunrise)
                goalTile(.exercise, goal: exerciseGoal, color: coral)
                goalTile(.sleep, goal: sleepGoal, color: sleepTint)
            }
            activityCard()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 13, alignment: .top), count: wide ? 2 : 1),
                      alignment: .leading, spacing: 13) {
                timelineCard()
                calorieCard()
            }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center) { heading; Spacer(minLength: 12); if tab != .settings { calendarControls } }
            VStack(alignment: .leading, spacing: 8) { heading; if tab != .settings { calendarControls } }
        }
    }

    private var heading: some View {
        TimelineView(.periodic(from: .now, by: 1)) { clock in
            let hour = Calendar.current.component(.hour, from: clock.date)
            let salutation = switch hour {
            case 4..<12: "Good morning, Aryan"
            case 12..<18: "Good afternoon, Aryan"
            default: "Good evening, Aryan"
            }
            VStack(alignment: .leading, spacing: 5) {
                if tab != .settings {
                    HStack(spacing: 8) {
                        Circle().fill(mint).frame(width: 6, height: 6)
                            .shadow(color: mint, radius: 4)
                        Text(clock.date.formatted(.dateTime.hour().minute().second()))
                            .monospacedDigit()
                        Text("·")
                        Text(displayDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year()).uppercased())
                    }
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .foregroundStyle(mint.opacity(0.85))
                }
                Text(tab == .overview ? (model.day == model.today ? salutation : "Daily briefing") : tab.rawValue)
                    .font(.system(size: 36, weight: .semibold))
                    .tracking(-1.1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                    .accessibilityAddTraits(.isHeader)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var displayDate: Date { tab.focus != nil ? focusDate : model.day }
    private var dateLimits: ClosedRange<Date> {
        guard tab.focus != nil else { return model.oldest...model.today }
        let calendar = Calendar.current
        let lower = calendar.date(from: DateComponents(year: 1900, month: 1, day: 1)) ?? model.oldest
        let upper = calendar.date(from: DateComponents(year: 2199, month: 12, day: 31)) ?? model.today
        return lower...upper
    }

    private func selectDate(_ date: Date) {
        let normalized = Calendar.current.startOfDay(for: date)
        guard dateLimits.contains(normalized) else { return }
        if tab.focus != nil { focusDate = normalized }
        else { model.day = normalized }
    }

    private func moveDate(_ component: Calendar.Component, _ offset: Int) {
        if let date = Calendar.current.date(byAdding: component, value: offset, to: displayDate) { selectDate(date) }
    }

    private var calendarControls: some View {
        HStack(spacing: 4) {
            Button { moveDate(.day, -1) } label: { Image(systemName: "chevron.left").frame(width: 40, height: 44) }
                .disabled(displayDate <= dateLimits.lowerBound).accessibilityLabel("Previous day")
            Button { datePicker = true } label: {
                Label(displayDate == model.today ? "Today" : displayDate.formatted(.dateTime.month(.abbreviated).day()), systemImage: "calendar")
                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 7).frame(height: 44)
            }
            .accessibilityLabel("Choose date")
            .popover(isPresented: $datePicker, arrowEdge: .bottom) {
                MonthJump(selected: displayDate, limits: dateLimits) { date in
                    selectDate(date)
                    datePicker = false
                }
                .presentationCompactAdaptation(.popover)
            }
            Button { moveDate(.day, 1) } label: { Image(systemName: "chevron.right").frame(width: 40, height: 44) }
                .disabled(displayDate >= dateLimits.upperBound).accessibilityLabel("Next day")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(mint)
        .padding(.horizontal, 4)
        .background(card, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(outline))
    }

    private var sourceColor: Color {
        switch model.source {
        case .none: muted
        case .sample: sunrise
        case .health, .imported, .paired: mint
        }
    }

    private var sampleBanner: some View {
        ViewThatFits(in: .horizontal) {
            HStack { sampleNotice; Spacer(); leaveSample }
            VStack(alignment: .leading, spacing: 8) { sampleNotice; leaveSample }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(sunrise.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
    }

    private var sampleNotice: some View {
        Label("Sample data", systemImage: "eye")
            .font(.subheadline.weight(.semibold)).foregroundStyle(sunrise)
    }

    private var leaveSample: some View {
        Button("Exit preview") { Task { await model.leaveSample() } }.buttonStyle(.bordered)
    }

    private var connectionCard: some View {
        panel {
            section("Make it your own", icon: "heart.text.square", color: mint)
            Text(model.canConnect
                 ? "Connect Apple Health to see your Watch activity, sleep, and calorie history."
                 : "Import export.xml from Apple Health to see your own activity, sleep, and calorie history here.")
                .font(.subheadline).foregroundStyle(muted)
            ViewThatFits(in: .horizontal) {
                HStack { sourceActions }
                VStack(alignment: .leading, spacing: 10) { sourceActions }
            }
        }
    }

    private var sourceActions: some View {
        Button("Open data settings") { tab = .settings }.buttonStyle(.bordered)
    }

    private var greeting: String {
        guard model.day == model.today else { return "Sleep telemetry" }
        switch Calendar.current.component(.hour, from: .now) {
        case 4..<12: return "Sleep telemetry"
        case 12..<18: return "Sleep telemetry"
        default: return "Sleep telemetry"
        }
    }

    private var sleepTakeaway: String {
        guard let value = selected[.sleep] else {
            return model.loading ? "Looking for recorded sleep…" : "No sleep recorded for this date."
        }
        guard let baseline = Analysis.baseline(days: model.days, before: model.day, metric: .sleep) else {
            return "Your personal baseline will appear once seven prior nights are available."
        }
        let difference = value - baseline.median
        if abs(difference) < 5 { return "Close to your usual \(Metric.duration(baseline.median)) across \(baseline.count) recorded nights." }
        return "\(Metric.duration(abs(difference))) \(difference > 0 ? "more" : "less") than usual across \(baseline.count) recorded nights."
    }

    private var wakeupSummary: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label(greeting, systemImage: "moon.stars")
                .font(.subheadline.weight(.semibold)).foregroundStyle(sleepTint)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Metric.sleep.format(selected[.sleep]))
                    .font(.system(size: 49, weight: .bold, design: .rounded)).monospacedDigit()
                    .tracking(-1.5).lineLimit(1).minimumScaleFactor(0.67)
                if selected[.sleep] != nil { Text("asleep").font(.caption.weight(.semibold)).foregroundStyle(muted) }
            }
            Text(sleepTakeaway).font(.subheadline).foregroundStyle(muted)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 285, alignment: .leading)
            if selected[.sleep] != nil {
                Button { tab = .sleep } label: {
                    Label("View sleep", systemImage: "arrow.up.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DaymarkTheme.ink)
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: DaymarkTheme.controlRadius))
                }.buttonStyle(DaymarkFeedback())
            }
        }
    }

    private func wakeupHero(matchedHeight: Bool = false) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 19) {
                wakeupSummary.frame(width: 203, alignment: .leading)
                if !selected.sleep.isEmpty { sleepStageSummary.frame(minWidth: 205, maxWidth: .infinity) }
            }
            VStack(alignment: .leading, spacing: 15) {
                wakeupSummary
                if !selected.sleep.isEmpty { sleepStageSummary }
            }
        }
        .padding(DaymarkTheme.panelInset)
        .frame(maxWidth: .infinity, minHeight: 195, maxHeight: matchedHeight ? .infinity : nil, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: DaymarkTheme.panelRadius)
                .fill(RadialGradient(colors: [Color(red: 0.193, green: 0.148, blue: 0.326), card],
                                     center: .topTrailing, startRadius: 10, endRadius: 490))
                .strokeBorder(sleepTint.opacity(0.28), lineWidth: 1)
        }
    }

    private var sleepStageSummary: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sleep stages").font(.subheadline.weight(.semibold)).foregroundStyle(DaymarkTheme.ink)
            sleepStageChart(rowHeight: 28)
        }
        .padding(13)
        .background(DaymarkTheme.inset, in: RoundedRectangle(cornerRadius: 11))
    }

    private func sleepStageChart(rowHeight: CGFloat) -> some View {
        let segments = selected.sleep.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        let totals = Dictionary(grouping: segments, by: \.stage).mapValues { $0.reduce(0) { $0 + $1.minutes } }
        let stages = SleepStage.allCases.filter { $0 != .unspecified || totals[$0] != nil }
        let height = rowHeight * CGFloat(stages.count)
        let gutter: CGFloat = 88
        let start = segments.first?.start ?? .now
        let end = segments.last?.end ?? start
        let span = max(1, end.timeIntervalSince(start))
        return VStack(spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(stages, id: \.self) { stage in
                        HStack(spacing: 4) {
                            Circle().fill(stageColor(stage)).frame(width: 5, height: 5)
                            Text(stage.rawValue).foregroundStyle(muted)
                            Spacer(minLength: 0)
                            if let minutes = totals[stage] {
                                Text(Metric.duration(minutes)).monospacedDigit().foregroundStyle(.white)
                            }
                        }
                        .font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(width: gutter, height: rowHeight)
                    }
                }
                Canvas { context, size in
                    let inset: CGFloat = 2
                    func x(_ date: Date) -> CGFloat {
                        inset + (size.width - 2 * inset) * date.timeIntervalSince(start) / span
                    }
                    for row in stages.indices {
                        let y = (CGFloat(row) + 0.5) * rowHeight
                        var grid = Path()
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(grid, with: .color(.white.opacity(0.10)), lineWidth: 1)
                    }
                    var lines: [(Path, Color)] = []
                    var previous: (end: Date, y: CGFloat)?
                    for segment in segments {
                        guard let row = stages.firstIndex(of: segment.stage) else { continue }
                        let y = (CGFloat(row) + 0.5) * rowHeight
                        let left = x(segment.start)
                        let right = x(segment.end)
                        let tone = stageColor(segment.stage)
                        let fill = Path(CGRect(x: left, y: y, width: max(0, right - left), height: size.height - y))
                        context.fill(fill, with: .linearGradient(
                            Gradient(colors: [tone.opacity(0.35), sleepTint.opacity(0.18)]),
                            startPoint: CGPoint(x: left, y: y), endPoint: CGPoint(x: left, y: size.height)
                        ))
                        if let previous, abs(segment.start.timeIntervalSince(previous.end)) < 1 {
                            var connector = Path()
                            connector.move(to: CGPoint(x: left, y: previous.y))
                            connector.addLine(to: CGPoint(x: left, y: y))
                            lines.append((connector, tone.opacity(0.64)))
                        }
                        var trace = Path()
                        trace.move(to: CGPoint(x: left, y: y))
                        trace.addLine(to: CGPoint(x: max(left + 0.15, right), y: y))
                        lines.append((trace, tone))
                        previous = (segment.end, y)
                    }
                    for (path, tone) in lines {
                        context.stroke(path, with: .color(tone), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    }
                }.frame(height: height).accessibilityHidden(true)
            }
            HStack {
                Text(start.formatted(.dateTime.hour().minute()))
                Spacer(minLength: 4)
                Text(end.formatted(.dateTime.hour().minute()))
            }.font(.caption2.monospacedDigit()).foregroundStyle(muted).padding(.leading, gutter + 10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sleep stages")
    }

    private func overview(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            commandStrip(wide: wide)
            scoreBoard(wide: wide)
            TimelineView(.everyMinute) { clock in
                let hour = Calendar.current.component(.hour, from: clock.date)
                VStack(alignment: .leading, spacing: 17) {
                    if wide {
                        switch hour {
                        case 11..<19:
                            HStack {
                                section("Productivity", icon: "scope", color: mint)
                                Spacer()
                                Button("Open Productivity") { focusDate = model.day; tab = .screen }.buttonStyle(.borderless)
                            }
                            OverviewHeroRow {
                                VStack(alignment: .leading, spacing: 17) {
                                    FocusSummaryPanel(activity: FocusDayActivity(state: workspace.state, date: model.day, wakeTime: wakeTime(for: model.day)), colorful: true)
                                    wakeupHero()
                                }
                                overviewTasks(fillHeight: true)
                            }
                        default:
                            OverviewHeroRow {
                                VStack(alignment: .leading, spacing: 17) {
                                    wakeupHero()
                                    overviewProductivitySection
                                }
                                overviewTasks(fillHeight: true)
                            }
                        }
                        OverviewHeroRow {
                            nightlyInsights(fillHeight: true)
                            overviewCalendar(matchedHeight: true)
                        }
                    } else {
                        switch hour {
                        case 11..<19:
                            overviewProductivitySection
                            wakeupHero()
                        default:
                            wakeupHero()
                            overviewProductivitySection
                        }
                        overviewTasks()
                        nightlyInsights()
                        overviewCalendar()
                    }
                }
            }
            if model.source == .none { connectionCard }
            if (model.source == .imported || model.source == .paired), selected.values.isEmpty,
               let date = model.latestRecordedDate, date != model.day {
                Button("Go to latest recorded date, \(date.formatted(.dateTime.month().day()))") { model.day = date }
                    .buttonStyle(.bordered)
            }
            HStack {
                section("Daily goals", icon: "target", color: mint)
                Spacer()
                Button("Edit goals") { tab = .settings }.buttonStyle(.plain).foregroundStyle(mint)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 11), count: wide ? 4 : 2), spacing: 11) {
                goalTile(.steps, goal: stepGoal, color: mint, colorful: true)
                goalTile(.energy, goal: energyGoal, color: sunrise, colorful: true)
                goalTile(.exercise, goal: exerciseGoal, color: coral, colorful: true)
                goalTile(.sleep, goal: sleepGoal, color: sleepTint, colorful: true)
            }
            if model.source != .none { goalWeek }
            if wide {
                OverviewHeroRow {
                    activityCard(tint: mint, fillHeight: true)
                    calorieCard(tint: sunrise, fillHeight: true)
                }
                OverviewHeroRow {
                    metricsCard(wide: true, tint: Color(red: 0.56, green: 0.55, blue: 0.94), fillHeight: true)
                    insightsCard(tint: sleepTint, fillHeight: true)
                }
                OverviewHeroRow {
                    overviewAnki(fillHeight: true)
                    timelineCard(tint: mint, fillHeight: true)
                }
            } else {
                calorieCard(tint: sunrise)
                activityCard(tint: mint)
                insightsCard(tint: sleepTint)
                metricsCard(wide: false, tint: Color(red: 0.56, green: 0.55, blue: 0.94))
                timelineCard(tint: mint)
                overviewAnki()
            }
        }
    }

    private var overviewProductivitySection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                section("Productivity", icon: "scope", color: mint)
                Spacer()
                Button("Open Productivity") { focusDate = model.day; tab = .screen }.buttonStyle(.borderless)
            }
            FocusSummaryPanel(activity: FocusDayActivity(state: workspace.state, date: model.day, wakeTime: wakeTime(for: model.day)), colorful: true)
        }
    }

    private func overviewAnki(fillHeight: Bool = false) -> some View {
        AnkiSnapshotCard(date: model.day, summary: workspace.state.ankiDays?[model.day], colorful: true, fillHeight: fillHeight)
    }

    private func overviewTasks(fillHeight: Bool = false) -> some View {
        let isToday = model.day == model.today
        let runningTask = isToday ? workspace.state.running.flatMap { active in
            workspace.state.tasks.first { $0.id == active.taskID }
        } : nil
        let items: [DailyTaskSnapshot.Item] = {
            if isToday {
                return workspace.state.tasks.map { task in
                    DailyTaskSnapshot.Item(
                        id: task.id,
                        title: task.title,
                        kind: task.kind,
                        estimate: task.estimate,
                        completed: task.completed,
                        loggedSeconds: workspace.recordedSeconds(for: task),
                        due: task.due ?? task.scheduled
                    )
                }
            }
            return workspace.state.taskHistory?[model.day]?.items ?? []
        }()
        let pending = items
            .filter { !$0.completed && $0.id != runningTask?.id }
            .sorted { lhs, rhs in
                let lhsDue = lhs.due ?? .distantFuture
                let rhsDue = rhs.due ?? .distantFuture
                if lhsDue != rhsDue { return lhsDue < rhsDue }
                if lhs.estimate != rhs.estimate { return lhs.estimate < rhs.estimate }
                return lhs.title < rhs.title
            }
        let completed = items
            .filter { $0.completed }
            .sorted { lhs, rhs in
                let lhsTime = lhs.loggedSeconds > 0 ? lhs.loggedSeconds : Double(lhs.estimate) * 60
                let rhsTime = rhs.loggedSeconds > 0 ? rhs.loggedSeconds : Double(rhs.estimate) * 60
                if lhsTime != rhsTime { return lhsTime > rhsTime }
                return lhs.title < rhs.title
            }

        return panel(fillHeight: fillHeight, tint: sleepTint) {
            HStack {
                section(isToday ? "Tasks" : "Tasks · \(model.day.formatted(.dateTime.month(.abbreviated).day()))",
                        icon: "checklist", color: sleepTint)
                Spacer()
                Button("Open") { focusDate = model.day; tab = .tasks }
                    .buttonStyle(.borderless).font(.caption)
            }

            if let runningTask {
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    let secs = workspace.recordedSeconds(for: runningTask, at: clock.date)
                    let progress = runningTask.estimate > 0 ? min(1, secs / (Double(runningTask.estimate) * 60)) : 0
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "timer").font(.caption).foregroundStyle(coral)
                            Text(runningTask.title).font(.caption.weight(.semibold)).lineLimit(1)
                            Spacer()
                            Button("Stop", systemImage: "stop.fill") {
                                workspace.toggleTimer(for: runningTask)
                            }.buttonStyle(.bordered).controlSize(.mini)
                        }
                        HStack {
                            Text("\(Metric.duration(secs / 60)) (\(Int(secs) % 60)s) / \(runningTask.estimate)m")
                            Spacer()
                            Text("\(Int((progress * 100).rounded()))%")
                        }.font(.caption2.monospacedDigit()).foregroundStyle(muted)
                        ProgressView(value: progress).tint(coral)
                    }
                    .padding(9)
                    .background(coral.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(coral.opacity(0.28)).allowsHitTesting(false))
                }
            }

            if items.isEmpty {
                Text(isToday ? "No tasks yet." : "No task snapshot for this date.")
                    .font(.caption).foregroundStyle(muted)
            } else {
                let basePending = runningTask != nil ? 3 : 5
                let baseCompleted = runningTask != nil ? 3 : 4
                let totalBudget = basePending + baseCompleted
                let pendingLimit: Int = pending.count < basePending
                    ? pending.count
                    : (completed.count < baseCompleted ? min(pending.count, totalBudget - completed.count) : basePending)
                let completedLimit: Int = completed.count < baseCompleted
                    ? completed.count
                    : (pending.count < basePending ? min(completed.count, totalBudget - pending.count) : baseCompleted)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Pending (\(pending.count))").font(.caption2.weight(.bold)).foregroundStyle(sunrise)
                    if pending.isEmpty {
                        Text("None pending.").font(.caption2).foregroundStyle(muted)
                    } else {
                        ForEach(pending.prefix(pendingLimit)) { item in
                            miniTaskRow(item, interactive: isToday)
                        }
                        if pending.count > pendingLimit {
                            Button {
                                showCompletedTasks = false
                                focusDate = model.day
                                tab = .tasks
                            } label: {
                                Label("See more (\(pending.count - pendingLimit) more)", systemImage: "arrow.up.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(sunrise)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Divider().overlay(outline).padding(.vertical, 2)

                    Text("Completed (\(completed.count))").font(.caption2.weight(.bold)).foregroundStyle(mint)
                    if completed.isEmpty {
                        Text("None completed yet.").font(.caption2).foregroundStyle(muted)
                    } else {
                        ForEach(completed.prefix(completedLimit)) { item in
                            miniTaskRow(item, interactive: isToday)
                        }
                        if completed.count > completedLimit {
                            Button {
                                showCompletedTasks = true
                                focusDate = model.day
                                tab = .tasks
                            } label: {
                                Label("See more (\(completed.count - completedLimit) more)", systemImage: "arrow.up.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(mint)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func miniTaskRow(_ item: DailyTaskSnapshot.Item, interactive: Bool) -> some View {
        let liveTask = interactive ? workspace.state.tasks.first(where: { $0.id == item.id }) : nil
        let burdenText = item.loggedSeconds >= 60
            ? "\(Metric.duration(item.loggedSeconds / 60)) / \(item.estimate)m"
            : "\(item.estimate)m"
        return HStack(spacing: 7) {
            if let liveTask {
                Button {
                    var changed = liveTask
                    changed.completed.toggle()
                    workspace.upsert(changed)
                } label: {
                    Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                        .font(.caption)
                        .foregroundStyle(item.completed ? mint : muted)
                }.buttonStyle(.plain)
            } else {
                Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                    .font(.caption)
                    .foregroundStyle(item.completed ? mint : muted)
            }
            if let liveTask, !liveTask.completed {
                Button {
                    workspace.toggleTimer(for: liveTask)
                } label: {
                    HStack(spacing: 6) {
                        Text(item.title).font(.caption.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(burdenText).font(.caption2.monospacedDigit()).foregroundStyle(muted)
                        Image(systemName: "play.fill").font(.caption2).foregroundStyle(mint)
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            } else {
                Text(item.title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(item.completed ? muted : DaymarkTheme.ink)
                Spacer(minLength: 4)
                Text(burdenText).font(.caption2.monospacedDigit()).foregroundStyle(muted).layoutPriority(1)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
    }

    private func overviewCalendar(matchedHeight: Bool = false) -> some View {
        panel(fillHeight: matchedHeight, tint: mint) {
            HStack {
                section(model.day == model.today ? "Today’s calendar" : "Calendar for the day", icon: "calendar", color: mint)
                Spacer()
                Button("Open") { focusDate = model.day; tab = .calendar }.buttonStyle(.borderless).font(.caption)
            }
            if agenda.isEmpty {
                Text(calendar.available ? "No events for this date." : "Connect Calendar in Settings.")
                    .font(.caption).foregroundStyle(muted)
            }
            if calendar.available {
                ScheduleGrid(days: [model.day], events: agenda, selected: model.day, monthMode: false,
                             pickDay: { _ in }, pickEvent: { _ in focusDate = model.day; tab = .calendar },
                             addAt: { _ in focusDate = model.day; tab = .calendar },
                             addRange: { _, _ in focusDate = model.day; tab = .calendar },
                             compact: true, fillHeight: matchedHeight)
            }
        }
        .frame(minHeight: matchedHeight ? 253 : nil)
    }

    private func nightlyInsights(fillHeight: Bool = false) -> some View {
        TimelineView(.everyMinute) { clock in
            let hour = Calendar.current.component(.hour, from: clock.date)
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: model.today)
            let tomorrowTips = (model.day == model.today && hour >= 21) ? tomorrow.flatMap { briefings.tips(for: $0) } : nil
            let dayTips = briefings.tips(for: model.day)
            panel(fillHeight: fillHeight, tint: Color(red: 0.66, green: 0.54, blue: 0.98)) {
                HStack {
                    section("Nightly insights", icon: "sparkles", color: sleepTint)
                    Spacer()
                    Button { briefingEditor = .insights } label: { Image(systemName: "plus.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Add nightly insight")
                }
                if let tomorrowTips {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Label("Tomorrow’s tips", systemImage: "moon.stars.fill")
                                .font(.subheadline.weight(.bold)).foregroundStyle(sunrise)
                            Text("9 PM preview")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(sunrise)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(sunrise.opacity(0.16), in: Capsule())
                        }
                        briefingBody(tomorrowTips, accent: sunrise)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(sunrise.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(sunrise.opacity(0.24)).allowsHitTesting(false))
                }
                if let body = dayTips {
                    if tomorrowTips != nil {
                        Text("Today’s tips")
                            .font(.subheadline.weight(.bold)).foregroundStyle(sleepTint)
                            .padding(.top, 2)
                    }
                    briefingBody(body, accent: sleepTint)
                } else if tomorrowTips == nil {
                    Text(model.day == model.today ? "Today’s tips file is unavailable." : "No tips recorded for \(model.day.formatted(date: .abbreviated, time: .omitted)).")
                        .font(.caption).foregroundStyle(muted)
                }
            }
        }
    }

    private func briefingBody(_ body: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(BriefingRow.parse(body).enumerated()), id: \.offset) { _, row in
                switch row {
                case .heading(let title):
                    briefingText(title)
                        .font(.title3.bold()).foregroundStyle(accent).accessibilityAddTraits(.isHeader)
                        .padding(.vertical, 2)
                case .bullet(let tip):
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text("•").fontWeight(.heavy).foregroundStyle(accent).accessibilityHidden(true)
                        briefingText(tip).lineSpacing(3)
                    }.font(.system(size: 13))
                case .numbered(let number, let tip):
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text(number).fontWeight(.bold).foregroundStyle(accent)
                        briefingText(tip).lineSpacing(3)
                    }.font(.system(size: 13))
                case .paragraph(let note):
                    briefingText(note).font(.system(size: 13)).lineSpacing(3).padding(.top, 3)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func briefingText(_ value: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return Text((try? AttributedString(markdown: value, options: options)) ?? AttributedString(value))
    }

    private var savedResearchIDs: Set<String> {
        Set(savedResearchRaw.split(separator: "\n").map(String.init))
    }

    private var readResearchIDs: Set<String> {
        Set(readResearchRaw.split(separator: "\n").map(String.init))
    }

    private func toggleResearchID(_ id: String, saved: Bool) {
        var set = saved ? savedResearchIDs : readResearchIDs
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
        let encoded = set.sorted().joined(separator: "\n")
        if saved { savedResearchRaw = encoded } else { readResearchRaw = encoded }
    }

    private func researchPage(wide: Bool) -> some View {
        let exactReport = briefings.researchReport(for: model.day)
        let exactEntry = briefings.entry(.research, for: model.day)
        let report = exactReport ?? (model.day == model.today ? briefings.scheduledResearch : nil)
        let entry = exactEntry ?? (model.day == model.today && report == nil ? briefings.latest(.research) : nil)
        let researchHeaderTitle = VStack(alignment: .leading, spacing: 2) {
            Text(report.map { "Research briefing · \($0.report_date)" }
                 ?? entry.map { "Research update · \($0.date.formatted(date: .abbreviated, time: .omitted))" }
                 ?? "Research · \(model.day.formatted(date: .abbreviated, time: .omitted))")
                .font(.subheadline.weight(.semibold)).foregroundStyle(DaymarkTheme.ink)
            if let report {
                let readCount = report.items.filter { readResearchIDs.contains($0.id) }.count
                Text("\(report.items.count) curated papers · \(readCount) read")
                    .font(.caption).foregroundStyle(muted)
            }
        }
        let researchHeaderButtons = HStack(spacing: 8) {
            if report == nil && entry == nil, let latest = briefings.latestResearchDate, latest != model.day {
                Button("Jump to latest (\(latest.formatted(.dateTime.month(.abbreviated).day())))") {
                    model.day = latest
                }.buttonStyle(.bordered)
            }
            Button("Add update", systemImage: "plus") { briefingEditor = .research }.buttonStyle(.bordered)
        }
        return VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    researchHeaderTitle
                    Spacer()
                    researchHeaderButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    researchHeaderTitle
                    researchHeaderButtons
                }
            }
            if let report {
                let sections = Array(Set(report.items.map { $0.section.lowercased() })).sorted()
                let savedCount = report.items.filter { savedResearchIDs.contains($0.id) }.count
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(muted)
                        TextField("Search papers, methods, or sources…", text: $researchQuery)
                            .textFieldStyle(.plain)
                        if !researchQuery.isEmpty {
                            Button { researchQuery = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(muted)
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .background(card, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(outline))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            researchFilterPill(key: "all", title: "All", count: report.items.count, icon: "square.grid.2x2", color: mint)
                            ForEach(sections, id: \.self) { sec in
                                let count = report.items.filter { $0.section.lowercased() == sec }.count
                                researchFilterPill(key: sec, title: researchSectionName(sec), count: count,
                                                   icon: researchSectionIcon(sec), color: researchSectionColor(sec))
                            }
                            researchFilterPill(key: "saved", title: "Saved", count: savedCount, icon: "bookmark.fill", color: sunrise)
                        }
                    }
                }
                let query = researchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let filtered = report.items.filter { paper in
                    let matchesSection: Bool = switch researchSectionFilter {
                    case "all": true
                    case "saved": savedResearchIDs.contains(paper.id)
                    default: paper.section.lowercased() == researchSectionFilter
                    }
                    guard matchesSection else { return false }
                    guard !query.isEmpty else { return true }
                    return paper.title.lowercased().contains(query)
                        || paper.summary.lowercased().contains(query)
                        || paper.source_title.lowercased().contains(query)
                }
                if filtered.isEmpty {
                    panel {
                        Text(report.items.isEmpty ? "This update contains no papers." : "No papers match your current filter.")
                            .foregroundStyle(muted)
                    }
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 13, alignment: .top), count: wide ? 2 : 1),
                              alignment: .leading, spacing: 13) {
                        ForEach(filtered) { paper in
                            researchPaperCard(paper)
                        }
                    }
                }
            } else if let item = entry {
                panel {
                    ForEach(item.links) { link in
                        Link(destination: link.url) {
                            Label(link.title, systemImage: "link").font(.subheadline)
                        }.foregroundStyle(mint)
                    }
                    briefingText(item.body).font(.subheadline).foregroundStyle(muted)
                }
            } else {
                panel {
                    section("No research update for this date", icon: "books.vertical", color: sleepTint)
                    Text("Use the date controls above to browse previous briefings, or jump to the latest available report.")
                        .font(.caption).foregroundStyle(muted)
                }
            }
        }
    }

    private func researchFilterPill(key: String, title: String, count: Int, icon: String, color: Color) -> some View {
        let active = researchSectionFilter == key
        return Button {
            researchSectionFilter = key
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(title)
                Text("\(count)").monospacedDigit().foregroundStyle(active ? color : muted)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(active ? color : DaymarkTheme.ink)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(active ? color.opacity(0.18) : card, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? color.opacity(0.55) : outline))
        }.buttonStyle(.plain)
    }

    private func researchPaperCard(_ paper: DailyResearchReport.Paper) -> some View {
        let tone = researchSectionColor(paper.section)
        let isSaved = savedResearchIDs.contains(paper.id)
        let isRead = readResearchIDs.contains(paper.id)
        return panel(tint: tone) {
            HStack(spacing: 8) {
                Label(researchSectionName(paper.section), systemImage: researchSectionIcon(paper.section))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tone)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(tone.opacity(0.15), in: Capsule())
                if let published = paper.published_date, !published.isEmpty {
                    Text(published).font(.caption2.monospacedDigit()).foregroundStyle(muted)
                }
                Spacer()
                Button { toggleResearchID(paper.id, saved: false) } label: {
                    Image(systemName: isRead ? "checkmark.circle.fill" : "checkmark.circle")
                        .foregroundStyle(isRead ? mint : muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isRead ? "Mark unread" : "Mark as read")
                Button { toggleResearchID(paper.id, saved: true) } label: {
                    Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(isSaved ? sunrise : muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSaved ? "Remove bookmark" : "Bookmark paper")
            }
            Text(paper.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(isRead ? muted : DaymarkTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(paper.summary)
                .font(.subheadline)
                .lineSpacing(3)
                .foregroundStyle(isRead ? muted.opacity(0.85) : DaymarkTheme.ink.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
            if let note = paper.evidence_note, !note.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle").font(.caption).foregroundStyle(tone).padding(.top, 1)
                    Text(note).font(.caption).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 8) {
                if let url = paper.url {
                    Link(destination: url) {
                        Label(paper.source_title, systemImage: "arrow.up.right")
                            .lineLimit(1)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(tone)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(tone.opacity(0.13), in: Capsule())
                    }
                }
                Spacer()
                if let kind = paper.source_type, !kind.isEmpty {
                    Text(researchSectionName(kind))
                        .font(.caption2).foregroundStyle(muted)
                }
            }
        }
    }

    private func researchSectionColor(_ section: String) -> Color {
        switch section.lowercased() {
        case "novel": sleepTint
        case "healthcare", "clinical", "medicine", "medical": mint
        case "general": sunrise
        case "agents", "coding", "engineering", "ai", "systems": coral
        default: Color(red: 0.66, green: 0.54, blue: 0.98)
        }
    }

    private func researchSectionIcon(_ section: String) -> String {
        switch section.lowercased() {
        case "novel": "sparkles"
        case "healthcare", "clinical", "medicine", "medical": "heart.text.square"
        case "general": "globe"
        case "agents", "coding", "engineering", "ai", "systems": "cpu"
        default: "doc.text"
        }
    }

    private func researchSectionName(_ section: String) -> String {
        let name = section.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    private func scoreBoard(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            section("Daymark scores", icon: "gauge.with.needle", color: sunrise)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: wide ? 4 : 2), spacing: 10) {
                ForEach(scores) { score in
                    Button { scoreTrendSelection = nil; inspectedScore = score } label: { scoreCard(score).contentShape(Rectangle()) }
                        .buttonStyle(DaymarkFeedback())
                        .accessibilityHint("Shows calculation and recent scores")
                }
            }
        }
    }

    private func commandStrip(wide: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { clock in
            commandStripContent(wide: wide, now: clock.date)
        }
    }

    private func commandStripContent(wide: Bool, now: Date) -> some View {
        let nextEvent = agenda
            .filter { !$0.allDay && $0.end > now && Calendar.current.isDate($0.start, inSameDayAs: model.day) }
            .sorted { $0.start < $1.start }
            .first
        let openTasks = workspace.state.tasks.filter { !$0.completed }
        let runningTask = workspace.state.running.flatMap { active in
            workspace.state.tasks.first { $0.id == active.taskID }.map { ($0, active.start) }
        }
        let ankiDue = workspace.state.ankiDays?[model.day]?.due
        let nextDetail: String = {
            if let event = nextEvent {
                if event.start <= now { return "\(event.title) · live" }
                let mins = max(1, Int(event.start.timeIntervalSince(now) / 60))
                let eta = mins >= 60 ? "\(mins / 60)h \(mins % 60)m" : "\(mins)m"
                return "\(event.title) · in \(eta)"
            }
            return calendar.available ? "Clear schedule" : "Connect Calendar"
        }()
        let focusLabel: String = runningTask != nil ? "ACTIVE TIMER" : "MISSIONS"
        let focusValue: String = {
            if let (task, start) = runningTask {
                let secs = Int(max(0, now.timeIntervalSince(start)))
                let timerText = String(format: "%d:%02d", secs / 60, secs % 60)
                return "\(task.title) · \(timerText)"
            }
            return openTasks.isEmpty ? "All clear" : "\(openTasks.count) open"
        }()
        let telemetryValue: String = {
            #if os(macOS)
            if workspace.phoneImportRunning || model.loading { return "Syncing…" }
            if let syncedAt = workspace.lastScreenTimeSync ?? model.lastSync {
                return "Screen Time · \(syncedAt.formatted(date: .omitted, time: .shortened))"
            }
            return model.source.rawValue
            #else
            if model.loading { return "Syncing…" }
            if let syncedAt = model.nearby.lastMacSync {
                return "Mac Sync · \(syncedAt.formatted(date: .omitted, time: .shortened))"
            }
            if let syncedAt = model.lastSync {
                return "\(model.source.rawValue) · \(syncedAt.formatted(date: .omitted, time: .shortened))"
            }
            return model.source.rawValue
            #endif
        }()
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: wide ? 4 : 2), spacing: 10) {
            hudPill(label: "NEXT UP", value: nextDetail, icon: "calendar.badge.clock", color: mint) {
                focusDate = model.day; tab = .calendar
            }
            hudPill(label: focusLabel, value: focusValue,
                    icon: runningTask != nil ? "stop.circle.fill" : "checklist",
                    color: runningTask != nil ? coral : sleepTint) {
                if let (task, _) = runningTask {
                    workspace.toggleTimer(for: task)
                } else {
                    focusDate = model.day; tab = .tasks
                }
            }
            hudPill(label: "ANKI QUEUE", value: ankiDue.map { "\($0.formatted()) due" } ?? "Synced", icon: "rectangle.on.rectangle", color: sunrise) {
                focusDate = model.day; tab = .screen
            }
            hudPill(label: "TELEMETRY", value: telemetryValue, icon: "antenna.radiowaves.left.and.right", color: sourceColor) {
                Task { await refreshNow(restartReceiver: true) }
            }
        }
    }

    private func jarvisBriefCard(wide: Bool) -> some View {
        let currentScores = scores
        let sleepScore = currentScores.first { $0.title == "Sleep & recovery" }?.points
        let exerciseScore = currentScores.first { $0.title == "Exercise" }?.points
        let activity = FocusDayActivity(state: workspace.state, date: model.day, wakeTime: wakeTime(for: model.day))
        let anki = workspace.state.ankiDays?[model.day]

        let readinessText: String = {
            if let s = sleepScore {
                if s >= 85 {
                    return exerciseScore.map { $0 >= 85 ? "Sleep & exercise both 85+. Strong day." : "Recovery is high (\(s)). Good window for intense training." }
                        ?? "Recovery is high (\(s)). Good window for intense training."
                }
                if s >= 70 { return "Moderate recovery (\(s)). Steady training and consistent focus recommended." }
                return "Recovery is low (\(s)). Prioritize lighter movement and an earlier wind-down."
            }
            return "Connect sleep telemetry to calibrate daily readiness."
        }()

        let ankiText: String = {
            if let anki {
                if let due = anki.due {
                    if due == 0 { return "All due Anki cards cleared (\(anki.uniqueCards) studied today)." }
                    let pace = anki.secondsPerAnswer ?? 8.0
                    let etaMin = max(1, Int((Double(due) * pace / 60.0).rounded()))
                    return "\(due) due cards remaining (~\(etaMin)m at \(pace.formatted(.number.precision(.fractionLength(1))))s/card)."
                }
                return "\(anki.uniqueCards) distinct Anki cards studied today."
            }
            return "Open Anki or refresh to sync today's review queue."
        }()

        let focusText: String = {
            guard activity.classified >= 15 * 60 else { return "Log 15+ min of activity to calibrate focus telemetry." }
            let study = (activity.categories[.coursework] ?? 0) + (activity.categories[.research] ?? 0)
            let share = (study + (activity.categories[.work] ?? 0) * 0.5) / activity.classified
            let pct = Int((share * 100).rounded())
            let rate = activity.distractionsPerHour.map { String(format: "%.1f/hr", $0) } ?? "0/hr"
            return "Weighted focus at \(pct)% (target 65%) · distraction rate \(rate)."
        }()

        let windowText: String = {
            guard model.day == model.today else { return "Viewing historical telemetry for \(model.day.formatted(.dateTime.month(.abbreviated).day()))." }
            guard calendar.available else { return "Connect Apple Calendar to detect open focus blocks." }
            let now = Date()
            let cutoff = Calendar.current.date(bySettingHour: 22, minute: 30, second: 0, of: model.today) ?? now.addingTimeInterval(3600)
            guard now < cutoff else { return "Past 10:30 PM — wind-down window active." }
            let upcoming = agenda
                .filter { !$0.allDay && $0.end > now && $0.start < cutoff }
                .sorted { $0.start < $1.start }
            var cursor = now
            var best: (start: Date, end: Date)?
            for event in upcoming {
                if event.start > cursor {
                    let gap = event.start.timeIntervalSince(cursor)
                    if gap >= 30 * 60 && (best == nil || gap > best!.end.timeIntervalSince(best!.start)) {
                        best = (cursor, event.start)
                    }
                }
                cursor = max(cursor, event.end)
            }
            if cutoff > cursor {
                let gap = cutoff.timeIntervalSince(cursor)
                if gap >= 30 * 60 && (best == nil || gap > best!.end.timeIntervalSince(best!.start)) {
                    best = (cursor, cutoff)
                }
            }
            if let best {
                let mins = Int(best.end.timeIntervalSince(best.start) / 60)
                return "Best open focus block: \(best.start.formatted(.dateTime.hour().minute())) – \(best.end.formatted(.dateTime.hour().minute())) (\(Metric.duration(Double(mins))))."
            }
            return "Schedule is packed until 10:30 PM."
        }()

        let items: [(title: String, detail: String, icon: String, color: Color)] = [
            ("Readiness", readinessText, "heart.text.square", sleepTint),
            ("Anki pace", ankiText, "rectangle.on.rectangle", sunrise),
            ("Focus guard", focusText, "scope", mint),
            ("Focus window", windowText, "clock.arrow.circlepath", coral)
        ]

        return panel(tint: mint) {
            HStack {
                section("System brief", icon: "cpu", color: mint)
                Spacer()
                Button {
                    commandQuery = ""
                    showCommandPalette = true
                } label: {
                    Label("Command ⌘K", systemImage: "terminal")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(mint)
                }
                .buttonStyle(.borderless)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: wide ? 2 : 1),
                      alignment: .leading, spacing: 10) {
                ForEach(items, id: \.title) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: item.icon)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(item.color)
                            .frame(width: 26, height: 26)
                            .background(item.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.caption.weight(.bold)).foregroundStyle(item.color)
                            Text(item.detail).font(.caption).foregroundStyle(DaymarkTheme.ink.opacity(0.9))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var commandPaletteSheet: some View {
        let query = commandQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        struct CommandAction: Identifiable {
            let id = UUID()
            let title: String
            let subtitle: String
            let icon: String
            let color: Color
            let run: () -> Void
        }
        var actions: [CommandAction] = DashboardTab.top.map { item in
            CommandAction(title: "Go to \(item.rawValue)", subtitle: "Switch tab", icon: item.icon, color: mint) {
                tab = item; showCommandPalette = false
            }
        }
        actions.append(contentsOf: [
            CommandAction(title: "Jump to Today", subtitle: model.today.formatted(date: .abbreviated, time: .omitted), icon: "calendar", color: sleepTint) {
                selectDate(model.today); showCommandPalette = false
            },
            CommandAction(title: "Refresh & Sync All Telemetry", subtitle: "Health, Calendar, Anki, Briefings", icon: "arrow.clockwise", color: sunrise) {
                showCommandPalette = false
                Task { await refreshNow(restartReceiver: true) }
            }
        ])
        if let firstOpen = workspace.state.tasks.first(where: { !$0.completed }) {
            let isRunning = workspace.state.running?.taskID == firstOpen.id
            actions.append(CommandAction(
                title: isRunning ? "Stop Timer: \(firstOpen.title)" : "Start Timer: \(firstOpen.title)",
                subtitle: "Task focus timer", icon: isRunning ? "stop.fill" : "play.fill", color: coral) {
                workspace.toggleTimer(for: firstOpen); showCommandPalette = false
            })
        }
        for score in scores {
            actions.append(CommandAction(
                title: "Inspect \(score.title)",
                subtitle: score.points.map { "\($0) / 100" } ?? "No score",
                icon: score.icon, color: scoreColor(score)) {
                showCommandPalette = false
                scoreTrendSelection = nil
                inspectedScore = score
            })
        }
        let filtered = query.isEmpty ? actions : actions.filter {
            $0.title.lowercased().contains(query) || $0.subtitle.lowercased().contains(query)
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "terminal").foregroundStyle(mint)
                TextField("Type a command, tab, or score…", text: $commandQuery)
                    .textFieldStyle(.plain)
                    .font(.headline)
                Button("Esc") { showCommandPalette = false }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            .padding(12)
            .background(card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(outline))
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(filtered) { item in
                        Button(action: item.run) {
                            HStack(spacing: 10) {
                                Image(systemName: item.icon).foregroundStyle(item.color).frame(width: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(DaymarkTheme.ink)
                                    Text(item.subtitle).font(.caption).foregroundStyle(muted)
                                }
                                Spacer()
                                Image(systemName: "arrow.right").font(.caption).foregroundStyle(muted)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(card.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(DaymarkFeedback())
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 480, height: 390)
        .background(backdrop)
    }

    private func hudPill(label: String, value: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 28, height: 28)
                    .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .tracking(1.1)
                        .foregroundStyle(muted)
                    Text(value)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DaymarkTheme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background {
                RoundedRectangle(cornerRadius: 11)
                    .fill(card.opacity(0.88))
                    .strokeBorder(color.opacity(0.26), lineWidth: 1)
            }
        }
        .buttonStyle(DaymarkFeedback())
    }

    private func scoreCard(_ score: WellnessScore) -> some View {
        let tone = scoreColor(score)
        let ratio = score.points.map { min(1.0, max(0.0, Double($0) / 100.0)) } ?? 0
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: score.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(tone)
                    .accessibilityHidden(true)
                Text(score.title).font(.system(size: 13, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.78)
                Spacer(minLength: 4)
                ZStack {
                    Circle().stroke(outline.opacity(0.7), lineWidth: 3)
                    if score.points != nil {
                        Circle()
                            .trim(from: 0, to: ratio)
                            .stroke(tone, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .shadow(color: tone.opacity(0.6), radius: 4)
                    }
                }
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
            }.frame(minHeight: 27, alignment: .topLeading)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(score.points.map(String.init) ?? "—")
                    .font(.system(size: 41, weight: .semibold, design: .rounded)).monospacedDigit()
                    .tracking(-1.5).minimumScaleFactor(0.65).lineLimit(1)
                if score.points != nil { Text("/ 100").font(.caption.weight(.medium)).foregroundStyle(muted) }
            }
            GeometryReader { geometry in
                Capsule().fill(outline)
                    .overlay(alignment: .leading) {
                        if let points = score.points, points > 0 {
                            Capsule().fill(tone)
                                .frame(width: geometry.size.width * CGFloat(points) / 100)
                                .shadow(color: tone.opacity(0.55), radius: 4)
                        }
                    }
            }.frame(height: 3).accessibilityHidden(true)
            Text(score.coverage).font(.caption2).lineLimit(2).foregroundStyle(muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background { DaymarkTheme.panelBackground(tint: tone) }
    }

    private func scoreColor(_ score: WellnessScore) -> Color {
        switch score.title {
        case "Sleep & recovery": sleepTint
        case "Exercise": coral
        case "Daily overall": sunrise
        default: mint
        }
    }

    private func scoreDetails(_ score: WellnessScore) -> some View {
        let color = scoreColor(score)
        let first = max(model.oldest, Calendar.current.date(byAdding: .day, value: -(scoreRange - 1), to: model.day) ?? model.day)
        let scoreWindow = scoreRange <= 7 ? 3 : scoreRange <= 30 ? 7 : 14
        let recent: [(date: Date, points: Int)]
        if score.title == "Productivity" {
            recent = (0..<scoreRange).compactMap { offset in
                guard let date = Calendar.current.date(byAdding: .day, value: offset, to: first),
                      date >= model.oldest, date <= model.day,
                      let result = productivityScore(date).points else { return nil }
                return (date, result)
            }
        } else {
            recent = model.days.filter { $0.date >= first && $0.date <= model.day }.compactMap { day in
                let dayHours = day.date == model.day ? model.hours : []
                guard let points = WellnessScores.forDay(day, history: model.days, goals: scoreGoals, productivity: productivityScore(day.date), hours: dayHours)
                    .first(where: { $0.id == score.id })?.points else { return nil }
                return (day.date, points)
            }
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Label(score.title, systemImage: score.icon).font(.title2.weight(.semibold)).foregroundStyle(color)
                    Spacer()
                    Button("Done") { inspectedScore = nil }.buttonStyle(.bordered)
                }
                Text(score.points.map { "\($0) / 100" } ?? "No score for this date")
                    .font(.system(size: 32, weight: .medium, design: .rounded)).monospacedDigit()
                Text(score.explanation).font(.subheadline).foregroundStyle(muted)
                panel {
                    section("Score breakdown", icon: "list.bullet", color: color)
                    ForEach(score.components) { input in
                        scoreBranch(input, total: score.components.filter { $0.points != nil }.reduce(0) { $0 + $1.weight })
                    }
                    Text(score.title == "Productivity" ? "Available inputs share the weight." : "Available inputs share the weight. Daily overall appears once sleep and exercise can both be scored.")
                        .font(.caption).foregroundStyle(muted)
                }
                panel {
                    section("Score timeline", icon: "chart.xyaxis.line", color: color)
                    Toggle("\(scoreWindow)-day rolling average", isOn: $showScoreAverage).font(.caption)
                    Picker("Date range", selection: $scoreRange) {
                        Text("7 days").tag(7); Text("14 days").tag(14); Text("30 days").tag(30); Text("90 days").tag(90); Text("1 year").tag(365)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .onChange(of: scoreRange) { _, _ in scoreTrendSelection = nil }

                    if recent.isEmpty {
                        missing("No \(score.title.lowercased()) scores recorded in this date range.", height: 150)
                    } else {
                        let sortedRecent = recent.sorted { $0.date < $1.date }
                        let values = sortedRecent.map { Double($0.points) }
                        let avg = values.reduce(0, +) / Double(values.count)
                        let minScore = values.min() ?? 0
                        let maxScore = values.max() ?? 100
                        let floor = max(0, minScore - 10)
                        let ceiling = min(100, maxScore + 8)
                        let rolling = showScoreAverage ? rollingScorePoints(sortedRecent, window: scoreWindow) : []
                        let highlighted = scoreTrendSelection.flatMap { date in
                            sortedRecent.first { Calendar.current.isDate($0.date, inSameDayAs: date) }
                        }
                        let end = Calendar.current.date(byAdding: .day, value: 1, to: model.day) ?? model.day.addingTimeInterval(86400)
                        HStack(alignment: .bottom) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(highlighted.map { "\($0.points)" } ?? "\(Int(avg.rounded()))")
                                    .font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
                                Text(highlighted.map { $0.date.formatted(.dateTime.month().day().year()) } ?? "\(scoreRange)-day average · \(scoreWindow)-day trend")
                                    .font(.caption).foregroundStyle(muted)
                            }
                            Spacer()
                            if let highlighted, (model.oldest...model.today).contains(highlighted.date) {
                                Button("Jump to \(highlighted.date.formatted(.dateTime.month(.abbreviated).day()))") {
                                    model.day = highlighted.date
                                    inspectedScore = nil
                                }.buttonStyle(.bordered).controlSize(.small)
                            } else {
                                Text("\(sortedRecent.count) of \(scoreRange) days").font(.caption).foregroundStyle(muted)
                            }
                        }
                        Chart {
                            ForEach(rolling) { point in
                                AreaMark(x: .value("Date", point.date, unit: .day),
                                         yStart: .value("Baseline", floor),
                                         yEnd: .value("Trend", point.value),
                                         series: .value("Segment", point.segment))
                                    .foregroundStyle(LinearGradient(colors: [color.opacity(0.34), color.opacity(0.13)], startPoint: .top, endPoint: .bottom))
                                    .interpolationMethod(.monotone)
                            }
                            RuleMark(y: .value("Goal", 85))
                                .foregroundStyle(.white.opacity(0.18))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            ForEach(sortedRecent, id: \.date) { item in
                                PointMark(x: .value("Date", item.date, unit: .day), y: .value("Score", item.points))
                                    .foregroundStyle(color.opacity(highlighted == nil || highlighted?.date == item.date ? 1 : 0.3))
                                    .symbolSize(scoreRange >= 90 ? 12 : 28)
                            }
                            ForEach(rolling) { point in
                                LineMark(x: .value("Date", point.date, unit: .day),
                                         y: .value("Trend", point.value),
                                         series: .value("Segment", point.segment))
                                    .foregroundStyle(color)
                                    .interpolationMethod(.monotone)
                                    .lineStyle(StrokeStyle(lineWidth: 2.5))
                            }
                        }
                        .chartYScale(domain: floor...ceiling, range: .plotDimension(startPadding: 0, endPadding: 0))
                        .chartXScale(domain: first...end)
                        .chartXAxis {
                            AxisMarks(values: .automatic(desiredCount: 5)) {
                                AxisGridLine().foregroundStyle(outline)
                                AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(muted)
                            }
                        }
                        .chartYAxis {
                            AxisMarks(position: .leading) {
                                AxisGridLine().foregroundStyle(outline)
                                AxisValueLabel().foregroundStyle(muted)
                            }
                        }
                        .chartXSelection(value: $scoreTrendSelection)
                        .frame(height: 185)
                        .padding(12)
                        .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
                        HStack(spacing: 22) {
                            labelValue("Low", "\(Int(minScore))", color: muted)
                            labelValue("High", "\(Int(maxScore))", color: muted)
                            labelValue("Goal", "85+", color: color)
                        }
                    }
                }
                if score.title != "Productivity" {
                    Text("Daymark scores are for personal tracking. Vitals scores measure similarity to your baseline and do not assess your health.")
                        .font(.caption).foregroundStyle(muted)
                }
            }
            .padding(22)
        }
        .frame(idealWidth: 550, idealHeight: 615)
        .background(backdrop)
        .presentationDetents([.large])
    }

    private func rollingScorePoints(_ samples: [(date: Date, points: Int)], window: Int) -> [Analysis.TrendPoint] {
        var head = 0
        var segment = 0
        var sum = 0.0
        var result: [Analysis.TrendPoint] = []
        let calendar = Calendar.current
        for i in samples.indices {
            if i > 0, (calendar.dateComponents([.day], from: samples[i - 1].date, to: samples[i].date).day ?? 0) > 14 {
                segment += 1
                head = i
                sum = 0
            }
            sum += Double(samples[i].points)
            while let limit = calendar.date(byAdding: .day, value: -(window - 1), to: samples[i].date),
                  samples[head].date < limit {
                sum -= Double(samples[head].points)
                head += 1
            }
            result.append(.init(date: samples[i].date, value: sum / Double(i - head + 1), segment: segment))
        }
        return result
    }

    private func scoreBranch(_ input: WellnessScore.Component, total: Double) -> AnyView {
        let label = HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(input.title).font(.subheadline.weight(.semibold))
                Text(input.detail).font(.caption).foregroundStyle(muted)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(input.points.map { "\(Int($0.rounded()))" } ?? "—").font(.subheadline.monospacedDigit())
                if total > 0, input.points != nil {
                    Text("\(Int((100 * input.weight / total).rounded()))% weight").font(.caption2).foregroundStyle(muted)
                }
            }
        }
        if input.children.isEmpty { return AnyView(label) }
        let childTotal = input.children.filter { $0.points != nil }.reduce(0) { $0 + $1.weight }
        return AnyView(DisclosureGroup {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(input.children) { child in scoreBranch(child, total: childTotal) }
            }.padding(.leading, 12)
        } label: { label })
    }

    private var goalWeek: some View {
        let calendar = Calendar.current
        let end = calendar.date(byAdding: .day, value: -7 * goalOffset, to: model.today) ?? model.today
        let recent = CivilGrid.week(end: end, calendar: calendar)
        let scoreRows: [(title: String, color: Color)] = [
            ("Daily overall", sunrise),
            ("Sleep & recovery", sleepTint),
            ("Exercise", coral),
            ("Productivity", mint)
        ]
        let dayScores: [Date: [String: Int?]] = Dictionary(uniqueKeysWithValues: recent.map { date in
            var map: [String: Int?] = [:]
            guard date >= model.oldest else { return (date, map) }
            let prod = productivityScore(date)
            if let day = model.days.first(where: { $0.date == date }) {
                for score in WellnessScores.forDay(day, history: model.days, goals: scoreGoals, productivity: prod) {
                    map[score.title] = score.points
                }
            }
            map["Productivity"] = prod.points
            return (date, map)
        })
        return panel {
            HStack {
                section("Goal history", icon: "calendar", color: mint)
                Spacer()
                Button("Previous week", systemImage: "chevron.left") { goalOffset += 1 }
                    .labelStyle(.iconOnly).disabled(end <= model.oldest)
                Text(end.formatted(.dateTime.month(.abbreviated).day())).font(.caption).foregroundStyle(muted)
                Button("Next week", systemImage: "chevron.right") { goalOffset = max(0, goalOffset - 1) }
                    .labelStyle(.iconOnly).disabled(goalOffset == 0)
                Button("Today") { goalOffset = 0 }.font(.caption).disabled(goalOffset == 0)
            }
            Grid(alignment: .leading, horizontalSpacing: 7, verticalSpacing: 6) {
                GridRow {
                    Text("Score").font(.caption).foregroundStyle(muted)
                    ForEach(recent, id: \.self) { date in
                        Button { if date >= model.oldest { model.day = date } } label: {
                            VStack(spacing: 2) {
                                Text(date.formatted(.dateTime.weekday(.narrow))).foregroundStyle(muted)
                                Text(date.formatted(.dateTime.day())).foregroundStyle(date == model.day ? mint : .white)
                            }.font(.caption.monospacedDigit())
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(date == model.day ? mint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain)
                            .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
                    }
                }
                ForEach(scoreRows, id: \.title) { row in
                    GridRow {
                        Text(row.title).font(.caption).lineLimit(1).minimumScaleFactor(0.72)
                        ForEach(recent, id: \.self) { date in
                            let value = dayScores[date]?[row.title] ?? nil
                            let met = value.map { $0 >= 85 }
                            Image(systemName: met.map { $0 ? "checkmark.circle.fill" : "circle" } ?? "minus")
                                .font(.caption).foregroundStyle(met == true ? row.color : muted.opacity(met == nil ? 0.46 : 0.92))
                                .frame(minWidth: 0, maxWidth: .infinity)
                                .accessibilityLabel("\(row.title), \(date.formatted(.dateTime.weekday(.wide))): \(met.map { $0 ? "85% or higher" : "below 85%" } ?? "no data")")
                        }
                    }
                }
            }
            Text("✓ 85%+    ○ Below 85%    – No data").font(.caption).foregroundStyle(muted)
        }
    }

    private func calorieCard(tint: Color? = nil, fillHeight: Bool = false) -> some View {
        panel(fillHeight: fillHeight, tint: tint) {
            section("Calories burned", icon: "flame.fill", color: sunrise)
            ForEach([Metric.energy, .restingEnergy, .totalEnergy]) { metric in
                HStack {
                    Text(metric.title).font(.subheadline).foregroundStyle(muted)
                    Spacer()
                    Text(selected[metric].map { "\(metric.format($0)) kcal" } ?? "—")
                        .font(metric == .totalEnergy ? .title2.bold() : .headline).monospacedDigit()
                        .foregroundStyle(metric == .totalEnergy ? sunrise : .white)
                }
            }
            Text("Recorded calories add active and resting calories when both are available. Today’s totals may still be updating.")
                .font(.caption).foregroundStyle(muted)
        }
    }

    private func metricsCard(wide: Bool, tint: Color? = nil, fillHeight: Bool = false) -> some View {
        panel(fillHeight: fillHeight, tint: tint) {
            section("Daily metrics", icon: "waveform.path", color: muted)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: wide ? 3 : 2), alignment: .leading, spacing: 15) {
                ForEach([Metric.sleep, .restingHeart, .breathing, .oxygen, .heart, .hrv, .fitness, .speed, .distance, .floors]) { metric in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(metric.title).font(.caption).foregroundStyle(muted)
                        Text(selected[metric].map { "\(metric.format($0)) \(metric.unit)" } ?? "—")
                            .font(.title3.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                        if let reference = adultReference(metric) {
                            Text(reference).font(.caption2).foregroundStyle(sleepTint)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func adultReference(_ metric: Metric) -> String? {
        switch metric {
        case .sleep: "Adult guidance: 7+ h per night"
        case .restingHeart: "Typical at rest: 60–100 bpm"
        case .breathing: "Typical at rest: 12–18 breaths/min"
        case .oxygen: "Typical pulse oximetry: 95–100%"
        default: nil
        }
    }

    private func stepTrendMetric(_ offset: Int) {
        let all = Metric.allCases
        guard let index = all.firstIndex(of: metric), all.indices.contains(index + offset) else { return }
        metric = all[index + offset]
    }

    private func goalTile(_ metric: Metric, goal: Int, color: Color, colorful: Bool = false) -> some View {
        let amount = selected[metric]
        let fraction = amount.map { max(0, min(1, $0 / Double(goal))) }
        let goalText = metric == .sleep ? Metric.duration(Double(goal)) : "\(goal.formatted()) \(metric == .steps ? "steps" : metric.unit)"
        return Button {
            if metric == .sleep { tab = .sleep }
            else { self.metric = metric; tab = .trends }
        } label: {
            panel(tint: colorful ? color : nil) {
                HStack(spacing: 8) {
                    ZStack {
                        Circle().stroke(color.opacity(0.16), lineWidth: 4)
                        if let fraction {
                            Circle().trim(from: 0, to: fraction).stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        Image(systemName: metric.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
                    }.frame(width: 30, height: 30).accessibilityHidden(true)
                    Text(metric == .sleep ? "Sleep" : metric.title).font(.subheadline.weight(.semibold))
                        .foregroundStyle(color)
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(metric.format(amount)).font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                    if amount != nil && (metric == .energy || metric == .exercise) {
                        Text(metric.unit).font(.caption).foregroundStyle(muted)
                    }
                }.lineLimit(1).minimumScaleFactor(0.68)
                Text(amount.map { $0 >= Double(goal) ? "Goal reached" : "Goal · \(goalText)" } ?? "Goal · \(goalText)")
                    .font(.caption).foregroundStyle(muted)
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func activityCard(tint: Color? = nil, fillHeight: Bool = false) -> some View {
        panel(fillHeight: fillHeight, tint: tint) {
            section("Activity by hour", icon: "chart.bar.xaxis", color: mint)
            if model.loadingHours { ProgressView().frame(maxWidth: .infinity, minHeight: 175) }
            else if model.hours.isEmpty { missing("Hourly activity will appear when Apple Health has data for this day.", height: 175) }
            else {
                let active = hourHover ?? hourSelection
                let matching = active.flatMap { date in
                    model.hours.first { $0.date <= date && date.timeIntervalSince($0.date) < 3600 }
                }
                let peak = model.hours.max(by: { $0.steps < $1.steps }).flatMap { $0.steps > 0 ? $0 : nil }
                Text(active.map { "Selected hour · \($0.formatted(.dateTime.hour()))" }
                     ?? peak.map { "Busiest hour · \($0.date.formatted(.dateTime.hour())) · \(Int($0.steps).formatted()) steps" }
                     ?? "Steps recorded across the day")
                    .font(.caption).foregroundStyle(muted)
                let end = Calendar.current.date(byAdding: .day, value: 1, to: model.day) ?? model.day.addingTimeInterval(86400)
                Chart(model.hours) { hour in
                    BarMark(x: .value("Hour", hour.date, unit: .hour), y: .value("Steps", hour.steps))
                        .foregroundStyle(mint.opacity(matching == nil || matching?.date == hour.date ? 0.92 : 0.28))
                        .cornerRadius(3)
                        .accessibilityLabel(hour.date.formatted(.dateTime.hour()))
                        .accessibilityValue("\(Int(hour.steps)) steps")
                }
                .chartXScale(domain: model.day...end)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .hour, count: 6)) { value in
                        if let date = value.as(Date.self), date < end {
                            AxisGridLine().foregroundStyle(outline)
                            AxisValueLabel(format: .dateTime.hour()).foregroundStyle(muted)
                        }
                    }
                }
                .chartYAxis { AxisMarks(position: .leading) { AxisGridLine().foregroundStyle(outline); AxisValueLabel().foregroundStyle(muted) } }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        if let plot = proxy.plotFrame {
                            let frame = geometry[plot]
                            Rectangle().fill(.clear).contentShape(Rectangle())
                                .gesture(SpatialTapGesture().onEnded { tap in
                                    let date = activityHour(at: tap.location, in: frame, proxy: proxy)
                                    hourSelection = date == hourSelection ? nil : date
                                })
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let point): hourHover = activityHour(at: point, in: frame, proxy: proxy)
                                    case .ended: hourHover = nil
                                    }
                                }
                        }
                    }
                }
                .frame(height: 174)
                if let active {
                    activityHourDetail(active, sample: matching)
                }
            }
        }
    }

    private func activityHour(at point: CGPoint, in frame: CGRect, proxy: ChartProxy) -> Date? {
        guard frame.contains(point),
              let date = proxy.value(atX: point.x - frame.minX, as: Date.self) else { return nil }
        return Calendar.current.dateInterval(of: .hour, for: date)?.start
    }

    private func activityHourDetail(_ start: Date, sample: Hour?) -> some View {
        let end = start.addingTimeInterval(3600)
        let workouts = model.days.flatMap(\.workouts).filter {
            $0.start < end && $0.start.addingTimeInterval($0.minutes * 60) > start
        }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Health · \(start.formatted(.dateTime.hour()))").font(.subheadline.bold())
                Spacer()
                if hourSelection != nil {
                    Button("Clear selection") { hourSelection = nil }.buttonStyle(.borderless).font(.caption)
                }
            }
            if let sample {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(Hour.detailMetrics) { metric in
                        if let value = sample[metric] {
                            labelValue(metric.title, "\(metric.format(value)) \(metric.unit)", color: mint)
                        }
                    }
                }
            }
            ForEach(workouts) { workout in
                let minutes = min(end, workout.start.addingTimeInterval(workout.minutes * 60)).timeIntervalSince(max(start, workout.start)) / 60
                HStack {
                    Label(workout.title, systemImage: "figure.run")
                    Spacer()
                    Text(Metric.duration(minutes)).foregroundStyle(muted)
                }.font(.caption)
            }
            if sample == nil && workouts.isEmpty {
                Text("No Health records for this hour.").font(.caption).foregroundStyle(muted)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(mint.opacity(0.075), in: RoundedRectangle(cornerRadius: 9))
    }

    private func insightsCard(tint: Color? = nil, fillHeight: Bool = false) -> some View {
        panel(fillHeight: fillHeight, tint: tint) {
            section("Personal insights", icon: "sparkle", color: sleepTint)
            insight(title: "Step goal streak", detail: {
                let count = Analysis.streak(days: model.days, ending: model.day, goal: Double(stepGoal))
                return count == 0 ? "No confirmed streak for this date." : "\(count) \(count == 1 ? "day" : "days") at your step goal."
            }(), icon: "target", color: mint)
            Divider().overlay(outline)
            comparisonRow(.steps, title: "Steps week over week", icon: "figure.walk", color: mint)
            Divider().overlay(outline)
            comparisonRow(.sleep, title: "Sleep week over week", icon: "moon", color: sleepTint)
        }
    }

    private func comparisonRow(_ metric: Metric, title: String, icon: String, color: Color) -> some View {
        let comparison = Analysis.comparison(days: model.days, ending: model.day, metric: metric)
        let detail: String
        if let comparison {
            let amount = abs(comparison.delta)
            let value = metric == .sleep ? Metric.duration(amount) : metric.format(amount)
            let coverage = "\(comparison.recentCount)/7 and \(comparison.priorCount)/7 days recorded"
            detail = amount < 0.5 ? "About the same. \(coverage)." : "\(value) \(comparison.delta > 0 ? "more" : "less") per day. \(coverage)."
        } else { detail = "Needs at least four recorded days in each of two completed seven-day periods." }
        return insight(title: title, detail: detail, icon: icon, color: color)
    }

    private func insight(title: String, detail: String, icon: String, color: Color) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: icon).foregroundStyle(color).frame(width: 23)
        }
    }

    private func sleep(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            panel {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        section("Sleep stages", icon: "moon.stars", color: sleepTint)
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text(Metric.sleep.format(selected[.sleep]))
                                .font(.system(size: 43, weight: .bold, design: .rounded)).monospacedDigit()
                                .minimumScaleFactor(0.65).lineLimit(1)
                            if selected[.sleep] != nil { Text("asleep").font(.subheadline).foregroundStyle(muted) }
                        }
                    }
                    Spacer(minLength: 0)
                    if let score = scores.first(where: { $0.title == "Sleep & recovery" }) {
                        Button { inspectedScore = score } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Label("Sleep score", systemImage: "gauge.with.needle")
                                    .font(.caption.weight(.semibold)).foregroundStyle(sleepTint)
                                HStack(alignment: .firstTextBaseline, spacing: 3) {
                                    Text(score.points.map(String.init) ?? "—")
                                        .font(.system(size: 49, weight: .bold, design: .rounded)).monospacedDigit()
                                    if score.points != nil {
                                        Text("/ 100").font(.caption.weight(.semibold)).foregroundStyle(sleepTint)
                                    }
                                }.lineLimit(1).minimumScaleFactor(0.65)
                            }
                            .padding(.horizontal, 13).padding(.vertical, 8)
                            .background(sleepTint.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(sleepTint.opacity(0.28)).allowsHitTesting(false))
                        }.buttonStyle(.plain)
                            .accessibilityLabel(score.points.map { "Sleep score \($0) out of 100" } ?? "Sleep score unavailable")
                            .accessibilityHint("Shows calculation and recent scores")
                    }
                }
                if let first = selected.sleep.first, let last = selected.sleep.last {
                    Text("\(first.start.formatted(.dateTime.hour().minute())) – \(last.end.formatted(.dateTime.hour().minute()))  ·  recorded window")
                        .font(.subheadline).foregroundStyle(muted)
                    sleepStageChart(rowHeight: 38)
                        .padding(12)
                        .background(.black.opacity(0.43), in: RoundedRectangle(cornerRadius: 12))
                    Text("Sleep is grouped from 6 PM the previous day to 6 PM on this date. Overlapping records count once.")
                        .font(.caption).foregroundStyle(muted)
                } else { missing("Sleep stages appear when Apple Health has sleep records for this day.", height: 130) }
            }
            panel {
                section("Sleep goal & history", icon: "target", color: sleepTint)
                labelValue("Your sleep goal", Metric.duration(Double(sleepGoal)), color: sleepTint)
                if let value = selected[.sleep] {
                    ProgressView(value: min(1, value / Double(sleepGoal))).tint(sleepTint)
                }
                let previousWeek = Calendar.current.date(byAdding: .day, value: -6, to: model.day) ?? model.day
                let recorded = model.days.filter { $0.date >= previousWeek && $0.date <= model.day }.compactMap { $0[.sleep] }
                if !recorded.isEmpty {
                    let met = recorded.filter { $0 >= Double(sleepGoal) }.count
                    insight(title: "Sleep goal over seven nights", detail: "Reached on \(met) of \(recorded.count) recorded nights.", icon: "checkmark.circle", color: sleepTint)
                }
                comparisonRow(.sleep, title: "Sleep week over week", icon: "moon", color: sleepTint)
                Button("Explore sleep trends") { metric = .sleep; tab = .trends }.buttonStyle(.bordered)
            }
        }
    }

    private var trends: some View {
        let values = completedDays.filter { $0[metric] != nil }
        let measured = values.compactMap { $0[metric] }
        let average = Analysis.average(measured)
        let minimum = measured.min() ?? 0
        let maximum = measured.max() ?? 0
        let margin = max(0.01, (maximum - minimum) * 0.12, abs(maximum) * 0.002)
        let floor = minimum - margin
        let ceiling = maximum + margin
        let window = range <= 7 ? 3 : range <= 30 ? 7 : 14
        let rolling = showTrendAverage ? Analysis.rolling(values, metric: metric, window: window) : []
        let start = Calendar.current.date(byAdding: .day, value: -(range - 1), to: model.day) ?? model.day
        let end = Calendar.current.date(byAdding: .day, value: 1, to: model.day) ?? model.day.addingTimeInterval(86400)
        let highlighted = trendSelection.flatMap { date in values.first { Calendar.current.isDate($0.date, inSameDayAs: date) } }
        let color = metric == .sleep ? sleepTint : [.heart, .restingHeart, .hrv].contains(metric) ? coral : mint
        return VStack(alignment: .leading, spacing: 16) {
            panel {
                section("Explore your history", icon: "chart.xyaxis.line", color: mint)
                HStack {
                    Button("Previous metric", systemImage: "chevron.left") { stepTrendMetric(-1) }
                        .labelStyle(.iconOnly).disabled(metric == Metric.allCases.first)
                    Picker("Metric", selection: $metric) {
                        ForEach(Metric.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.menu).onChange(of: metric) { _, _ in trendSelection = nil }
                    Button("Next metric", systemImage: "chevron.right") { stepTrendMetric(1) }
                        .labelStyle(.iconOnly).disabled(metric == Metric.allCases.last)
                    Spacer()
                }.buttonStyle(.bordered)
                Toggle("\(window)-day rolling average", isOn: $showTrendAverage).font(.caption)
                Picker("Date range", selection: $range) {
                    Text("7 days").tag(7); Text("30 days").tag(30); Text("90 days").tag(90); Text("1 year").tag(365)
                }
                .pickerStyle(.segmented)
                .onChange(of: range) { _, _ in trendSelection = nil }
                if values.isEmpty { missing("No \(metric.title.lowercased()) samples in this date range.", height: 195) }
                else {
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(metric.format(highlighted?[metric] ?? average))
                                .font(.system(size: 32, weight: .bold, design: .rounded)).monospacedDigit()
                            Text(highlighted.map { $0.date.formatted(.dateTime.month().day()) }
                                 ?? (metric == .sleep ? "Average time asleep" : "Average · \(metric.unit)"))
                                .font(.caption).foregroundStyle(muted)
                        }
                        Spacer()
                        Text("\(values.count) of \(range) days recorded").font(.caption).foregroundStyle(muted)
                    }
                    Chart {
                        ForEach(rolling) { point in
                            AreaMark(x: .value("Date", point.date, unit: .day),
                                     yStart: .value("Chart baseline", floor), yEnd: .value("Rolling average", point.value),
                                     series: .value("Segment", point.segment))
                                .foregroundStyle(LinearGradient(colors: [color.opacity(0.34), color.opacity(0.13)], startPoint: .top, endPoint: .bottom))
                                .interpolationMethod(.monotone)
                        }
                        ForEach(values) { day in
                            if let value = day[metric] {
                                PointMark(x: .value("Date", day.date, unit: .day), y: .value(metric.title, value))
                                    .foregroundStyle(color.opacity(highlighted == nil || highlighted?.id == day.id ? 1 : 0.3))
                                    .symbolSize(range >= 90 ? 11 : 27)
                                    .accessibilityLabel(day.date.formatted(date: .abbreviated, time: .omitted))
                                    .accessibilityValue(metric == .sleep ? metric.format(value) : "\(metric.format(value)) \(metric.unit)")
                            }
                        }
                        ForEach(rolling) { point in
                            LineMark(x: .value("Date", point.date, unit: .day), y: .value("Rolling average", point.value),
                                     series: .value("Segment", point.segment))
                                .foregroundStyle(color).interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 2.5))
                        }
                    }
                    .chartXScale(domain: start...end)
                    .chartYScale(domain: floor...ceiling, range: .plotDimension(startPadding: 0, endPadding: 0))
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { AxisGridLine().foregroundStyle(outline); AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(muted) } }
                    .chartYAxis { AxisMarks(position: .leading) { AxisGridLine().foregroundStyle(outline); AxisValueLabel().foregroundStyle(muted) } }
                    .chartXSelection(value: $trendSelection)
                    .frame(height: 235)
                    .padding(12)
                    .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
                    HStack(spacing: 22) {
                        labelValue("Low", metric.format(measured.min()), color: muted)
                        labelValue("High", metric.format(measured.max()), color: muted)
                    }
                }
                Text(model.day == model.today ? "Today may be incomplete. The average uses recorded values only." : "The average uses recorded values only.")
                    .foregroundStyle(muted).font(.caption)
                Button { exporting = true } label: { Label("Export date range as CSV", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered).disabled(completedDays.isEmpty)
            }
            if metric == .sleep || metric == .steps {
                panel {
                    section("Week over week", icon: "sparkle", color: sleepTint)
                    comparisonRow(metric, title: metric.title, icon: metric.icon, color: color)
                }
            }
        }
    }

    private var walks: some View {
        VStack(alignment: .leading, spacing: 16) {
            panel {
                section("Live walk", icon: "figure.walk.motion", color: mint)
                if let start = model.walkStart {
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        let seconds = max(0, Int(context.date.timeIntervalSince(start)))
                        let time = String(format: "%02d:%02d", seconds / 60, seconds % 60)
                        HStack(spacing: 22) {
                            labelValue("Elapsed", time, color: mint)
                            labelValue("Steps", model.walkSteps.formatted(), color: mint)
                            if let distance = model.walkMeters {
                                labelValue("Distance", "\(Metric.distance.format(distance / 1000)) km", color: mint)
                            }
                        }
                    }
                    Button("Finish and save walk") { model.endWalk() }.buttonStyle(.borderedProminent).tint(mint).foregroundStyle(backdrop)
                } else {
                    Text("Start a session to see steps, time and estimated distance as you walk with your iPhone.")
                        .font(.subheadline).foregroundStyle(muted)
                    #if os(iOS)
                    Button("Start walk") { model.beginWalk() }.buttonStyle(.borderedProminent).tint(mint).foregroundStyle(backdrop)
                    #else
                    Text("Available on iPhone").font(.caption.weight(.semibold)).foregroundStyle(mint)
                    #endif
                }
            }
            activityCard()
            panel {
                section("Walking detections", icon: "figure.walk", color: mint)
                if model.detections.isEmpty {
                    missing("Walking intervals appear when Apple Health has timestamped walking-speed samples.", height: 45)
                } else {
                    Text("Based on recorded walking-speed samples. Short gaps may appear in the same interval.")
                        .font(.caption).foregroundStyle(muted)
                    ForEach(model.detections) { bout in
                        let from = bout.start.formatted(.dateTime.hour().minute())
                        let to = bout.end.formatted(.dateTime.hour().minute())
                        HStack {
                            Text(from == to ? from : "\(from) – \(to)").font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(Metric.speed.format(bout.averageSpeed)) km/h avg").font(.caption).foregroundStyle(muted)
                        }
                    }
                }
            }
            timelineCard()
            panel {
                section("Daymark sessions", icon: "timer", color: mint)
                if model.visibleWalks.isEmpty {
                    missing("Live walks you save on this device appear here.", height: 42)
                } else {
                    ForEach(model.visibleWalks.map { TimelineRow(walk: $0) }) { row in
                        timelineEntry(row)
                    }
                }
            }
        }
    }

    private func timelineCard(tint: Color? = nil, fillHeight: Bool = false) -> some View {
        panel(fillHeight: fillHeight, tint: tint) {
            section("Workout timeline", icon: "clock", color: mint)
            if selected.workouts.isEmpty {
                missing("Recorded Apple Health workouts appear here.", height: 52)
            } else {
                ForEach(selected.workouts.map { TimelineRow(workout: $0) }) { row in
                    timelineEntry(row)
                }
            }
        }
    }

    private func timelineEntry(_ row: TimelineRow) -> some View {
        HStack(spacing: 10) {
            Image(systemName: row.walking ? "figure.walk" : "dumbbell").foregroundStyle(mint)
                .frame(width: 34, height: 34).background(mint.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).font(.subheadline.weight(.semibold))
                Text(row.detail).font(.caption).foregroundStyle(muted)
            }
            Spacer(minLength: 4)
            Text(row.start.formatted(.dateTime.hour().minute())).font(.caption).foregroundStyle(muted)
            if row.local {
                Button { walkToDelete = row.id } label: { Image(systemName: "trash").padding(5) }
                    .buttonStyle(.plain).foregroundStyle(muted).accessibilityLabel("Delete Daymark walk")
            }
        }
    }

    @ViewBuilder private func settingsPage(wide: Bool) -> some View {
        let healthCard = panel(fillHeight: wide) {
            section("Health data", icon: "heart.text.square", color: coral)
            HStack {
                Text(model.source.rawValue).font(.subheadline.weight(.semibold)).foregroundStyle(sourceColor)
                if let last = model.lastSync {
                    Text("Updated \(last.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(muted)
                }
            }
            if model.canConnect {
                Button(model.source == .health ? "Review Health access" : "Connect Apple Health") {
                    Task { await model.connect() }
                }.buttonStyle(.bordered)
            }
            Button("Import Apple Health XML") { importing = true }.buttonStyle(.bordered)
            Button(model.source == .sample ? "Exit sample preview" : "Explore sample data") {
                Task {
                    if model.source == .sample { await model.leaveSample() }
                    else { await model.showSample() }
                }
            }.buttonStyle(.borderless)
        }
        let syncCard = panel(fillHeight: wide) {
            section("Sync", icon: "laptopcomputer.and.iphone", color: sleepTint)
            Picker("Refresh interval", selection: $refreshMinutes) {
                Text("5 minutes").tag(5)
                Text("10 minutes").tag(10)
            }.pickerStyle(.segmented).frame(maxWidth: 240)
            Button("iPhone–Mac pairing") { pairing = true }.buttonStyle(.bordered)
            Button("Refresh and sync now") { Task { await refreshNow(restartReceiver: true) } }.buttonStyle(.bordered)
            Text("Devices reconnect on the local network. iOS controls when Daymark can refresh Health in the background.")
                .font(.caption).foregroundStyle(muted)
        }
        let screenCard = panel(fillHeight: wide) {
            section("Screen Time", icon: "desktopcomputer", color: mint)
            Text(phoneShortcutStatus).font(.caption).foregroundStyle(muted)
            #if os(macOS)
            Toggle("Track active Mac apps", isOn: Binding(get: { workspace.tracking }, set: workspace.setTracking))
            Toggle("Classify website domains in supported browsers", isOn: Binding(get: { workspace.websiteTracking }, set: workspace.setWebsiteTracking))
                .disabled(!workspace.tracking)
            Text("Daymark records foreground app use and optionally browser domains. It does not capture the screen.")
                .font(.caption).foregroundStyle(muted)
            Divider()
            phoneImportSettings
            #elseif os(iOS)
            Text("In Shortcuts, create App automations for Is Opened and Is Closed, set them to Run Immediately, and add Log Daymark App Event with the app name and matching event. Pair with your Mac using the Sync card.")
                .font(.caption).foregroundStyle(muted)
            if PhoneUsageInbox.safariAvailable {
                Text("Enable Daymark in Safari Extensions and allow the sites to track. Include Safari in the App automations.")
                    .font(.caption).foregroundStyle(muted)
            }
            #endif
        }
        let calendarCard = panel(fillHeight: wide) {
            section("Calendar & Anki", icon: "calendar", color: sleepTint)
            if let error = calendar.errorMessage { Text(error).font(.caption).foregroundStyle(sunrise) }
            Button(calendar.available ? "Refresh Calendar access" : "Connect Apple Calendar") {
                Task { await calendar.authorize() }
            }.buttonStyle(.bordered)
            #if os(macOS)
            Button("Choose Anki collection") { chooseAnki = true }.buttonStyle(.bordered)
            if workspace.ankiPath != nil {
                Button("Use automatically detected Anki collection") { workspace.setAnkiCollection(nil) }.buttonStyle(.borderless)
            }
            #endif
        }
        let briefingCard = panel(fillHeight: wide) {
            section("ChatGPT briefings", icon: "sparkles", color: sleepTint)
            Button(briefings.folderName.map { "Folder: \($0)" } ?? "Choose a briefing folder") {
                chooseBriefingFolder = true
            }.buttonStyle(.bordered)
            if briefings.folderName != nil {
                Button("Disconnect folder") { briefings.clearFolder() }.buttonStyle(.borderless)
            }
            if let message = briefings.message { Text(message).font(.caption).foregroundStyle(sunrise) }
            if let path = briefings.folderPath {
                Text(path).font(.caption2).foregroundStyle(muted).textSelection(.enabled)
            }
            Text("Use YYYY-MM-DD-insights.md or YYYY-MM-DD-research.md. Daymark checks this folder on refresh.")
                .font(.caption).foregroundStyle(muted)
        }
        let goalsCard = panel(fillHeight: wide) {
            section("Personal goals", icon: "target", color: mint)
            Stepper("Steps · \(stepGoal.formatted()) per day", value: $stepGoal, in: 1000...40000, step: 500)
            Stepper("Sleep · \(Metric.duration(Double(sleepGoal)))", value: $sleepGoal, in: 240...720, step: 15)
            Stepper("Active calories · \(energyGoal.formatted()) kcal", value: $energyGoal, in: 50...2500, step: 25)
            Stepper("Exercise · \(exerciseGoal) min", value: $exerciseGoal, in: 5...180, step: 5)
        }
        if wide {
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 14) {
                GridRow { healthCard; syncCard }
                GridRow { screenCard; goalsCard }
                GridRow { calendarCard; briefingCard }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                healthCard; syncCard; screenCard; calendarCard; briefingCard; goalsCard
            }
        }
    }

    private var pairingPage: some View {
        PairingPage(model: model, bridge: model.nearby, refresh: { await refreshNow(restartReceiver: true) }, close: { pairing = false })
            .presentationDetents([.large])
    }

    #if os(macOS)
    private var phoneImportSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Import synced iPhone Screen Time", isOn: Binding(
                get: { workspace.state.phoneImportEnabled == true }, set: workspace.setPhoneImport))
            if workspace.state.phoneImportEnabled == true {
                Text("Turn on Share Across Devices on Mac and iPhone. In Mac System Settings → Privacy & Security → Full Disk Access, allow Daymark, then quit and reopen it.")
                    .font(.caption).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                if !workspace.phoneDevices.isEmpty {
                    Picker("iPhone source", selection: Binding(
                        get: {
                            workspace.phoneDevices.contains { $0.id == workspace.state.phoneSourceID }
                                ? workspace.state.phoneSourceID : nil
                        }, set: workspace.selectPhoneSource
                    )) {
                        Text("Choose a synced device").tag(nil as String?)
                        ForEach(workspace.phoneDevices) { device in
                            let hint = device.recentApps.prefix(2).joined(separator: ", ")
                            let updated = device.latest?.formatted(date: .abbreviated, time: .shortened)
                            let parts = [device.label, updated, hint.isEmpty ? nil : hint].compactMap { $0 }
                            Text(parts.joined(separator: " · ")).tag(Optional(device.id))
                        }
                    }
                    if workspace.phoneDevices.count > 1 {
                        Text("Match the recent apps to your iPhone. Sync can deliver records in batches, so a newly opened app may take time to appear.")
                            .font(.caption).foregroundStyle(muted)
                    }
                }
                HStack {
                    Button("Check iPhone Screen Time") {
                        Task { await workspace.refreshPhoneActivity(force: true) }
                    }.buttonStyle(.bordered).disabled(workspace.phoneImportRunning)
                    if workspace.phoneImportRunning { ProgressView().controlSize(.small) }
                }
                if let status = workspace.phoneImportStatus {
                    Text(status).font(.caption).foregroundStyle(muted)
                }
            }
        }
    }
    #endif

    private func stageColor(_ stage: SleepStage) -> Color {
        switch stage {
        case .awake: coral
        case .rem: Color(red: 0.50, green: 0.82, blue: 0.79)
        case .core: sleepTint
        case .deep: Color(red: 0.45, green: 0.63, blue: 0.91)
        case .unspecified: muted
        }
    }

    private func status(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(sleepTint)
            Text(message).font(.subheadline)
            Spacer(minLength: 0)
            Button { model.message = nil } label: { Image(systemName: "xmark").padding(4) }
                .buttonStyle(.plain).accessibilityLabel("Dismiss message")
        }
        .padding(12).background(card, in: RoundedRectangle(cornerRadius: 10))
    }

    private func missing(_ text: String, height: CGFloat) -> some View {
        Text(text).font(.subheadline).foregroundStyle(muted)
            .multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: height)
    }

    private func labelValue(_ label: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(color)
            Text(value).font(.headline.weight(.bold)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func section(_ title: String, icon: String, color: Color) -> some View {
        Label {
            Text(title).font(.headline)
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func panel<Content: View>(fillHeight: Bool = false, tint: Color? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11, content: content)
            .padding(DaymarkTheme.panelInset).frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .background { DaymarkTheme.panelBackground(tint: tint) }
    }
}

private struct OverviewHeroRow: Layout {
    private let spacing: CGFloat = 13

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 850
        let sizes = widths(for: width)
        let height = max(subviews[0].sizeThatFits(.init(width: sizes.sleep, height: nil)).height,
                         subviews[1].sizeThatFits(.init(width: sizes.calendar, height: nil)).height)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = widths(for: bounds.width)
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: .init(width: sizes.sleep, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.minX + sizes.sleep + spacing, y: bounds.minY), anchor: .topLeading,
                          proposal: .init(width: sizes.calendar, height: bounds.height))
    }

    private func widths(for width: CGFloat) -> (sleep: CGFloat, calendar: CGFloat) {
        let available = max(0, width - spacing)
        let calendar = min(available * 0.45, min(310, max(280, width * 0.29)))
        return (available - calendar, calendar)
    }
}

private struct PairingPage: View {
    @ObservedObject var model: DashboardModel
    @ObservedObject var bridge: NearbySync
    let refresh: () async -> Void
    let close: () -> Void
    @State private var entered = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("iPhone–Mac Sync", systemImage: "laptopcomputer.and.iphone").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Done", action: close).buttonStyle(.bordered)
                }
                #if os(macOS)
                Text("Start pairing here, then open Daymark on your iPhone and enter the code. Keep both apps open on the same local network.")
                    .foregroundStyle(muted)
                if let code = bridge.code {
                    Text(code).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                } else {
                    Button("Start pairing") { bridge.listen() }.buttonStyle(.borderedProminent).tint(mint).foregroundStyle(backdrop)
                }
                #else
                Text("On your Mac, open Daymark → Settings → iPhone–Mac Sync → Start pairing.")
                    .foregroundStyle(muted)
                if !bridge.active {
                    TextField("Mac pairing code", text: $entered).textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    Button("Pair with Mac") { Task { await model.pairToMac(entered) } }
                        .buttonStyle(.borderedProminent).disabled(entered.isEmpty)

                } else {
                    Button("Sync now") { Task { await refresh() } }
                        .buttonStyle(.bordered).disabled(model.loading)
                }
                #endif
                Label(bridge.status, systemImage: bridge.active ? "dot.radiowaves.left.and.right" : "wifi.slash")
                    .foregroundStyle(bridge.active ? mint : muted)
                if let update = bridge.lastReceived ?? bridge.lastSent {
                    Text("Last sync \(update.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(muted)
                }
                if bridge.active {
                    Button("Stop sync") { model.stopPairing(); entered = "" }.buttonStyle(.bordered)
                }
                Text("Updates use encrypted local communication. The iPhone sends daily Health summaries, sleep stages, workouts, and hourly activity. When iOS wakes Daymark in the background, it tries to send recent Health updates to the Mac. Pairing is remembered. Task changes and recorded Mac activity sync both ways.")
                    .font(.caption).foregroundStyle(muted)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(22)
        }
        .frame(idealWidth: 570, idealHeight: 470)
        .background(backdrop)
    }
}

private struct TimelineRow: Identifiable {
    let id: UUID
    let title: String
    let start: Date
    let walking: Bool
    let local: Bool
    let detail: String

    init(workout: Workout) {
        id = workout.id
        title = workout.title
        start = workout.start
        walking = workout.walking
        local = false
        let distance = workout.distance.map { " · \(Metric.distance.format($0)) km" } ?? ""
        detail = "\(Metric.duration(workout.minutes))\(distance)"
    }

    init(walk: TrackedWalk) {
        id = walk.id
        title = "Daymark walk"
        start = walk.start
        walking = true
        local = true
        let distance = walk.meters.map { " · \(Metric.distance.format($0 / 1000)) km" } ?? ""
        detail = "\(Metric.duration(walk.seconds / 60)) · \(walk.steps.formatted()) steps\(distance)"
    }
}

private struct CSVDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        self.text = text
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
