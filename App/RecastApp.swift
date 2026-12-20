import SwiftUI

@main
struct RecastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var queue = JobQueue.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(queue: queue)
        } label: {
            Image(systemName: iconName)
                .accessibilityLabel(accessibilityTitle)
        }
        .menuBarExtraStyle(.window)
    }

    private var iconName: String {
        if queue.hasUnseenFailures { return "exclamationmark.arrow.triangle.2.circlepath" }
        return queue.isBusy ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath"
    }

    /// The symbol's own label is "Syncing", which is what VoiceOver would say otherwise.
    private var accessibilityTitle: String {
        if queue.hasUnseenFailures { return "Recast, a conversion failed" }
        return queue.isBusy ? "Recast, converting" : "Recast"
    }
}
