import SwiftUI

@main
struct RecastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var queue = JobQueue.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(queue: queue)
        } label: {
            Label(queue.isBusy ? "Recast, converting" : "Recast",
                  systemImage: queue.isBusy ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath")
                .labelStyle(.iconOnly)
        }
        .menuBarExtraStyle(.window)
    }
}
