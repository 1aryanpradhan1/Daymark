#if os(iOS)
import AppIntents
import Foundation

enum PhoneUsageAction: String, AppEnum {
    case opened, closed
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "App activity"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .opened: "Opened", .closed: "Closed"
    ]
}

struct LogDaymarkAppEvent: AppIntent {
    static let title: LocalizedStringResource = "Log Daymark App Event"
    static let description = IntentDescription("Record when an app enters or leaves the foreground for your Daymark timeline.")
    static let openAppWhenRun = false

    @Parameter(title: "App name") var appName: String
    @Parameter(title: "Event") var event: PhoneUsageAction

    static var parameterSummary: some ParameterSummary {
        Summary("Log \(\.$appName) as \(\.$event)")
    }

    @MainActor func perform() async throws -> some IntentResult {
        let entry = try PhoneUsageEvent(kind: event == .opened ? .opened : .closed, label: appName)
        try PhoneUsageInbox.record(entry)
        let capture: PhoneUsageTransfer?
        if event == .closed, entry.label.caseInsensitiveCompare("Safari") == .orderedSame,
           PhoneUsageInbox.safariAvailable {
            capture = PhoneUsageInbox.snapshot()
        } else {
            capture = PhoneUsageInbox.packet(events: [entry])
        }
        if let capture { await NearbySync.sendPhoneUsage(capture) }
        return .result()
    }
}
#endif
