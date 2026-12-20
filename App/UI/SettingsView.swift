import SwiftUI
import FinderSync
import ServiceManagement

struct SettingsView: View {
    @ObservedObject var queue: JobQueue
    @AppStorage(Prefs.trashOriginal) private var trashOriginal = false
    @AppStorage(Prefs.stripLocation) private var stripLocation = true
    @AppStorage(Prefs.hardwareEncoding) private var hardwareEncoding = true
    @AppStorage(Prefs.quality) private var quality: QualityPreset = .balanced
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var extensionEnabled = FIFinderSyncController.isExtensionEnabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Defaults for right-click conversions") {
                Picker("Quality", selection: $quality) {
                    ForEach(QualityPreset.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("Move originals to Trash after a verified conversion", isOn: $trashOriginal)
                Toggle("Strip location data from photos and videos", isOn: $stripLocation)
                Toggle("Use hardware video encoding (faster)", isOn: $hardwareEncoding)
            }

            Section("Finder") {
                LabeledContent("Right-click menu") {
                    Text(extensionEnabled ? "On" : "Off").foregroundStyle(extensionEnabled ? Color.green : Color.orange)
                }
                Button("Open Extension Settings…") {
                    FIFinderSyncController.showExtensionManagementInterface()
                }
                Text("If the Recast menu doesn't appear, turn on Recast in System Settings → General → Login Items & Extensions → Extensions. Quick Actions → Convert with Recast works either way.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("ffmpeg") {
                switch queue.ffmpegState {
                case .ready(let path):
                    LabeledContent("Found") { Text(path).font(.caption.monospaced()).foregroundStyle(.secondary) }
                    Button("Check Again") { queue.refreshFFmpeg() }
                case .missing:
                    Text("Not installed. Needed for audio, video, WebP and AVIF.").foregroundStyle(.secondary)
                    Button("Install ffmpeg") { queue.installFFmpeg() }
                case .installing(let message):
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(message)
                    }
                case .failed(let message):
                    Text(message).foregroundStyle(.red)
                    Button("Try Again") { queue.installFFmpeg() }
                }
            }

            Section("General") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            extensionEnabled = FIFinderSyncController.isExtensionEnabled
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Recast Settings"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: SettingsView(queue: JobQueue.shared))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
