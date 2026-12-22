import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DialogModel: ObservableObject {
    let files: [URL]
    let unsupportedCount: Int
    let summary: SelectionPlanner.Summary
    let formats: [TargetFormat]
    let canShrink: Bool

    /// What the menu shows. The size lives in its own box, so shrinking is one entry.
    enum Selection: Hashable {
        case format(TargetFormat)
        case shrink
    }

    @Published var selection: Selection?
    @Published var shrinkText: String
    @Published var quality: QualityPreset
    @Published var trashOriginal: Bool
    @Published var stripLocation: Bool
    @Published var hardwareEncoding: Bool
    @Published var maxDimension: Int = 0          // 0 = keep original size
    @Published var outputDirectory: URL? = nil

    static let dimensionOptions = [0, 4096, 2560, 1920, 1280, 1024]

    /// `expanded` is the selection with folders already walked (see `DialogController.show`).
    /// `suggested` is preselected when it applies, ahead of the remembered choice.
    init(expanded: [URL], suggested: ConvertChoice? = nil) {
        let summary = SelectionPlanner.summarize(expanded)
        self.summary = summary
        self.files = summary.files
        self.unsupportedCount = summary.unsupported.count
        let formats = SelectionPlanner.commonTargets(for: summary)
        let canShrink = SelectionPlanner.canShrink(summary)
        self.formats = formats
        self.canShrink = canShrink

        let defaults = ConvertOptions.fromDefaults()
        quality = defaults.quality
        trashOriginal = defaults.trashOriginal
        stripLocation = defaults.stripLocation
        hardwareEncoding = defaults.hardwareEncoding

        var size = Prefs.lastShrink
        var picked: Selection?
        for candidate in [suggested, Prefs.recent(for: summary)].compactMap({ $0 }) where picked == nil {
            switch candidate {
            case .format(let f) where formats.contains(f):
                picked = .format(f)
            case .shrink(let target) where canShrink:
                picked = .shrink
                size = target
            default:
                break
            }
        }
        selection = picked ?? formats.first.map(Selection.format) ?? (canShrink ? .shrink : nil)
        shrinkText = size.number
    }

    /// Nil until something valid is picked, which keeps Convert disabled.
    var choice: ConvertChoice? {
        switch selection {
        case .format(let f)?: return .format(f)
        case .shrink?: return ShrinkTarget(text: shrinkText).map(ConvertChoice.shrink)
        case nil: return nil
        }
    }

    /// Shown under the size box when the size can't be used as typed.
    var shrinkProblem: String? {
        guard selection == .shrink else { return nil }
        guard let target = ShrinkTarget(text: shrinkText) else { return "Enter a size in MB, like 8 or 2.5." }
        let sizes = summary.files.filter { MediaKind.of($0)?.canShrink == true }.map(fileSize)
        guard let largest = sizes.max(), largest > 0, largest <= target.bytes else { return nil }
        return sizes.count == 1 ? "This file is already under \(target.label)." : "These files are already under \(target.label)."
    }

    var title: String {
        if files.isEmpty { return unsupportedCount > 0 ? "Nothing to convert" : "Files not found" }
        return files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
    }

    var subtitle: String {
        if files.isEmpty {
            return unsupportedCount > 0
                ? "Recast can't read \(unsupportedCount == 1 ? "this file type" : "these file types")."
                : "The selected files were moved or deleted."
        }
        let kinds = summary.kinds.map(\.displayName).joined(separator: " + ")
        let bytes = files.reduce(Int64(0)) { $0 + fileSize($1) }
        var parts = [kinds, ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)]
        if unsupportedCount > 0 { parts.append("\(unsupportedCount) unsupported skipped") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var icon: NSImage {
        if files.count == 1 { return NSWorkspace.shared.icon(forFile: files[0].path) }
        return NSWorkspace.shared.icon(for: .folder)
    }

    var hasImages: Bool { summary.kinds.contains(.image) }
    var hasVideo: Bool { summary.kinds.contains(.video) }

    /// What the current choice produces, to hide options that can't apply to it.
    private var outputKinds: Set<MediaKind> {
        switch selection {
        case .format(let t)?: return [t.outputKind]
        case .shrink?: return Set(summary.kinds.filter(\.canShrink))
        case nil: return []
        }
    }
    /// Location tags only exist in photos and videos.
    var showsLocationOption: Bool { !outputKinds.isDisjoint(with: [.image, .video]) }
    /// Hardware encoding only applies to video output.
    var showsHardwareOption: Bool { hasVideo && outputKinds.contains(.video) }
    var showsImageSizeOption: Bool { hasImages && outputKinds.contains(.image) || selection == .format(.pdfCombined) }

    var options: ConvertOptions {
        var o = ConvertOptions()
        o.quality = quality
        o.trashOriginal = trashOriginal
        o.stripLocation = stripLocation
        o.hardwareEncoding = hardwareEncoding
        o.maxImageDimension = maxDimension > 0 ? maxDimension : nil
        o.outputDirectory = outputDirectory
        return o
    }
}

struct ConvertDialog: View {
    @ObservedObject var model: DialogModel
    var onCancel: () -> Void
    var onConvert: () -> Void
    @State private var showAdvanced = false
    @FocusState private var sizeFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: model.icon).resizable().frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.title).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(model.subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }

            if model.files.isEmpty {
                EmptyView()
            } else if model.selection == nil {
                Text("These files can't be converted to a common format. Convert them separately.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Convert to", selection: $model.selection) {
                    ForEach(model.formats, id: \.self) { f in
                        Text(f.displayName).tag(Optional(DialogModel.Selection.format(f)))
                    }
                    if model.canShrink {
                        if !model.formats.isEmpty { Divider() }
                        Text("Shrink to Size").tag(Optional(DialogModel.Selection.shrink))
                    }
                }
                .pickerStyle(.menu)

                if model.selection == .shrink {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("Shrink under")
                            TextField("Size", text: $model.shrinkText)
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 72)
                                .focused($sizeFocused)
                                .accessibilityLabel("Largest file size in megabytes")
                            Text("MB")
                            Spacer()
                        }
                        Text(model.shrinkProblem ?? "Each file is made to fit this size.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .onAppear { sizeFocused = true }
                }

                DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Quality", selection: $model.quality) {
                            ForEach(QualityPreset.allCases) { Text($0.displayName).tag($0) }
                        }
                        if model.showsImageSizeOption {
                            Picker("Max image size", selection: $model.maxDimension) {
                                ForEach(DialogModel.dimensionOptions, id: \.self) { d in
                                    Text(d == 0 ? "Original" : "\(d) px").tag(d)
                                }
                            }
                        }
                        if model.showsLocationOption {
                            Toggle("Strip location data", isOn: $model.stripLocation)
                        }
                        if model.showsHardwareOption {
                            Toggle("Hardware video encoding", isOn: $model.hardwareEncoding)
                        }
                        HStack {
                            Text("Save to")
                            Text(model.outputDirectory?.lastPathComponent ?? "Next to originals")
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if model.outputDirectory != nil {
                                Button("Reset") { model.outputDirectory = nil }
                            }
                            Button("Choose…") { chooseFolder() }
                        }
                    }
                    .padding(.top, 8)
                }
            }

            Divider()

            HStack {
                Toggle("Move original to Trash", isOn: $model.trashOriginal)
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Convert", action: onConvert)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.choice == nil || model.files.isEmpty || model.shrinkProblem != nil)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        if panel.runModal() == .OK { model.outputDirectory = panel.url }
    }
}

/// Owns the dialog windows. Several can be open at once.
@MainActor
final class DialogController {
    static let shared = DialogController()
    private var windows: [NSWindow] = []

    func pickAndShow() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Choose"
        NSApp.activate(ignoringOtherApps: true)
        // Not runModal: that would stall the menu bar panel and job progress while it's open.
        panel.begin { [weak self] response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            self?.show(panel.urls)
        }
    }

    func show(_ urls: [URL], suggested: ConvertChoice? = nil) {
        Task {
            // Walking a big folder can take a while; keep it off the main thread.
            let expanded = await Task.detached { FileExpander.expand(urls) }.value
            present(DialogModel(expanded: expanded, suggested: suggested))
        }
    }

    private func present(_ model: DialogModel) {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Recast"
        window.isReleasedWhenClosed = false

        let close: () -> Void = { [weak self, weak window] in
            guard let window else { return }
            window.close()
            self?.windows.removeAll { $0 === window }
        }
        let view = ConvertDialog(model: model, onCancel: close, onConvert: {
            guard let choice = model.choice else { return }
            Prefs.recordRecent(choice, for: model.files)
            JobQueue.shared.submit(files: model.files, choice: choice, options: model.options)
            close()
        })
        window.contentViewController = NSHostingController(rootView: view)
        window.setContentSize(window.contentViewController?.view.fittingSize ?? NSSize(width: 440, height: 240))
        window.center()
        windows.append(window)

        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] note in
            guard let closing = note.object as? NSWindow else { return }
            Task { @MainActor in self?.windows.removeAll { $0 === closing } }
        }

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
