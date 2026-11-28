import SwiftUI
import Charts
import EventKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

private let focusMint = DaymarkTheme.accent
private let focusBlue = DaymarkTheme.sleep
private let focusGold = DaymarkTheme.amber
private let focusMuted = DaymarkTheme.muted
private let focusPanel = DaymarkTheme.surface

private extension FocusKind {
    var color: Color {
        switch self {
        case .research: focusBlue
        case .coursework: Color(red: 0.753, green: 0.655, blue: 0.997)
        case .anki: focusGold
        case .work: focusMint
        case .distraction: Color(red: 0.991, green: 0.487, blue: 0.572)
        case .personal: Color(red: 0.984, green: 0.797, blue: 0.400)
        case .unknown: Color(red: 0.619, green: 0.660, blue: 0.726)
        }
    }

    var icon: String {
        switch self {
        case .research: "magnifyingglass"; case .coursework: "graduationcap"; case .anki: "rectangle.on.rectangle"
        case .work: "briefcase"; case .distraction: "play.rectangle"; case .personal: "person"; case .unknown: "questionmark.circle"
        }
    }
}

enum FocusSection: String, CaseIterable, Identifiable {
    case activity = "Productivity", tasks = "To-do List", calendar = "Calendar"
    var id: Self { self }
}

struct FocusDesk: View {
    @ObservedObject var workspace: FocusWorkspace
    @ObservedObject var calendar: CalendarWorkspace
    let date: Date
    let navigate: (Calendar.Component, Int) -> Void
    let section: FocusSection
    let selectDate: (Date) -> Void
    let openSettings: () -> Void
    @State private var activityDevice: ActivityDevice?
    @State private var screenSnapshot: (date: Date, values: ScreenTimeDay)?
    @State private var openedEvent: CalendarItem?
    @State private var hour: Date?
    @State private var showAllApps = false
    @State private var showManualBlockSheet = false
    @State private var taskDraft: FocusTask?
    @State private var deleteTask: FocusTask?
    private struct CalendarReviewPayload: Identifiable {
        let id = UUID()
        let changes: [CalendarChange]
    }
    @State private var calendarReviewPayload: CalendarReviewPayload?
    @State private var showCalendarPrompt = false
    @State private var createdMessage: String?
    @AppStorage("daymark.calendarRange") private var dateMode = 1
    @AppStorage("daymark.showCompletedTasks") private var allTasks = false
    private let civil = Calendar.current
    private var dayRange: DateInterval { civil.dateInterval(of: .day, for: date) ?? .init(start: date, duration: 86400) }
    private var showsPhoneImport: Bool { workspace.state.phoneImportEnabled == true || !(workspace.state.pairedPhoneEvents?.isEmpty ?? true) }

    private struct ScreenSnapshotKey: Equatable {
        let enabled: Bool
        let date: Date
        let revision: UInt64
    }

    private var screenSnapshotKey: ScreenSnapshotKey {
        .init(enabled: section == .activity, date: date, revision: workspace.screenTimeRevision)
    }

    private var period: DateInterval {
        switch dateMode {
        case 0: return dayRange
        case 2:
            let dates = CivilGrid.month(date, calendar: civil)
            if let first = dates.first, let last = dates.last, let end = civil.date(byAdding: .day, value: 1, to: last) {
                return DateInterval(start: first, end: end)
            }
            return dayRange
        default: return civil.dateInterval(of: .weekOfYear, for: date) ?? dayRange
        }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 17) {
            if let message = workspace.errorMessage {
                HStack {
                    Text(message).font(.caption).foregroundStyle(focusGold)
                    Spacer()
                    Button("Dismiss") { workspace.errorMessage = nil }.buttonStyle(.borderless)
                }
            }
            switch section {
            case .activity: activityPage
            case .tasks: taskPage
            case .calendar: calendarPage
            }
        }
        .onChange(of: date) { _, _ in hour = nil; showAllApps = false }
        .onChange(of: hour) { _, _ in showAllApps = false }
        .task(id: screenSnapshotKey) {
            let key = screenSnapshotKey
            guard key.enabled else { return }
            let state = workspace.state
            let calendar = civil
            let snapshot = await Task.detached(priority: .userInitiated) {
                ScreenTimeDay(state: state, date: key.date, calendar: calendar)
            }.value
            if !Task.isCancelled { screenSnapshot = (key.date, snapshot) }
        }
        .sheet(item: $openedEvent) { item in
            VStack(alignment: .leading, spacing: 11) {
                Text(item.title).font(.title2.bold())
                Text(item.allDay ? "All day" : dateSpan(item.start, item.end)).foregroundStyle(focusMuted)
                Text(item.calendar).font(.caption).foregroundStyle(focusMuted)
                if let location = item.location { Text(location).font(.subheadline) }
                Button("Done") { openedEvent = nil }.buttonStyle(.bordered)
            }.padding(22).frame(idealWidth: 350)
        }
        .task(id: period) { if section == .calendar { calendar.load(period) } }
        .onChange(of: section) { _, new in if new == .calendar { calendar.load(period) } }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            if section == .calendar { calendar.load(period) }
        }
        .sheet(item: $taskDraft) { item in
            TaskEditor(task: item, estimateFor: suggestedEstimate, save: {
                workspace.upsert($0); taskDraft = nil
            }, dismiss: { taskDraft = nil })
        }
        .confirmationDialog("Delete this task and its timer entries?", isPresented: Binding(get: { deleteTask != nil }, set: { if !$0 { deleteTask = nil } })) {
            Button("Delete task", role: .destructive) { if let deleteTask { workspace.delete(deleteTask) }; deleteTask = nil }
        }
        .sheet(isPresented: $showCalendarPrompt) {
            CalendarPromptPage(anchor: date, items: shownEvents, prepare: { changes in
                if !changes.isEmpty { calendarReviewPayload = .init(changes: changes) }
            }, close: { showCalendarPrompt = false })
        }
        .sheet(item: $calendarReviewPayload) { payload in
            CalendarReviewPage(calendar: calendar, changes: payload.changes, close: { calendarReviewPayload = nil },
                               saved: { count in
                createdMessage = count == 1 ? "Saved one Calendar change." : "Saved \(count) Calendar changes."
                calendarReviewPayload = nil
            })
        }
        .sheet(isPresented: $showManualBlockSheet) {
            ManualBlockEditor(date: date, save: { title, kind, start, end in
                workspace.addManualBlock(title: title, kind: kind, start: start, end: end)
                showManualBlockSheet = false
            }, dismiss: { showManualBlockSheet = false })
        }
        .onChange(of: showsPhoneImport) { _, enabled in
            if !enabled { activityDevice = nil }
        }
    }

    @ViewBuilder private var activityPage: some View {
        if let snapshot = screenSnapshot, snapshot.date == date {
            let values = snapshot.values.view(for: activityDevice)
            FocusSummaryPanel(activity: values.summary)
            hourPanel(snapshot.values, values: values)
            sourcePanel(hour.map { values.hourlyRows[$0] ?? [] } ?? values.rows)
            #if os(macOS)
            AnkiSnapshotCard(date: dayRange.start, summary: workspace.state.ankiDays?[dayRange.start])
            AnkiScreenAnalytics(ankiPath: workspace.ankiPath)
            #endif
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                .accessibilityLabel("Preparing Productivity")
        }
    }

    private var devicePicker: some View {
        Picker("Devices", selection: $activityDevice) {
            Text("Combined").tag(nil as ActivityDevice?)
            ForEach(ActivityDevice.allCases) { device in Text(device.rawValue).tag(Optional(device)) }
        }.pickerStyle(.segmented).frame(maxWidth: 320)
    }

    private func screenChart(_ values: ScreenTimeDay.ViewData) -> some View {
        let bars = values.bars
        let tick = values.tick
        return Chart {
            RuleMark(x: .value("Day", dayRange.start)).foregroundStyle(.clear)
            ForEach(bars) { segment in
            BarMark(x: .value("Hour", segment.hour, unit: .hour), y: .value("Minutes", segment.minutes), stacking: .standard)
                .foregroundStyle(segment.kind.color.opacity(hour == nil || hour == segment.hour ? 0.93 : 0.45))
                .accessibilityLabel(segment.kind.rawValue)
                .accessibilityValue(duration(segment.minutes * 60))
            }
            if let hour { RuleMark(x: .value("Selected hour", hour)).foregroundStyle(focusMint.opacity(0.7)) }
        }
        .chartXScale(domain: dayRange.start...dayRange.end)
        .chartYScale(domain: 0.0...(tick * 4))
        .chartPlotStyle { $0.clipped() }
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 4)) { value in
                if let time = value.as(Date.self), time < dayRange.end {
                    AxisGridLine()
                    AxisValueLabel { Text(time.formatted(.dateTime.hour())) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: (0...4).map { Double($0) * tick }) { value in
                AxisGridLine()
                if let minute = value.as(Double.self) { AxisValueLabel { Text("\(Int(minute))m") } }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let plot = proxy.plotFrame {
                    let frame = geometry[plot]
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { tap in
                            guard frame.contains(tap.location), let picked: Date = proxy.value(atX: tap.location.x - frame.minX) else { return }
                            let start = civil.dateInterval(of: .hour, for: picked)?.start
                            hour = start
                        })
                }
            }
        }
        .frame(height: 205)
    }

    private func hourPanel(_ day: ScreenTimeDay, values: ScreenTimeDay.ViewData) -> some View {
        panel("Activity by hour", icon: "chart.bar.xaxis", tone: focusBlue) {
            HStack {
                devicePicker
                Spacer()
                Button("Add time block", systemImage: "plus") { showManualBlockSheet = true }
                    .buttonStyle(.bordered)
            }
            HStack(spacing: 14) {
                ForEach(ActivityDevice.allCases) { device in
                    let seconds = day.view(for: device).summary.total
                    stat(device.rawValue, seconds > 0 ? duration(seconds) : "—", device == .mac ? focusMint : focusBlue)
                }
            }
            screenChart(values)
            if activityDevice == nil {
                Text("Mac and iPhone minutes are added together when their use overlaps.")
                    .font(.caption).foregroundStyle(focusMuted)
            }
            if values.rows.isEmpty {
                Text("No activity recorded for this date and device selection.").font(.caption).foregroundStyle(focusMuted)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], alignment: .leading, spacing: 4) {
                ForEach(FocusKind.screenCategories) { kind in
                    Label(kind.rawValue, systemImage: "circle.fill")
                        .font(.caption2).foregroundStyle(kind.color)
                }
            }
            if hour != nil {
                HStack {
                    Text(hour.map { "\($0.formatted(.dateTime.hour())) selected" } ?? "").font(.caption).foregroundStyle(focusMuted)
                    Spacer()
                    Button("Show whole day") { self.hour = nil }.buttonStyle(.borderless)
                }
            }
        }
    }

    private func sourcePanel(_ rows: [ScreenTimeDay.AppRow]) -> some View {
        let visibleRows = showAllApps ? rows : Array(rows.prefix(6))
        return LazyVStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(hour.map { "Apps & sites at \($0.formatted(.dateTime.hour()))" } ?? "Apps & sites",
                      systemImage: "rectangle.stack")
                    .font(.headline).foregroundStyle(focusGold)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Add time block", systemImage: "plus") { showManualBlockSheet = true }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            if rows.isEmpty { Text("No recorded activity for this selection.").foregroundStyle(focusMuted) }
            ForEach(visibleRows) { entry in
                let identity = entry.identity
                let kind = entry.kind
                HStack(spacing: 10) {
                    Image(systemName: kind.icon).foregroundStyle(kind.color).frame(width: 21)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(identity.name).lineLimit(1)
                        if identity.manualBlockID != nil {
                            Text("Manual time block").font(.caption).foregroundStyle(focusMuted)
                        } else if showsPhoneImport || identity.host != nil {
                            let detail = identity.host == nil ? entry.device.rawValue :
                                showsPhoneImport ? "\(identity.app) · \(entry.device.rawValue)" : identity.app
                            Text(detail).font(.caption).foregroundStyle(focusMuted)
                        }
                    }
                    Spacer()
                    Text(duration(entry.seconds)).font(.caption.monospacedDigit()).foregroundStyle(focusMuted)
                    if let manualID = identity.manualBlockID {
                        Button {
                            workspace.deleteManualBlock(manualID)
                        } label: {
                            Image(systemName: "trash").font(.caption).foregroundStyle(focusMuted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delete \(identity.name)")
                    }
                    if identity.isAnki {
                        Text(kind.rawValue)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(kind.color)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(kind.color.opacity(0.14), in: Capsule())
                            .overlay(Capsule().strokeBorder(kind.color.opacity(0.32)))
                    } else {
                        Menu {
                            ForEach(FocusKind.screenCategories) { category in
                                Button {
                                    workspace.setRule(category, for: identity)
                                } label: {
                                    Label(category.rawValue, systemImage: category.icon)
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Circle().fill(kind.color).frame(width: 6, height: 6)
                                Text(kind.rawValue)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(kind.color)
                        }
                        .menuStyle(.borderlessButton)
                        .tint(kind.color)
                        .fixedSize()
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(kind.color.opacity(0.14), in: Capsule())
                        .overlay(Capsule().strokeBorder(kind.color.opacity(0.35)).allowsHitTesting(false))
                        .accessibilityLabel("Classify \(identity.name)")
                    }
                }.font(.subheadline)
            }
            if rows.count > 6 {
                Button {
                    showAllApps.toggle()
                } label: {
                    Label(showAllApps ? "Show less" : "View more (\(rows.count - 6) more)",
                          systemImage: showAllApps ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(focusMint)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .padding(DaymarkTheme.panelInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { DaymarkTheme.panelBackground() }
    }

    private var taskPage: some View {
        let entries = workspace.state.tasks
        let planned = allTasks ? entries : entries.filter { !$0.completed }
        let scheduled = entries.filter { !$0.completed && ($0.scheduled.map { civil.isDate($0, inSameDayAs: date) } ?? false) }
        let estimate = scheduled.reduce(0) { $0 + $1.estimate }
        let actual = workspace.state.sessions.reduce(0.0) {
            $0 + max(0, min($1.end, dayRange.end).timeIntervalSince(max($1.start, dayRange.start)))
        }
        return panel("Task planner", icon: "checklist", tone: focusMint) {
            HStack {
                stat("Scheduled", duration(Double(estimate) * 60), focusBlue)
                stat("Timer logged", duration(actual), focusMint)
                Spacer()
                Button("New task", systemImage: "plus") {
                    taskDraft = FocusTask(title: "", kind: .work, estimate: 30, due: nil, scheduled: nil)
                }.buttonStyle(.borderedProminent).foregroundStyle(DaymarkTheme.canvas)
            }
            Toggle("Show completed tasks", isOn: $allTasks).font(.caption)
            if planned.isEmpty {
                Text("No tasks yet. Add a task, estimate the time, and optionally schedule it.").foregroundStyle(focusMuted)
            } else if allTasks {
                let completed = entries.filter(\.completed).sorted(by: taskOrder)
                let pending = entries.filter { !$0.completed }.sorted(by: taskOrder)
                if !completed.isEmpty {
                    Label("Completed (\(completed.count))", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.bold)).foregroundStyle(focusMint)
                    ForEach(completed) { task in taskRow(task) }
                    Divider().padding(.vertical, 4)
                }
                Label("Pending (\(pending.count))", systemImage: "circle")
                    .font(.caption.weight(.bold)).foregroundStyle(focusGold)
                ForEach(pending) { task in taskRow(task) }
            } else {
                ForEach(planned.sorted(by: taskOrder)) { task in taskRow(task) }
            }
        }
    }

    private func suggestedEstimate(_ kind: FocusKind) -> Int? {
        let grouped = Dictionary(grouping: workspace.state.sessions, by: \.taskID)
        let past = workspace.state.tasks.filter { $0.completed && $0.kind == kind }.compactMap { task -> Double? in
            guard let sessions = grouped[task.id] else { return nil }
            let duration = sessions.reduce(0) { $0 + $1.seconds }
            return duration > 0 ? duration / 60 : nil
        }.sorted()
        guard past.count >= 3 else { return nil }
        let middle = past.count / 2
        let median = past.count.isMultiple(of: 2) ? (past[middle - 1] + past[middle]) / 2 : past[middle]
        return min(1440, max(5, Int((median / 5).rounded()) * 5))
    }

    private func taskOrder(_ lhs: FocusTask, _ rhs: FocusTask) -> Bool {
        if lhs.completed != rhs.completed { return !lhs.completed }
        return (lhs.scheduled ?? lhs.due ?? .distantFuture) < (rhs.scheduled ?? rhs.due ?? .distantFuture)
    }

    private func taskRow(_ task: FocusTask) -> some View {
        let active = workspace.state.running?.taskID == task.id
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Button {
                    var changed = task; changed.completed.toggle(); workspace.upsert(changed)
                } label: { Image(systemName: task.completed ? "checkmark.circle.fill" : "circle").foregroundStyle(focusMint) }
                    .buttonStyle(.plain).accessibilityLabel(task.completed ? "Reopen \(task.title)" : "Complete \(task.title)")
                VStack(alignment: .leading, spacing: 3) {
                    Button(task.title) { taskDraft = task }.buttonStyle(.plain).font(.subheadline.weight(.semibold))
                    Text(task.kind.rawValue).font(.caption).foregroundStyle(task.kind.color)
                }
                Spacer()
                if !task.completed {
                    Button(active ? "Stop" : "Start", systemImage: active ? "stop.fill" : "play.fill") {
                        workspace.toggleTimer(for: task)
                    }.buttonStyle(.bordered)
                }
                Menu {
                    Button("Edit") { taskDraft = task }
                    if let start = task.scheduled {
                        Button("Add block to Apple Calendar") {
                            calendar.load(civil.dateInterval(of: .day, for: start) ?? period)
                            calendarReviewPayload = .init(changes: [.init(action: .create, original: nil, title: task.title, start: start,
                                                                        end: start.addingTimeInterval(Double(task.estimate) * 60), allDay: false, location: nil)])
                        }
                    }
                    Button("Delete", role: .destructive) { deleteTask = task }
                } label: { Image(systemName: "ellipsis.circle") }.fixedSize().accessibilityLabel("Task actions")
            }
            TimelineView(.periodic(from: .now, by: active ? 1 : 180)) { timeline in
                let seconds = workspace.recordedSeconds(for: task, at: timeline.date)
                HStack {
                    Text("\(duration(seconds)) logged / \(task.estimate)m planned")
                    Spacer()
                    if let scheduled = task.scheduled { Text(scheduled.formatted(.dateTime.month().day().hour().minute())) }
                    else if let due = task.due { Text("Due \(due.formatted(.dateTime.month().day()))") }
                }.font(.caption).foregroundStyle(focusMuted)
                ProgressView(value: min(1, seconds / (Double(task.estimate) * 60))).tint(task.kind.color).accessibilityHidden(true)
            }
        }.padding(11).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private var shownEvents: [CalendarItem] { calendar.events.filter { calendar.visibleCalendars.contains($0.calendarID) } }

    private var calendarPage: some View {
        panel("Apple Calendar", icon: "calendar", tone: focusBlue) {
            if calendar.available {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        calendarRangeControls
                        Spacer(minLength: 9)
                        calendarEventControls
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        calendarRangeControls
                        calendarEventControls
                    }
                }
                if let createdMessage { Text(createdMessage).font(.caption).foregroundStyle(focusMint) }
                ScheduleGrid(days: calendarDays, events: shownEvents, selected: date, monthMode: dateMode == 2,
                             pickDay: { day in
                                 selectDate(day)
                                 if dateMode == 2 { dateMode = 0 }
                             }, pickEvent: showEvent, addAt: { newEvent($0) }, addRange: { newEvent($0, end: $1) })
            } else {
                Text("Connect Apple Calendar to browse events across all calendars available on this device.")
                    .foregroundStyle(focusMuted)
                Button("Open Calendar settings", action: openSettings).buttonStyle(.bordered)
            }
            if let error = calendar.errorMessage { Text(error).font(.caption).foregroundStyle(focusGold) }
        }
    }

    private var calendarDays: [Date] {
        if dateMode == 2 { return CivilGrid.month(date, calendar: civil) }
        let count = dateMode == 0 ? 1 : 7
        return (0..<count).compactMap { civil.date(byAdding: .day, value: $0, to: period.start) }
    }

    private func newEvent(_ start: Date, end: Date? = nil) {
        calendarReviewPayload = .init(changes: [.init(action: .create, original: nil, title: "New event", start: start,
                                                    end: end ?? start.addingTimeInterval(3600), allDay: false, location: nil)])
    }

    private func showEvent(_ event: CalendarItem) {
        if event.editable {
            calendarReviewPayload = .init(changes: [.init(action: .update, original: event, title: event.title, start: event.start,
                                                        end: event.end, allDay: event.allDay, location: event.location)])
        } else { openedEvent = event }
    }

    private var calendarRangeControls: some View {
        HStack(spacing: 9) {
            HStack(spacing: 8) {
                Button { navigate(dateMode == 2 ? .month : dateMode == 1 ? .weekOfYear : .day, -1) } label: {
                    Image(systemName: "chevron.left")
                }.accessibilityLabel("Previous calendar period")
                Text(period.start.formatted(.dateTime.month(.abbreviated).day())).font(.caption.weight(.semibold))
                Button { navigate(dateMode == 2 ? .month : dateMode == 1 ? .weekOfYear : .day, 1) } label: {
                    Image(systemName: "chevron.right")
                }.accessibilityLabel("Next calendar period")
            }.buttonStyle(.borderless)
            Picker("Calendar range", selection: $dateMode) {
                Text("Day").tag(0); Text("Week").tag(1); Text("Month").tag(2)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 154)
        }.fixedSize(horizontal: true, vertical: false)
    }

    private var calendarEventControls: some View {
        HStack(spacing: 7) {
            Menu {

                ForEach(calendar.calendars) { item in
                    Button {
                        if calendar.visibleCalendars.contains(item.id) { calendar.visibleCalendars.remove(item.id) }
                        else { calendar.visibleCalendars.insert(item.id) }
                    } label: {
                        Label(item.title, systemImage: calendar.visibleCalendars.contains(item.id) ? "checkmark" : "circle")
                    }
                }
            } label: {
                Label("Calendars", systemImage: "line.3.horizontal.decrease")
                    .labelStyle(.iconOnly)
            }.fixedSize()
            Button("New event", systemImage: "plus") {
                let start = date > .now ? date.addingTimeInterval(9 * 3600) : (civil.isDateInToday(date) ? .now : date.addingTimeInterval(9 * 3600))
                calendarReviewPayload = .init(changes: [.init(action: .create, original: nil, title: "New event", start: start,
                                                            end: start.addingTimeInterval(3600), allDay: false, location: nil)])
            }.buttonStyle(.borderedProminent).foregroundStyle(DaymarkTheme.canvas)
        }.fixedSize(horizontal: true, vertical: false)
    }

}

#if os(macOS)
private struct AnkiScreenAnalytics: View {
    let ankiPath: String?
    private let civil = Calendar.current
    private struct RefreshKey: Equatable {
        let path: String?
        let revision: Int
    }
    @State private var ankiRequest = UUID()
    @State private var loadedAnkiPath: String?
    @State private var anki: AnkiProgress?
    @State private var ankiError: String?
    @State private var ankiLoading = false
    @State private var ankiSavedAt: Date?
    @State private var ankiRevision = 0
    @State private var ankiHeatDay: Date?
    @State private var ankiDueDay: Date?
    @State private var ankiDueHover: Date?
    @State private var ankiHoverDay: Date?
    @State private var ankiFuture = true
    @State private var ankiHistoryPage = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Anki analytics", systemImage: "rectangle.on.rectangle")
                    .font(.headline).foregroundStyle(focusGold).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Check review history and forecast", systemImage: "arrow.clockwise") { ankiRevision += 1 }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).disabled(ankiLoading)
            }
            if anki == nil && ankiLoading { ProgressView() }
            if let ankiError { Text(ankiError).font(.caption).foregroundStyle(focusGold) }
            if let anki {
                analyticsContext(anki)
                HStack(spacing: 9) {
                    ankiPageButton("Upcoming reviews", caption: "30-day forecast", icon: "chart.bar.fill", future: true)
                    ankiPageButton("Review history", caption: "Study heatmap", icon: "square.grid.3x3.fill", future: false)
                }
                if ankiFuture { ankiForecast(anki) } else { ankiHeatmap(anki) }
            }
        }
        .task(id: RefreshKey(path: ankiPath, revision: ankiRevision)) {
            await readAnki()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(900)) } catch { break }
                await readAnki()
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  Self.isAnki(app) else { return }
            Task {
                try? await Task.sleep(for: .seconds(4))
                ankiRevision += 1
            }
        }
    }

    private static func isAnki(_ app: NSRunningApplication) -> Bool {
        app.bundleIdentifier?.lowercased() == "net.ankiweb.dtop" || app.localizedName == "Anki"
    }

    private func readAnki() async {
        let token = UUID()
        ankiRequest = token
        ankiLoading = false
        if loadedAnkiPath != ankiPath {
            anki = nil
            ankiSavedAt = nil
            loadedAnkiPath = ankiPath
        }
        if let saved = ankiSavedAt, saved >= CachedAnkiProgress.boundary() { return }
        let file = ankiPath.map { URL(fileURLWithPath: $0) }
        if ankiSavedAt == nil {
            let cached = await Task.detached(priority: .utility) {
                DaymarkLocal.load(CachedAnkiProgress.self, file: "anki-native-v8.json")
            }.value
            guard !Task.isCancelled, ankiRequest == token else { return }
            if let cached, cached.path == file?.path {
                anki = cached.progress
                ankiSavedAt = cached.updated
                if cached.updated >= CachedAnkiProgress.boundary() { return }
            }
        }
        if ankiSavedAt != nil && !NSWorkspace.shared.runningApplications.contains(where: Self.isAnki) { return }
        ankiLoading = true
        defer { if ankiRequest == token { ankiLoading = false } }
        do {
            let result = try await Task.detached(priority: .utility) { try AnkiReader.read(file) }.value
            guard !Task.isCancelled, ankiRequest == token else { return }
            let snapshot = CachedAnkiProgress(updated: .now, path: file?.path, progress: result)
            anki = result
            ankiError = nil
            ankiSavedAt = snapshot.updated
            _ = await Task.detached(priority: .utility) {
                try? DaymarkLocal.store(snapshot, file: "anki-native-v8.json")
            }.value
        } catch {
            if !Task.isCancelled && ankiRequest == token { ankiError = error.localizedDescription }
        }
    }

    private func analyticsContext(_ progress: AnkiProgress) -> some View {
        HStack(spacing: 10) {
            Text("All-time study: \(progress.lifetimeTime.map(duration) ?? "—")")
                .font(.caption.weight(.semibold))
            Spacer(minLength: 5)
            if let date = ankiSavedAt {
                Text("History and forecast refreshed \(date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(focusMuted)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(.horizontal, 3)
    }

    private func ankiForecast(_ progress: AnkiProgress) -> some View {
        panel("Next 30 days", icon: "chart.bar.xaxis", tone: focusBlue) {
            if let forecast = progress.forecast {
                Chart(forecast) { day in
                    BarMark(x: .value("Date", day.date, unit: .day), y: .value("Review", day.reviews))
                        .foregroundStyle(focusBlue)
                    BarMark(x: .value("Date", day.date, unit: .day), y: .value("Learning", day.learning))
                        .foregroundStyle(focusGold)
                }
                .chartYScale(range: .plotDimension(startPadding: 0, endPadding: 78))
                .frame(height: 265)
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        if let plot = proxy.plotFrame {
                            let frame = geometry[plot]
                            let date = ankiDueHover ?? ankiDueDay
                            let selected = date.flatMap { day in forecast.first { civil.isDate($0.date, inSameDayAs: day) } }
                            let width: CGFloat = 168
                            ZStack(alignment: .topLeading) {
                                Rectangle().fill(.clear).contentShape(Rectangle())
                                    .gesture(SpatialTapGesture().onEnded { tap in
                                        let position = tap.location
                                        guard frame.contains(position) else { ankiDueDay = nil; return }
                                        ankiDueDay = proxy.value(atX: position.x - frame.minX, as: Date.self)
                                    })
                                    .onContinuousHover { phase in
                                        switch phase {
                                        case .active(let position):
                                            ankiDueHover = frame.contains(position) ? proxy.value(atX: position.x - frame.minX, as: Date.self) : nil
                                        case .ended: ankiDueHover = nil
                                        }
                                    }
                                if let selected,
                                   let interval = civil.dateInterval(of: .day, for: selected.date),
                                   let x = proxy.position(forX: interval.start.addingTimeInterval(interval.duration / 2)),
                                   let y = proxy.position(forY: selected.total) {
                                    VStack(spacing: 2) {
                                        Text(selected.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                                            .font(.caption).foregroundStyle(focusMuted)
                                        Text(selected.total.formatted()).font(.system(size: 29, weight: .bold, design: .rounded)).monospacedDigit()
                                        Text("scheduled cards").font(.caption2).foregroundStyle(focusBlue)
                                    }
                                    .frame(width: width, height: 76)
                                    .background(focusPanel, in: RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focusBlue.opacity(0.55)))
                                    .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                                    .position(x: min(max(frame.minX + x, width / 2), max(width / 2, geometry.size.width - width / 2)),
                                              y: max(38, frame.minY + y - 43))
                                    .allowsHitTesting(false)
                                }
                            }
                        }
                    }
                }
                HStack {
                    Label("Review", systemImage: "square.fill").foregroundStyle(focusBlue)
                    Label("Learning", systemImage: "square.fill").foregroundStyle(focusGold)
                }.font(.caption)
                Text("Scheduled cards in AnKing Step Deck and reviews. Today includes overdue cards. Future bars change as you study and can differ from Anki’s daily limits.")
                    .font(.caption).foregroundStyle(focusMuted)
            } else {
                Text("The review schedule could not be read.").foregroundStyle(focusMuted)
            }
        }
    }

    private func ankiHeatmap(_ progress: AnkiProgress) -> some View {
        let activeWeek = civil.dateInterval(of: .weekOfYear, for: progress.day)?.start ?? progress.day
        let historyStart = civil.date(byAdding: .weekOfYear, value: -(5 + 6 * ankiHistoryPage), to: activeWeek) ?? activeWeek
        let weeks = (0..<6).compactMap { civil.date(byAdding: .weekOfYear, value: $0, to: historyStart) }
        let totals = Dictionary(uniqueKeysWithValues: progress.collectionHistory.map { ($0.date, $0) })
        let chosen = ankiHoverDay ?? ankiHeatDay ?? progress.day
        return panel("Review history", icon: "calendar", tone: focusMint) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(chosen.formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.headline)
                    if chosen <= progress.day {
                        Text("\((totals[chosen]?.answers ?? 0).formatted()) answers · \(duration(totals[chosen]?.seconds ?? 0))")
                            .font(.caption).foregroundStyle(focusMuted)
                    }
                }
                Spacer()
                Button("Earlier weeks", systemImage: "chevron.left") { ankiHistoryPage += 1; ankiHeatDay = nil }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).disabled(ankiHistoryPage >= 8)
                Button("Later weeks", systemImage: "chevron.right") { ankiHistoryPage -= 1; ankiHeatDay = nil }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).disabled(ankiHistoryPage == 0)
            }.padding(10).background(focusMint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                ForEach(Array(CivilGrid.weekdays(civil).enumerated()), id: \.offset) { _, label in
                    Text(label).font(.caption2).foregroundStyle(focusMuted).lineLimit(1)
                }
                ForEach(weeks, id: \.self) { week in
                    ForEach(0..<7) { offset in
                        if let date = civil.date(byAdding: .day, value: offset, to: week) {
                            let count = date <= progress.day ? (totals[date]?.answers ?? 0) : nil
                            ankiDateButton(date, count: count, selected: date == chosen)
                        }
                    }
                }
            }
        }
    }

    private func ankiPageButton(_ title: String, caption: String, icon: String, future: Bool) -> some View {
        let color = future ? focusBlue : focusMint
        return Button {
            ankiFuture = future
            ankiDueHover = nil
            ankiDueDay = nil
            ankiHoverDay = nil
            ankiHeatDay = nil
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Label(title, systemImage: icon).font(.subheadline.bold()).foregroundStyle(color)
                Text(caption).font(.caption2).foregroundStyle(focusMuted)
            }.frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                .padding(.horizontal, 11)
                .background(color.opacity(ankiFuture == future ? 0.17 : 0.05), in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain).accessibilityAddTraits(ankiFuture == future ? .isSelected : [])
    }

    private func ankiDateButton(_ date: Date, count: Int?, selected: Bool) -> some View {
        let color = focusMint
        return Button { ankiHeatDay = date } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(civil.component(.day, from: date) == 1 ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.day()))
                    .font(.caption2).lineLimit(1)
                Text(count?.formatted() ?? "—").font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1)
            }
            .padding(5).frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
            .background(count.map { heatColor($0).opacity(0.65) } ?? .white.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? color : .clear).allowsHitTesting(false))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { ankiHoverDay = date }
            else if ankiHoverDay == date { ankiHoverDay = nil }
        }
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityValue(count.map { "\($0) answers" } ?? "Unavailable")
    }

    private func heatColor(_ count: Int) -> Color {
        switch count {
        case 0: .white.opacity(0.08)
        case 1..<25: focusMint.opacity(0.26)
        case 25..<100: focusMint.opacity(0.45)
        case 100..<200: focusMint.opacity(0.69)
        default: focusMint
        }
    }
}
#endif

struct AnkiSnapshotCard: View {
    let date: Date
    let summary: AnkiDaySummary?
    var colorful = false
    var fillHeight = false

    var body: some View {
        panel("Anki snapshot", icon: "rectangle.on.rectangle", tone: focusGold, tint: colorful ? focusGold : nil, fillHeight: fillHeight) {
            HStack {
                Text(date.formatted(.dateTime.month(.abbreviated).day()))
                Spacer()
                if let summary {
                    Text("Updated \(summary.updated.formatted(date: .abbreviated, time: .shortened))")
                }
            }.font(.caption).foregroundStyle(focusMuted)

            if let summary {
                let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(1))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 12)], alignment: .leading, spacing: 12) {
                    stat("Reviews left", summary.due?.formatted() ?? "—", focusGold)
                    stat("Reviews done", summary.answers.formatted(), focusMint)
                    stat("Study time", Metric.duration(summary.seconds / 60), focusMint)
                    stat("Time per answer", summary.secondsPerAnswer.map { $0.formatted(.number.precision(.fractionLength(1))) + "s" } ?? "—", focusBlue)
                    stat("Mature retention", summary.matureRetention?.formatted(percent) ?? "—", focusBlue)
                    stat("Young retention", summary.youngRetention?.formatted(percent) ?? "—", focusBlue)
                }
                .accessibilityElement(children: .contain)
                #if os(macOS)
                .help("AnKing Step Deck and reviews. Retention counts each card’s first scheduled review of the Anki day. Hard, Good, and Easy count as passes. Mature means the prior interval was at least 21 days.")
                #endif
            } else {
                Text("No Anki snapshot for this date. Daymark reads the collection on Mac and shares the summary with your paired iPhone.")
                    .font(.caption).foregroundStyle(focusMuted)
            }
        }
    }
}

struct FocusSummaryPanel: View {
    let activity: FocusDayActivity
    var colorful = false
    var fillHeight = false

    @ViewBuilder var body: some View {
        let total = activity.total
        let groups = FocusKind.screenCategories.compactMap { kind -> ProductivitySlice? in
            let seconds = activity.categories[kind] ?? 0
            return seconds > 0 ? ProductivitySlice(kind: kind, seconds: seconds) : nil
        }.sorted { $0.seconds > $1.seconds }
        let busiest = activity.workByHour.max { $0.value < $1.value }
        if groups.isEmpty {
            panel("Time by category", icon: "chart.pie", tone: focusBlue, tint: colorful ? focusBlue : nil, fillHeight: fillHeight) {
                Text("No tracked activity for this date and device selection.").foregroundStyle(focusMuted)
            }
        } else {
            let distribution = panel("Time by category", icon: "chart.pie", tone: focusBlue, tint: colorful ? focusBlue : nil, fillHeight: true) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        productivityPie(groups, total: total)
                        productivityLegend(groups, total: total)
                    }
                    VStack(spacing: 12) {
                        productivityPie(groups, total: total)
                        productivityLegend(groups, total: total)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            let breakdown = panel("Focus breakdown", icon: "scope", tone: focusMint, tint: colorful ? focusMint : nil, fillHeight: true) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                    stat("Productive", duration(activity.productive), focusMint)
                    stat("Productive share", (activity.productive / total).formatted(.percent.precision(.fractionLength(0))), focusMint)
                    stat("Distraction", duration(activity.distraction), FocusKind.distraction.color)
                    stat("Unclassified", duration(activity.unknown), focusMuted)
                    stat("Most productive hour", busiest?.key.formatted(.dateTime.hour()) ?? "—", focusBlue)
                    stat("Focus in that hour", busiest.map { duration($0.value) } ?? "—", focusBlue)
                }
            }
            ViewThatFits(in: .horizontal) {
                EqualHeightFocusRow {
                    distribution
                    breakdown
                }.frame(minWidth: 420, maxHeight: fillHeight ? .infinity : nil)
                VStack(spacing: 12) { distribution; breakdown }
            }
            .frame(maxHeight: fillHeight ? .infinity : nil)
        }
    }

    private struct ProductivitySlice: Identifiable {
        let kind: FocusKind
        let seconds: Double
        var id: FocusKind { kind }
    }

    private func productivityPie(_ groups: [ProductivitySlice], total: Double) -> some View {
        Chart(groups) { item in
            SectorMark(angle: .value("Time", item.seconds), innerRadius: .ratio(0.68), angularInset: 0.85)
                .cornerRadius(2).foregroundStyle(item.kind.color)
                .accessibilityLabel(item.kind.rawValue).accessibilityValue(duration(item.seconds))
        }
        .frame(width: 110, height: 110)
        .overlay {
            VStack(spacing: 1) {
                Text(duration(total)).font(.subheadline.bold().monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.65)
                Text("tracked").font(.caption2).foregroundStyle(focusMuted)
            }
            .padding(.horizontal, 12)
            .allowsHitTesting(false)
        }
    }

    private func productivityLegend(_ groups: [ProductivitySlice], total: Double) -> some View {
        VStack(spacing: 6) {
            ForEach(groups) { item in
                HStack {
                    Label(item.kind.rawValue, systemImage: item.kind.icon).foregroundStyle(item.kind.color).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(duration(item.seconds)).monospacedDigit()
                    Text((item.seconds / total).formatted(.percent.precision(.fractionLength(0))))
                        .foregroundStyle(focusMuted).monospacedDigit().frame(minWidth: 32, alignment: .trailing)
                }.font(.caption)
            }
        }.frame(minWidth: 138, maxWidth: 164)
    }

}

private func stat(_ label: String, _ value: String, _ color: Color) -> some View {
    VStack(alignment: .leading, spacing: 3) {
        Text(label).font(.caption).foregroundStyle(focusMuted)
        Text(value).font(.title2.weight(.bold)).foregroundStyle(color).monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
    }.frame(maxWidth: .infinity, alignment: .leading)
}

private func panel<Content: View>(_ title: String, icon: String, tone: Color, tint: Color? = nil, fillHeight: Bool = false,
                                  @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 12) {
        Label { Text(title).font(.headline) } icon: { Image(systemName: icon).foregroundStyle(tone) }
            .accessibilityAddTraits(.isHeader)
        content()
    }.padding(DaymarkTheme.panelInset).frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        .background { DaymarkTheme.panelBackground(tint: tint) }
}

private func duration(_ seconds: Double) -> String {
    let minutes = Int(max(0, seconds / 60))
    if seconds > 0 && minutes == 0 { return "<1m" }
    return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
}

private func dateSpan(_ start: Date, _ end: Date) -> String {
    if Calendar.current.isDate(start, inSameDayAs: end) {
        return "\(start.formatted(.dateTime.hour().minute())) – \(end.formatted(.dateTime.hour().minute()))"
    }
    return "\(start.formatted(.dateTime.month().day().hour().minute())) – \(end.formatted(.dateTime.month().day().hour().minute()))"
}

private struct TaskEditor: View {
    @State var task: FocusTask
    let estimateFor: (FocusKind) -> Int?
    let save: (FocusTask) -> Void
    let dismiss: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text(task.title.isEmpty ? "New task" : "Edit task").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Cancel", action: dismiss).buttonStyle(.bordered)
                }
                TextField("Task name", text: $task.title).textFieldStyle(.roundedBorder)
                Picker("Category", selection: $task.kind) {
                    ForEach(FocusKind.allCases) { Text($0.rawValue).tag($0) }
                }
                Stepper("Estimated time · \(task.estimate)m", value: $task.estimate, in: 5...1440, step: 5)
                if let suggestion = estimateFor(task.kind) {
                    Button("Use typical time · \(suggestion)m") { task.estimate = suggestion }
                        .buttonStyle(.borderless).font(.caption)
                }
                Toggle("Set a due date", isOn: Binding(get: { task.due != nil }, set: { task.due = $0 ? .now : nil }))
                if let due = task.due {
                    DatePicker("Due", selection: Binding(get: { task.due ?? due }, set: { task.due = $0 }), displayedComponents: .date)
                }
                Toggle("Schedule a time block", isOn: Binding(get: { task.scheduled != nil }, set: { task.scheduled = $0 ? .now : nil }))
                if let scheduled = task.scheduled {
                    DatePicker("Start", selection: Binding(get: { task.scheduled ?? scheduled }, set: { task.scheduled = $0 }))
                }
                Button("Save task") {
                    task.title = String(task.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(250))
                    save(task)
                }.buttonStyle(.borderedProminent).disabled(task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(22)
        }.frame(idealWidth: 450, idealHeight: 450)
    }
}

private struct CalendarPromptPage: View {
    let anchor: Date
    let items: [CalendarItem]
    let prepare: ([CalendarChange]) -> Void
    let close: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var instruction = ""
    @State private var response = ""
    @State private var shareContext = false
    @State private var context: [String: CalendarItem] = [:]
    @State private var didCopy = false
    @State private var notice: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Label("Plan with ChatGPT", systemImage: "sparkles").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Close", action: close).buttonStyle(.bordered)
                }
                Text("Describe your plan, copy the prompt into ChatGPT, then paste the JSON reply here. Daymark previews every calendar change before saving it.")
                    .font(.subheadline).foregroundStyle(focusMuted)
                TextEditor(text: $instruction).frame(minHeight: 72).font(.body).accessibilityLabel("Calendar instructions")
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.13)).allowsHitTesting(false))
                Toggle("Include visible event titles and times", isOn: $shareContext)
                    .onChange(of: shareContext) { _, _ in
                        didCopy = false
                        context = [:]
                    }
                Text("Include context to move or update existing events. Daymark leaves descriptions, attendees and locations out of the prompt.")
                    .font(.caption).foregroundStyle(focusMuted)
                HStack {
                    Button("Copy prompt", systemImage: "doc.on.doc") {
                        context = shareContext ? Dictionary(uniqueKeysWithValues: items.prefix(45).enumerated().map {
                            ("e\($0.offset + 1)", $0.element)
                        }) : [:]
                        copyText(CalendarPrompt.make(request: instruction, context: context, anchor: anchor))
                        didCopy = true
                        notice = "Prompt copied. Paste it into ChatGPT, then paste the reply below."
                    }.buttonStyle(.borderedProminent).disabled(instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Open ChatGPT") {
                        if let url = URL(string: "https://chatgpt.com/") { openURL(url) }
                    }.buttonStyle(.bordered)
                }
                Text("ChatGPT’s JSON reply").font(.subheadline.weight(.semibold))
                TextEditor(text: $response).frame(minHeight: 100).font(.system(.caption, design: .monospaced))
                    .accessibilityLabel("Paste the ChatGPT JSON reply")
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.13)).allowsHitTesting(false))
                Button("Preview changes") {
                    do {
                        let changes = try CalendarPrompt.parse(response, context: context)
                        if changes.isEmpty { notice = "The response contains no calendar changes."; return }
                        prepare(changes); close()
                    } catch { notice = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let notice { Text(notice).font(.caption).foregroundStyle(didCopy ? focusMint : focusGold) }
            }.padding(22)
        }.frame(idealWidth: 610, idealHeight: 540)
    }

    private func copyText(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

private struct EditableCalendarChange: Identifiable {
    let id: UUID
    let action: CalendarChange.Action
    let original: CalendarItem?
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var location: String?

    init(_ change: CalendarChange) {
        id = change.id; action = change.action; original = change.original
        title = change.title; start = change.start; end = change.end; allDay = change.allDay; location = change.location
    }

    var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && normalizedEnd > normalizedStart
    }

    private var normalizedStart: Date { allDay ? Calendar.current.startOfDay(for: start) : start }
    private var normalizedEnd: Date { allDay ? Calendar.current.startOfDay(for: end) : end }
    var value: CalendarChange {
        .init(action: action, original: original, title: String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)),
              start: normalizedStart, end: normalizedEnd, allDay: allDay, location: location)
    }
}

private struct CalendarReviewPage: View {
    @ObservedObject var calendar: CalendarWorkspace
    @State var rows: [EditableCalendarChange]
    @State private var errorMessage: String?
    let close: () -> Void
    let saved: (Int) -> Void

    init(calendar: CalendarWorkspace, changes: [CalendarChange], close: @escaping () -> Void, saved: @escaping (Int) -> Void) {
        self.calendar = calendar
        self.close = close
        self.saved = saved
        _rows = State(initialValue: changes.map(EditableCalendarChange.init))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Review calendar changes").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Cancel", action: close).buttonStyle(.bordered)
                }
                if !calendar.available {
                    Button("Connect Apple Calendar") { Task { await calendar.authorize() } }.buttonStyle(.borderedProminent)
                }
                if rows.contains(where: { $0.action == .create }) && calendar.available {
                    Picker("Add new events to", selection: Binding(get: { calendar.destination }, set: calendar.chooseDestination)) {
                        if calendar.destination.isEmpty { Text("Choose a calendar").tag("") }
                        ForEach(calendar.calendars.filter(\.writable)) { Text($0.title).tag($0.id) }
                    }
                    if calendar.destination.isEmpty {
                        Text("Choose the Google calendar if the account address isn’t shown.")
                            .font(.caption).foregroundStyle(focusMuted)
                    }
                }
                ForEach($rows) { $row in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(row.action == .create ? "New event" : "Update event",
                                  systemImage: row.action == .create ? "calendar.badge.plus" : "pencil")
                                .foregroundStyle(focusBlue).font(.subheadline.weight(.semibold))
                            Spacer()
                            Button("Remove proposal", systemImage: "xmark") { rows.removeAll { $0.id == row.id } }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                        if let original = row.original {
                            Text("\(original.title) · \(original.calendar) · \(dateSpan(original.start, original.end))")
                                .font(.caption).foregroundStyle(focusMuted)
                        }
                        TextField("Title", text: $row.title).textFieldStyle(.roundedBorder)
                        Toggle("All day", isOn: $row.allDay)
                        DatePicker("Start", selection: $row.start, displayedComponents: row.allDay ? [.date] : [.date, .hourAndMinute])
                        DatePicker(row.allDay ? "End date (exclusive)" : "End", selection: $row.end,
                                   displayedComponents: row.allDay ? [.date] : [.date, .hourAndMinute])
                        TextField("Location", text: Binding(get: { row.location ?? "" }, set: { row.location = $0 })).textFieldStyle(.roundedBorder)
                        if let conflict = calendar.events.first(where: {
                            !$0.allDay && $0.id != row.original?.id && $0.start < row.end && $0.end > row.start
                        }) {
                            Text("Overlaps \(conflict.title)").font(.caption).foregroundStyle(focusGold)
                        }
                    }
                    .padding(11).background(focusPanel, in: RoundedRectangle(cornerRadius: 10))
                }
                Button("Apply \(rows.count) \(rows.count == 1 ? "change" : "changes") to Apple Calendar") {
                    do { try calendar.apply(rows.map(\.value)); saved(rows.count) }
                    catch { errorMessage = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
                    .disabled(rows.isEmpty || !rows.allSatisfy(\.valid) || !calendar.available
                              || (rows.contains { $0.action == .create } && calendar.destination.isEmpty))
                if let message = errorMessage ?? calendar.errorMessage { Text(message).font(.caption).foregroundStyle(focusGold) }
            }.padding(22)
        }.frame(idealWidth: 610, idealHeight: 575)
    }
}

private struct EqualHeightFocusRow: Layout {
    private let spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 700
        let sizes = widths(for: width)
        let left = subviews[0].sizeThatFits(.init(width: sizes.left, height: nil)).height
        let right = subviews[1].sizeThatFits(.init(width: sizes.right, height: nil)).height
        let natural = max(left, right)
        return CGSize(width: width, height: max(natural, proposal.height ?? 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = widths(for: bounds.width)
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: .init(width: sizes.left, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.minX + sizes.left + spacing, y: bounds.minY), anchor: .topLeading,
                          proposal: .init(width: sizes.right, height: bounds.height))
    }

    private func widths(for width: CGFloat) -> (left: CGFloat, right: CGFloat) {
        let available = max(0, width - spacing)
        let left = min(400, max(230, available * 0.55))
        return (left, max(180, available - left))
    }
}

private struct ManualBlockEditor: View {
    let date: Date
    let save: (String, FocusKind, Date, Date) -> Void
    let dismiss: () -> Void
    @State private var title = ""
    @State private var kind: FocusKind = .coursework
    @State private var start: Date
    @State private var end: Date

    init(date: Date, save: @escaping (String, FocusKind, Date, Date) -> Void, dismiss: @escaping () -> Void) {
        self.date = date
        self.save = save
        self.dismiss = dismiss
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let defaultStart = calendar.date(bySettingHour: 11, minute: 0, second: 0, of: dayStart) ?? dayStart
        let defaultEnd = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: dayStart) ?? defaultStart.addingTimeInterval(3600)
        _start = State(initialValue: defaultStart)
        _end = State(initialValue: defaultEnd)
    }

    private var dayBounds: ClosedRange<Date> {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        return dayStart...dayEnd
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Add untracked time block", systemImage: "clock.badge.plus")
                .font(.headline).foregroundStyle(focusMint)
            Text("Log offline study, class time, or work when you weren’t using your computer.")
                .font(.caption).foregroundStyle(focusMuted)
            TextField("Activity (e.g. Class, Homework, Reading)", text: $title)
                .textFieldStyle(.roundedBorder)
            VStack(alignment: .leading, spacing: 6) {
                Text("Category").font(.caption).foregroundStyle(focusMuted)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) {
                    ForEach(FocusKind.screenCategories) { category in
                        let selected = kind == category
                        Button {
                            kind = category
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: category.icon)
                                Text(category.rawValue).lineLimit(1)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(selected ? category.color : focusMuted)
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(selected ? category.color.opacity(0.18) : focusPanel, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? category.color : .white.opacity(0.08)))
                        }.buttonStyle(.plain)
                    }
                }
            }
            HStack(spacing: 12) {
                DatePicker("Start", selection: $start, in: dayBounds, displayedComponents: [.hourAndMinute])
                DatePicker("End", selection: $end, in: dayBounds, displayedComponents: [.hourAndMinute])
            }
            if end <= start {
                Text("End time must be after start time.").font(.caption).foregroundStyle(FocusKind.distraction.color)
            }
            HStack {
                Button("Cancel", action: dismiss)
                Spacer()
                Button("Add block") {
                    save(title, kind, start, end)
                }
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || end <= start)
            }
        }
        .padding(22)
        .frame(idealWidth: 460)
    }
}
