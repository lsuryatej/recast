import AppKit
import Darwin
import os

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = ServiceProvider()

    func applicationWillFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()
        // Catch recast:// URLs from the Finder extension, including the one that cold-launches us.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
        Notifier.shared.setup()
        Task { @MainActor in JobQueue.shared.refreshFFmpeg() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening Recast again (Finder, Spotlight, Dock) shows Settings, so the app stays reachable
    /// even when its menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor in SettingsWindowController.shared.show() }
        return true
    }

    /// ffmpeg runs as a child process and would outlive the app, so stop every job on the way out.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { JobQueue.shared.cancelAll() }
    }

    /// Quitting kills running ffmpeg jobs, so ask first when anything is in flight.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let active = MainActor.assumeIsolated { JobQueue.shared.activeCount }
        guard active > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Recast?"
        alert.informativeText = active == 1
            ? "1 conversion is still running and will be cancelled."
            : "\(active) conversions are still running and will be cancelled."
        alert.addButton(withTitle: "Keep Converting")
        alert.addButton(withTitle: "Quit")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: string) else { return }
        handle([url], trusted: SenderCheck.isTrusted(event))
    }

    /// Fallback in case SwiftUI's lifecycle routes URLs here instead of to the Apple Event handler.
    /// The sender is unknown on this path, so requests are treated as untrusted.
    func application(_ application: NSApplication, open urls: [URL]) {
        handle(urls, trusted: false)
    }

    private func handle(_ urls: [URL], trusted: Bool) {
        for url in urls {
            guard let request = Handoff.parse(url) else { continue }
            Task { @MainActor in Router.handle(request, trusted: trusted) }
        }
    }
}

/// recast:// URLs can be opened by any app or web page, so only Recast's own Finder extension
/// (or Finder itself) may start a conversion directly. Anything else opens the convert dialog,
/// where nothing happens until the person clicks Convert.
enum SenderCheck {
    private static let log = Logger(subsystem: "dev.suryatej.recast", category: "handoff")

    static func isTrusted(_ event: NSAppleEventDescriptor) -> Bool {
        guard let pidDesc = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr)) else {
            log.notice("recast:// URL with no sender PID, showing dialog")
            return false
        }
        let pid = pid_t(pidDesc.int32Value)
        guard let path = executablePath(of: pid) else {
            log.notice("recast:// URL from pid \(pid), path unknown, showing dialog")
            return false
        }
        let trusted = trustedExecutables.contains(path)
        log.notice("recast:// URL from \(path, privacy: .public): \(trusted ? "trusted" : "untrusted, showing dialog", privacy: .public)")
        return trusted
    }

    private static var trustedExecutables: Set<String> {
        var paths: Set<String> = ["/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"]
        if let ext = Bundle.main.builtInPlugInsURL?
            .appendingPathComponent("RecastFinder.appex/Contents/MacOS/RecastFinder") {
            paths.insert(ext.resolvingSymlinksInPath().path)
        }
        return paths
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
    }
}


/// Quick Actions / Services entry: "Convert with Recast". Works even if the Finder extension is off.
final class ServiceProvider: NSObject {
    @objc func convertFiles(_ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        var urls = (pboard.readObjects(forClasses: [NSURL.self],
                                       options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if urls.isEmpty,
           let paths = pboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            urls = paths.map { URL(fileURLWithPath: $0) }
        }
        guard !urls.isEmpty else { return }
        Task { @MainActor in DialogController.shared.show(urls) }
    }
}

@MainActor
enum Router {
    /// An untrusted request never converts by itself: it opens the dialog with its choice preselected.
    static func handle(_ request: Handoff.Request, trusted: Bool) {
        switch request {
        case .convert(let choice, let urls) where trusted:
            Task {
                // Walking a big folder can take a while; keep it off the main thread.
                let files = await Task.detached { FileExpander.expand(urls) }.value
                Prefs.recordRecent(choice, for: files)
                JobQueue.shared.submit(files: files, choice: choice, options: .fromDefaults())
            }
        case .convert(let choice, let urls):
            DialogController.shared.show(urls, suggested: choice)
        case .dialog(let urls, let shrink):
            DialogController.shared.show(urls, suggested: shrink ? .shrink(Prefs.lastShrink) : nil)
        }
    }
}

enum FileExpander {
    /// Files pass through; folders are walked recursively for anything Recast can read.
    static func expand(_ urls: [URL]) -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                result.append(url)
                continue
            }
            let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                           options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let item = enumerator?.nextObject() as? URL {
                let isFile = (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                if isFile, MediaKind.of(item) != nil { result.append(item) }
            }
        }
        return result
    }
}
