import AppKit
import UserNotifications

/// Batch-finished notifications with a Reveal button that selects the outputs in Finder.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private let categoryID = "recast.batch"
    private let revealID = "recast.reveal"

    func setup() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let reveal = UNNotificationAction(identifier: revealID, title: "Reveal", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: categoryID, actions: [reveal], intentIdentifiers: [], options: [])
        ])
    }

    /// Asked on the first finished batch rather than at launch, so the prompt has a reason (HIG: ask
    /// for permission in context). Later calls return the saved answer without prompting.
    private func withAuthorization(_ body: @escaping () -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if granted { body() }
        }
    }

    func post(title: String, body: String, outputs: [URL]) {
        let content = UNMutableNotificationContent()
        content.title = title
        if !body.isEmpty { content.body = body }
        content.sound = .default
        if !outputs.isEmpty {
            content.categoryIdentifier = categoryID
            content.userInfo = ["paths": outputs.map(\.path)]
        }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        withAuthorization { UNUserNotificationCenter.current().add(request) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let paths = response.notification.request.content.userInfo["paths"] as? [String] ?? []
        let isReveal = response.actionIdentifier == revealID || response.actionIdentifier == UNNotificationDefaultActionIdentifier
        if isReveal, !paths.isEmpty {
            let urls = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        }
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
