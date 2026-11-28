import DeviceActivity
import SwiftUI
import Charts

struct PhoneHour: Identifiable {
    let date: Date
    var categories: [FocusKind: Double] = [:]
    var apps: [String: Double] = [:]
    var sites: [String: Double] = [:]
    var id: Date { date }
    var seconds: Double { categories.values.reduce(0, +) }
}

struct DaymarkHourlyScene: DeviceActivityReportScene {
    let context = DeviceActivityReport.Context("daymark.hourly")
    let content: ([PhoneHour]) -> PhoneReportView

    func makeConfiguration(representing data: DeviceActivityResults<DeviceActivityData>) async -> [PhoneHour] {
        var results: [Date: PhoneHour] = [:]
        for await device in data {
            for await part in device.activitySegments {
                let date = part.dateInterval.start
                var hour = results[date] ?? PhoneHour(date: date)
                for await category in part.categories {
                    for await usage in category.applications {
                        let app = usage.application
                        let label = app.localizedDisplayName ?? app.bundleIdentifier ?? "Unnamed app"
                        let identity = ActivityIdentity(app: label, bundle: app.bundleIdentifier ?? "", host: nil)
                        hour.apps[label, default: 0] += usage.totalActivityDuration
                        hour.categories[FocusClassification.classify(identity), default: 0] += usage.totalActivityDuration
                    }
                    for await usage in category.webDomains {
                        guard let domain = usage.webDomain.domain else { continue }
                        hour.sites[domain, default: 0] += usage.totalActivityDuration
                    }
                }
                // The web report can include time already counted in app activity.
                // Preserve website durations as a separate breakdown.
                if hour.seconds > 0 || !hour.sites.isEmpty { results[date] = hour }
            }
        }
        return results.values.sorted { $0.date < $1.date }
    }
}

struct PhoneReportView: View {
    let hours: [PhoneHour]
    @State private var selection: Date?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if hours.isEmpty {
                    Text("No Screen Time data for this date.").foregroundStyle(.secondary)
                } else {
                    let productive = hours.reduce(0.0) { sum, hour in
                        sum + hour.categories.filter { $0.key.productive }.values.reduce(0, +)
                    }
                    let distraction = hours.reduce(0.0) { $0 + ($1.categories[.distraction] ?? 0) }
                    let unclassified = hours.reduce(0.0) { $0 + ($1.categories[.unknown] ?? 0) }
                    VStack(spacing: 6) {
                        row("Productive app time", seconds: productive)
                        row("Distraction app time", seconds: distraction)
                        row("Unclassified app time", seconds: unclassified)
                    }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    Chart {
                        ForEach(hours) { hour in
                            ForEach(FocusKind.screenCategories) { kind in
                                if let value = hour.categories[kind], value > 0 {
                                    BarMark(x: .value("Hour", hour.date, unit: .hour), y: .value("Minutes", value / 60), stacking: .standard)
                                        .foregroundStyle(by: .value("Activity", kind.rawValue))
                                }
                            }
                        }
                    }
                    .chartYScale(domain: 0.0...max(60.0, (hours.map(\.seconds).max() ?? 0) / 60))
                    .chartXSelection(value: $selection)
                    .frame(height: 180)
                    Text("Device times are added together. Simultaneous use can exceed 60 minutes in an hour.")
                        .font(.caption2).foregroundStyle(.secondary)
                    if selection != nil { Button("Show all hours") { selection = nil }.font(.caption) }
                }
                ForEach(visibleHours) { hour in
                    DisclosureGroup(isExpanded: Binding(get: { selection != nil }, set: { show in
                        selection = show ? hour.date : nil
                    })) {
                        ForEach(hour.apps.keys.sorted { hour.apps[$0, default: 0] > hour.apps[$1, default: 0] }, id: \.self) { app in
                            row(app, seconds: hour.apps[app, default: 0])
                        }
                        if !hour.sites.isEmpty {
                            Text("Websites overlap with app time").font(.caption).foregroundStyle(.secondary).padding(.top, 5)
                        }
                        ForEach(hour.sites.keys.sorted { hour.sites[$0, default: 0] > hour.sites[$1, default: 0] }, id: \.self) { host in
                            let kind = FocusClassification.classify(.init(app: "Browser", bundle: "", host: host))
                            row("\(host) · \(kind.rawValue)", seconds: hour.sites[host, default: 0])
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(hour.date.formatted(.dateTime.hour())).font(.headline)
                            ForEach(FocusKind.screenCategories) { kind in
                                if let seconds = hour.categories[kind], seconds > 0 {
                                    row(kind.rawValue, seconds: seconds)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(12)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                }
            }.padding(4)
        }
    }

    private var visibleHours: [PhoneHour] {
        guard let selection else { return hours }
        return hours.filter { Calendar.current.isDate($0.date, equalTo: selection, toGranularity: .hour) }
    }

    private func row(_ label: String, seconds: Double) -> some View {
        HStack {
            Text(label).lineLimit(1)
            Spacer()
            Text(seconds == 0 ? "0m" : seconds < 60 ? "<1m" : "\(Int(seconds / 60))m").monospacedDigit()
        }.font(.caption)
    }
}

@main
struct DaymarkScreenReport: DeviceActivityReportExtension {
    var body: some DeviceActivityReportScene {
        DaymarkHourlyScene { PhoneReportView(hours: $0) }
    }
}
