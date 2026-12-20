import Cocoa
import FinderSync

/// Adds a top-level "Recast ▸" item to Finder's right-click menu. The extension is sandboxed,
/// so it only builds the menu; the real work is handed to Recast.app through a recast:// URL.
final class FinderSync: FIFinderSync {
    private enum Tag {
        static let format = 1_000      // + index in TargetFormat.allCases
        static let shrink = 2_000      // + megabytes
        static let dialog = 3_000
        static let recent = 4_000
    }

    private let defaults = UserDefaults.standard

    override init() {
        super.init()
        // Watch the whole filesystem so the menu shows up everywhere, external drives included.
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems else { return nil }
        let selected = FIFinderSyncController.default().selectedItemURLs() ?? []
        guard !selected.isEmpty else { return nil }

        let submenu = NSMenu(title: "Recast")

        if selected.contains(where: isFolder) {
            submenu.addItem(item("Convert folder…", tag: Tag.dialog))
        } else {
            let summary = SelectionPlanner.summarize(selected)
            guard !summary.files.isEmpty else { return nil }
            let targets = SelectionPlanner.commonTargets(for: summary)
            let canShrink = SelectionPlanner.canShrink(summary)

            if let recent = recentChoice(for: summary, targets: targets, canShrink: canShrink) {
                submenu.addItem(item("Again: \(recent.displayName)", tag: Tag.recent))
                submenu.addItem(.separator())
            }
            for target in targets {
                guard let index = TargetFormat.allCases.firstIndex(of: target) else { continue }
                submenu.addItem(item(target.displayName, tag: Tag.format + index))
            }
            if canShrink {
                if !targets.isEmpty { submenu.addItem(.separator()) }
                for s in ShrinkTarget.allCases {
                    submenu.addItem(item(s.displayName, tag: Tag.shrink + s.rawValue))
                }
            }
            if !submenu.items.isEmpty { submenu.addItem(.separator()) }
            submenu.addItem(item("More…", tag: Tag.dialog))
        }

        let root = NSMenuItem(title: "Recast", action: nil, keyEquivalent: "")
        root.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "Recast")
        root.submenu = submenu
        let menu = NSMenu(title: "")
        menu.addItem(root)
        return menu
    }

    @objc func choose(_ sender: NSMenuItem) {
        let selected = FIFinderSyncController.default().selectedItemURLs() ?? []
        guard !selected.isEmpty else { return }
        let tag = sender.tag
        let summary = SelectionPlanner.summarize(selected)

        let request: Handoff.Request
        if tag == Tag.dialog {
            request = .dialog(selected)
        } else {
            let choice: ConvertChoice?
            if tag == Tag.recent {
                choice = storedRecent(for: summary)
            } else if tag >= Tag.shrink {
                choice = ShrinkTarget(rawValue: tag - Tag.shrink).map { ConvertChoice.shrink($0) }
            } else if tag >= Tag.format, tag - Tag.format < TargetFormat.allCases.count {
                choice = .format(TargetFormat.allCases[tag - Tag.format])
            } else {
                choice = nil
            }
            guard let choice else { return }
            defaults.set(choice.token, forKey: SelectionPlanner.recentKey(for: summary))
            request = .convert(choice, selected)
        }

        guard let url = Handoff.url(for: request) else { return }
        _ = NSWorkspace.shared.open(url)
    }

    // MARK: Helpers

    private func item(_ title: String, tag: Int) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.tag = tag
        return item
    }

    private func storedRecent(for summary: SelectionPlanner.Summary) -> ConvertChoice? {
        defaults.string(forKey: SelectionPlanner.recentKey(for: summary)).flatMap(ConvertChoice.init(token:))
    }

    private func recentChoice(for summary: SelectionPlanner.Summary, targets: [TargetFormat], canShrink: Bool) -> ConvertChoice? {
        guard let recent = storedRecent(for: summary) else { return nil }
        switch recent {
        case .format(let f): return targets.contains(f) ? recent : nil
        case .shrink: return canShrink ? recent : nil
        }
    }

    /// Folders, not packages like .app or .photoslibrary.
    private func isFolder(_ url: URL) -> Bool {
        let looksLikeDir = url.hasDirectoryPath
            || ((try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false)
        return looksLikeDir && url.pathExtension.isEmpty
    }
}
