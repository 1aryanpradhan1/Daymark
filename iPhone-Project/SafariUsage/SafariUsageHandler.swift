import Foundation
import SafariServices

final class SafariUsageHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        defer { context.completeRequest(returningItems: nil) }
        guard let item = context.inputItems.first as? NSExtensionItem,
              let request = item.userInfo?[SFExtensionMessageKey] as? [String: String],
              let text = request["kind"], let kind = PhoneUsageEvent.Kind(rawValue: text),
              kind == .site || kind == .leftSite,
              let host = request["host"],
              let event = try? PhoneUsageEvent(kind: kind, label: host),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.app.daymark.personalhealth")
        else { return }
        let folder = container.appending(path: "PhoneUsage", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(event).write(to: folder.appending(path: event.id.uuidString + ".json"),
                                                  options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { return }
    }
}
