#if os(iOS)
import SwiftUI
import DeviceActivity
import FamilyControls

struct PhoneScreenTime: View {
    let date: Date
    @State private var authorized = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Apple Screen Time · All devices", systemImage: "laptopcomputer.and.iphone").font(.headline)
            if authorized, let day = Calendar.current.dateInterval(of: .day, for: date) {
                DeviceActivityReport(.init("daymark.hourly"),
                                     filter: DeviceActivityFilter(segment: .hourly(during: day), users: .all, devices: .all))
                    .id(day.start)
                    .frame(height: 650)
            } else {
                Text("Enable Screen Time in Daymark Settings to see your iPhone activity report.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .task { authorized = AuthorizationCenter.shared.authorizationStatus == .approved }
    }
}

struct PhoneScreenTimeSettings: View {
    @State private var approved = false
    @State private var problem: String?

    var body: some View {
        Button(approved ? "Screen Time enabled" : "Allow Screen Time") {
            Task {
                do {
                    try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
                    approved = AuthorizationCenter.shared.authorizationStatus == .approved
                    problem = nil
                } catch { problem = error.localizedDescription }
            }
        }.buttonStyle(.bordered).disabled(approved)
        .task { approved = AuthorizationCenter.shared.authorizationStatus == .approved }
        if let problem { Text(problem).font(.caption).foregroundStyle(.secondary) }
    }
}
#endif
