import AppKit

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

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: string) else { return }
        handle([url])
    }

    /// Fallback in case SwiftUI's lifecycle routes URLs here instead of to the Apple Event handler.
    func application(_ application: NSApplication, open urls: [URL]) {
        handle(urls)
    }

    private func handle(_ urls: [URL]) {
        for url in urls {
            guard let request = Handoff.parse(url) else { continue }
            Task { @MainActor in Router.handle(request) }
        }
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
    static func handle(_ request: Handoff.Request) {
        switch request {
        case .convert(let choice, let urls):
            let files = FileExpander.expand(urls)
            Prefs.recordRecent(choice, for: files)
            JobQueue.shared.submit(files: files, choice: choice, options: .fromDefaults())
        case .dialog(let urls):
            DialogController.shared.show(urls)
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
