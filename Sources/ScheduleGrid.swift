import SwiftUI
#if os(iOS)
import UIKit
#endif

enum CivilGrid {
    static func week(end: Date, calendar: Calendar = .current) -> [Date] {
        (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: calendar.startOfDay(for: end)) }
    }

    static func month(_ date: Date, calendar: Calendar = .current) -> [Date] {
        guard let interval = calendar.dateInterval(of: .month, for: date),
              let first = calendar.dateInterval(of: .weekOfYear, for: interval.start)?.start,
              let lastWithin = calendar.date(byAdding: .day, value: -1, to: interval.end),
              let end = calendar.dateInterval(of: .weekOfYear, for: lastWithin)?.end else { return [] }
        let count = calendar.dateComponents([.day], from: first, to: end).day ?? 35
        return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    }

    static func weekdays(_ calendar: Calendar = .current) -> [String] {
        let labels = calendar.shortStandaloneWeekdaySymbols
        let shift = (calendar.firstWeekday - 1) % labels.count
        return Array(labels[shift...] + labels[..<shift])
    }
}

struct TimePlacement: Identifiable {
    let event: CalendarItem
    let start: Double
    let end: Double
    let lane: Int
    let lanes: Int
    var id: String { event.id }
}

struct AllDayPlacement: Identifiable {
    let event: CalendarItem
    let first: Int
    let last: Int
    let lane: Int
    var id: String { event.id }
}

enum ScheduleLayout {
    static func dragRange(from first: Double, to last: Double, hourHeight: Double,
                          day: Date, calendar: Calendar = .current) -> DateInterval? {
        guard hourHeight > 0 else { return nil }
        let low = min(first, last) * 60 / hourHeight
        let high = max(first, last) * 60 / hourHeight
        let begin = max(0, min(1425, Int(floor(low / 15)) * 15))
        let finish = min(1440, max(begin + 15, Int(ceil(high / 15)) * 15))
        func time(_ minutes: Int) -> Date? {
            if minutes == 1440 { return calendar.date(byAdding: .day, value: 1, to: day) }
            return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
        }
        guard let start = time(begin), let end = time(finish), end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    static func timed(_ events: [CalendarItem], on date: Date, calendar: Calendar = .current) -> [TimePlacement] {
        guard let span = calendar.dateInterval(of: .day, for: date) else { return [] }
        func wallMinutes(_ time: Date) -> Double {
            if time <= span.start { return 0 }
            if time >= span.end { return 1440 }
            let parts = calendar.dateComponents([.hour, .minute, .second], from: time)
            let seconds = Double(parts.second ?? 0) / 60
            return Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0)) + seconds
        }
        var items: [(event: CalendarItem, start: Double, end: Double)] = []
        for event in events where !event.allDay && event.start < span.end && event.end > span.start {
            let start = wallMinutes(event.start)
            let end = min(1440.0, max(start + 15, wallMinutes(event.end)))
            items.append((event, start, end))
        }
        items.sort { lhs, rhs in
            if lhs.start == rhs.start { return lhs.end > rhs.end }
            return lhs.start < rhs.start
        }
        var result: [TimePlacement] = []
        var group: [(CalendarItem, Double, Double, Int)] = []
        var occupied: [Double] = []
        var groupEnd = -1.0
        func flush() {
            let width = max(1, occupied.count)
            result += group.map { TimePlacement(event: $0.0, start: $0.1, end: $0.2, lane: $0.3, lanes: width) }
            group = []
            occupied = []
            groupEnd = -1
        }
        for (event, start, end) in items {
            if start >= groupEnd { flush() }
            let lane = occupied.firstIndex(where: { $0 <= start }) ?? occupied.count
            if lane == occupied.count { occupied.append(end) }
            else { occupied[lane] = end }
            group.append((event, start, end, lane))
            groupEnd = max(groupEnd, end)
        }
        flush()
        return result
    }

    static func allDay(_ events: [CalendarItem], days: [Date], calendar: Calendar = .current) -> [AllDayPlacement] {
        let dates = days.compactMap { calendar.dateInterval(of: .day, for: $0) }
        let ranges = events.filter(\.allDay).compactMap { event -> (CalendarItem, Int, Int)? in
            let visible = dates.indices.filter { event.start < dates[$0].end && event.end > dates[$0].start }
            guard let first = visible.first, let last = visible.last else { return nil }
            return (event, first, last)
        }.sorted { lhs, rhs in lhs.1 == rhs.1 ? lhs.2 > rhs.2 : lhs.1 < rhs.1 }
        var lanes: [Int] = []
        return ranges.map { event, first, last in
            let row = lanes.firstIndex(where: { $0 < first }) ?? lanes.count
            if row == lanes.count { lanes.append(last) } else { lanes[row] = last }
            return AllDayPlacement(event: event, first: first, last: last, lane: row)
        }
    }
}

private let scheduleLine = DaymarkTheme.line
private let scheduleMuted = DaymarkTheme.muted
private let scheduleMint = DaymarkTheme.accent

struct MonthJump: View {
    let selected: Date
    let limits: ClosedRange<Date>
    let choose: (Date) -> Void
    @State private var month: Date
    private let calendar = Calendar.current

    init(selected: Date, limits: ClosedRange<Date>, choose: @escaping (Date) -> Void) {
        self.selected = selected
        self.limits = limits
        self.choose = choose
        _month = State(initialValue: selected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(month.formatted(.dateTime.month(.wide).year())).font(.headline)
                Spacer()
                monthButton(-1, "chevron.left", "Previous month")
                monthButton(1, "chevron.right", "Next month")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 5) {
                ForEach(Array(CivilGrid.weekdays(calendar).enumerated()), id: \.offset) { _, name in
                    Text(name.prefix(3)).font(.caption).foregroundStyle(scheduleMuted)
                }
                ForEach(CivilGrid.month(month, calendar: calendar), id: \.self) { date in
                    let current = calendar.isDate(date, equalTo: month, toGranularity: .month)
                    Button { choose(date) } label: {
                        Text(date.formatted(.dateTime.day())).font(.subheadline.monospacedDigit())
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .foregroundStyle(date == selected ? .black : current ? .white : scheduleMuted)
                            .background(date == selected ? scheduleMint : calendar.isDateInToday(date) ? scheduleMint.opacity(0.20) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .disabled(!limits.contains(date))
                    .opacity(limits.contains(date) ? 1 : 0.38)
                    .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
                }
            }
            Button("Today") { choose(calendar.startOfDay(for: .now)) }
                .buttonStyle(.borderless).foregroundStyle(scheduleMint)
        }
        .padding(15)
        .frame(width: 322)
    }

    private func monthButton(_ offset: Int, _ icon: String, _ title: String) -> some View {
        Button {
            if let move = calendar.date(byAdding: .month, value: offset, to: month) { month = move }
        } label: { Image(systemName: icon).frame(width: 28, height: 28) }
        .buttonStyle(.borderless).accessibilityLabel(title)
    }
}

struct ScheduleGrid: View {
    let days: [Date]
    let events: [CalendarItem]
    let selected: Date
    let monthMode: Bool
    let pickDay: (Date) -> Void
    let pickEvent: (CalendarItem) -> Void
    let addAt: (Date) -> Void
    let addRange: (Date, Date) -> Void
    var compact = false
    var fillHeight = false
    private let calendar = Calendar.current
    private let gutter: CGFloat = 51
    private var hourHeight: CGFloat { compact ? 29 : 37 }
    @State private var expandAllDay = false
    @State private var drag: (day: Date, first: CGFloat, last: CGFloat)?

    var body: some View {
        if monthMode { monthGrid }
        else {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                VStack(spacing: 0) {
                    headings(width: width)
                    allDayBand(width: width)
                    timeline(width: width)
                }
                .frame(width: width, height: max(compact ? 253 : 565, geometry.size.height), alignment: .topLeading)
            }
            .frame(minHeight: compact ? 253 : 565, maxHeight: fillHeight ? .infinity : (compact ? 253 : 565))
            .background(DaymarkTheme.inset, in: RoundedRectangle(cornerRadius: 11))
            .clipShape(RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(scheduleLine).allowsHitTesting(false))
        }
    }

    private func headings(width: CGFloat) -> some View {
        let column = (width - gutter) / CGFloat(max(1, days.count))
        return HStack(spacing: 0) {
            Color.clear.frame(width: gutter, height: 32)
            ForEach(days, id: \.self) { day in
                Button { pickDay(day) } label: {
                    HStack(spacing: 4) {
                        Text(day.formatted(.dateTime.weekday(.abbreviated))).font(.caption).foregroundStyle(scheduleMuted)
                        Text(day.formatted(.dateTime.day())).font(.subheadline.weight(.semibold))
                            .padding(5).background(day == selected ? scheduleMint.opacity(0.24) : .clear, in: Capsule())
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: 32)
                }.buttonStyle(.plain).frame(width: column).overlay(alignment: .leading) { Rectangle().fill(scheduleLine).frame(width: 1) }
            }
        }
    }

    @ViewBuilder private func allDayBand(width: CGFloat) -> some View {
        let placements = ScheduleLayout.allDay(events, days: days)
        if !placements.isEmpty {
            let column = (width - gutter) / CGFloat(max(1, days.count))
            let rowHeight: CGFloat = 21
            let rows = (placements.map(\.lane).max() ?? -1) + 1
            let shown = expandAllDay ? rows : min(2, rows)
            let height = CGFloat(shown) * rowHeight
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    Text("All day").font(.caption2).foregroundStyle(scheduleMuted).frame(width: gutter).padding(.top, 4)
                    ScrollView(.vertical) {
                        ZStack(alignment: .topLeading) {
                            stripes(column: column, height: height)
                            ForEach(placements.filter { $0.lane < shown }) { span in
                                eventChip(span.event, displayTime: false)
                                    .frame(width: column * CGFloat(span.last - span.first + 1) - 4, height: rowHeight - 2)
                                    .offset(x: CGFloat(span.first) * column + 2, y: CGFloat(span.lane) * rowHeight)
                            }
                        }.frame(width: width - gutter, height: height, alignment: .topLeading)
                    }
                    .scrollIndicators(compact ? .hidden : .automatic)
                    .frame(width: width - gutter, height: min(height, 126), alignment: .topLeading)
                }
                if rows > 2 {
                    HStack {
                        Spacer().frame(width: gutter)
                        Button(expandAllDay ? "Show fewer" : "Show \(placements.filter { $0.lane >= 2 }.count) more all-day events") {
                            expandAllDay.toggle()
                        }.buttonStyle(.borderless).font(.caption2).foregroundStyle(scheduleMint)
                        Spacer()
                    }.frame(height: 19)
                }
            }.overlay(alignment: .top) { Divider() }.overlay(alignment: .bottom) { Divider() }
        }
    }

    private var openingHour: Int {
        let first = events.filter { !$0.allDay }.map { calendar.component(.hour, from: $0.start) }.min() ?? 8
        return max(0, first - 1)
    }

    private func timeline(width: CGFloat) -> some View {
        let column = (width - gutter) / CGFloat(max(1, days.count))
        let fullHeight = hourHeight * 24
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        ForEach(0..<24) { hour in
                            HStack(alignment: .top, spacing: 0) {
                                let time = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
                                Text(time.formatted(.dateTime.hour())).font(.caption2.monospacedDigit()).foregroundStyle(scheduleMuted)
                                    .padding(.trailing, 7).frame(width: gutter, alignment: .trailing)
                                Rectangle().fill(scheduleLine).frame(width: width - gutter, height: 1)
                            }.frame(height: hourHeight, alignment: .top).id(hour)
                        }
                    }
                    HStack(spacing: 0) {
                        Color.clear.frame(width: gutter)
                        ForEach(days, id: \.self) { date in
                            ZStack(alignment: .topLeading) {
                                (date == selected ? scheduleMint.opacity(0.025) : .clear)
                                Rectangle().fill(scheduleLine).frame(width: 1)
                                selectionSurface(date: date, width: column, height: fullHeight)
                                ForEach(ScheduleLayout.timed(events, on: date)) { item in
                                    let slot = column / CGFloat(item.lanes)
                                    let height = CGFloat(item.end - item.start) * hourHeight / 60
                                    eventChip(item.event, displayTime: height >= 35)
                                        .frame(width: max(10, slot - 4), height: max(11, height - 2))
                                        .offset(x: CGFloat(item.lane) * slot + 2, y: CGFloat(item.start) * hourHeight / 60 + 1)
                                }
                            }.frame(width: column, height: fullHeight)
                        }
                    }
                }.frame(width: width, height: fullHeight, alignment: .topLeading)
            }
            .scrollIndicators(compact ? .hidden : .automatic)
            .scrollDisabled(drag != nil)
            .frame(width: width, alignment: .leading)
            .task(id: openingHour) { proxy.scrollTo(openingHour, anchor: .top) }
        }
    }

    private func selectionSurface(date: Date, width: CGFloat, height: CGFloat) -> some View {
        let base = Rectangle().fill(.clear).frame(width: width, height: height).contentShape(Rectangle())
        #if os(iOS)
        return LongPressDragSurface(
            onStart: { y in drag = (date, y, y) },
            onMove: { y in if let current = drag, current.day == date { drag = (date, current.first, y) } },
            onEnd: { y in
                let current = drag
                drag = nil
                guard let current, current.day == date else { return }
                if let range = ScheduleLayout.dragRange(from: current.first, to: y,
                                                        hourHeight: hourHeight, day: date, calendar: calendar) {
                    addRange(range.start, range.end)
                } else {
                    let hour = min(23, max(0, Int(current.first / hourHeight)))
                    if let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date) { addAt(start) }
                }
            },
            onCancel: { drag = nil }
        )
        .frame(width: width, height: height)
            .overlay(alignment: .topLeading) {
                if let drag, drag.day == date {
                    RoundedRectangle(cornerRadius: 4).fill(scheduleMint.opacity(0.38))
                        .frame(width: width - 3, height: max(4, abs(drag.last - drag.first)))
                        .offset(y: max(0, min(drag.first, drag.last))).allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Calendar time slots for \(date.formatted(.dateTime.weekday(.wide)))")
        #else
        return base
            .onTapGesture(coordinateSpace: .local) { point in
                let hour = min(23, max(0, Int(point.y / hourHeight)))
                if let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date) { addAt(start) }
            }
            .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .local)
                .onChanged { value in drag = (date, value.startLocation.y, value.location.y) }
                .onEnded { value in
                    drag = nil
                    if let range = ScheduleLayout.dragRange(from: value.startLocation.y, to: value.location.y,
                                                            hourHeight: hourHeight, day: date, calendar: calendar) {
                        addRange(range.start, range.end)
                    }
                })
            .overlay(alignment: .topLeading) {
                if let drag, drag.day == date {
                    RoundedRectangle(cornerRadius: 4).fill(scheduleMint.opacity(0.38))
                        .frame(width: width - 3, height: max(4, abs(drag.last - drag.first)))
                        .offset(y: max(0, min(drag.first, drag.last))).allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Calendar time slots for \(date.formatted(.dateTime.weekday(.wide)))")
        #endif
    }

    private var monthGrid: some View {
        VStack(spacing: 4) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 7), spacing: 3) {
                ForEach(Array(CivilGrid.weekdays(calendar).enumerated()), id: \.offset) { _, label in
                    Text(label).font(.caption2).foregroundStyle(scheduleMuted)
                }
                ForEach(days, id: \.self) { day in
                    let limit = calendar.date(byAdding: .day, value: 1, to: day) ?? day
                    let dayEvents = events.filter { $0.start < limit && $0.end > day }
                    VStack(alignment: .leading, spacing: 3) {
                        Button { pickDay(day) } label: {
                            Text(day.formatted(.dateTime.day())).font(.subheadline.weight(.semibold))
                                .foregroundStyle(calendar.isDate(day, equalTo: selected, toGranularity: .month) ? .white : scheduleMuted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                        ForEach(dayEvents.prefix(2)) { ev in
                            eventChip(ev, displayTime: false).frame(height: 19)
                        }
                        if dayEvents.count > 2 {
                            Button("+\(dayEvents.count - 2)") { pickDay(day) }
                                .buttonStyle(.plain).font(.caption2).foregroundStyle(scheduleMint)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(4).frame(height: 79, alignment: .top)
                    .background(day == selected ? scheduleMint.opacity(0.13) : .white.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    private func stripes(column: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(days, id: \.self) { _ in
                Color.clear.frame(width: column, height: height).overlay(alignment: .leading) {
                    Rectangle().fill(scheduleLine).frame(width: 1)
                }
            }
        }
    }

    private func eventChip(_ event: CalendarItem, displayTime: Bool) -> some View {
        let palette: [Color] = [scheduleMint, Color(red: 0.62, green: 0.71, blue: 1), .orange, .pink, .cyan, .purple]
        let color = event.tint.map { Color(red: $0.red, green: $0.green, blue: $0.blue) }
            ?? palette[event.calendarID.utf8.reduce(0) { ($0 + Int($1)) % palette.count }]
        return Button { pickEvent(event) } label: {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title).font(.caption.weight(.semibold)).lineLimit(displayTime ? 2 : 1)
                    if displayTime {
                        Text(event.start.formatted(.dateTime.hour().minute())).font(.caption2).foregroundStyle(scheduleMuted)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(color.opacity(0.22), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).clipped().help(event.title).accessibilityLabel(event.title)
    }
}

#if os(iOS)
private struct LongPressDragSurface: UIViewRepresentable {
    let onStart: (CGFloat) -> Void
    let onMove: (CGFloat) -> Void
    let onEnd: (CGFloat) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onStart: onStart, onMove: onMove, onEnd: onEnd, onCancel: onCancel)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let recognizer = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handle(_:)))
        recognizer.minimumPressDuration = 0.45
        recognizer.cancelsTouchesInView = true
        view.addGestureRecognizer(recognizer)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onStart = onStart
        context.coordinator.onMove = onMove
        context.coordinator.onEnd = onEnd
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject {
        var onStart: (CGFloat) -> Void
        var onMove: (CGFloat) -> Void
        var onEnd: (CGFloat) -> Void
        var onCancel: () -> Void

        init(onStart: @escaping (CGFloat) -> Void, onMove: @escaping (CGFloat) -> Void,
             onEnd: @escaping (CGFloat) -> Void, onCancel: @escaping () -> Void) {
            self.onStart = onStart
            self.onMove = onMove
            self.onEnd = onEnd
            self.onCancel = onCancel
        }

        @objc func handle(_ recognizer: UILongPressGestureRecognizer) {
            let y = recognizer.location(in: recognizer.view).y
            switch recognizer.state {
            case .began: onStart(y)
            case .changed: onMove(y)
            case .ended: onEnd(y)
            case .cancelled, .failed: onCancel()
            default: break
            }
        }
    }
}
#endif
