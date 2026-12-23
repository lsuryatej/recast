import AppKit

enum QualityPreset: String, CaseIterable, Identifiable, Codable {
    case high, balanced, small

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .high: return "High"
        case .balanced: return "Balanced"
        case .small: return "Small file"
        }
    }

    // VideoToolbox constant-quality scale (1 to 100, higher is better). Apple Silicon only.
    var vtQuality: Int { pick(75, 62, 48) }
    var x264CRF: Int { pick(18, 22, 27) }
    var x265CRF: Int { pick(22, 26, 30) }
    var vp9CRF: Int { pick(28, 33, 38) }
    var lameVBR: String { pick("0", "2", "5") }
    var aacKbps: Int { pick(256, 192, 128) }
    var opusKbps: Int { pick(160, 128, 96) }
    var jpegQuality: Double { pick(0.92, 0.82, 0.68) }
    var webpQuality: Int { pick(90, 80, 65) }
    var avifCRF: Int { pick(22, 30, 38) }
    private func pick<T>(_ high: T, _ balanced: T, _ small: T) -> T {
        switch self {
        case .high: return high
        case .balanced: return balanced
        case .small: return small
        }
    }

    var pdfRenderScale: CGFloat { pick(3.0, 2.0, 1.5) }
}

struct ConvertOptions {
    var quality: QualityPreset = .balanced
    var trashOriginal = false
    var stripLocation = true
    var hardwareEncoding = true
    var maxImageDimension: Int? = nil
    var outputDirectory: URL? = nil

    static func fromDefaults() -> ConvertOptions {
        let d = UserDefaults.standard
        var o = ConvertOptions()
        o.quality = QualityPreset(rawValue: d.string(forKey: Prefs.quality) ?? "") ?? .balanced
        o.trashOriginal = d.bool(forKey: Prefs.trashOriginal)
        o.stripLocation = d.bool(forKey: Prefs.stripLocation)
        o.hardwareEncoding = d.bool(forKey: Prefs.hardwareEncoding)
        return o
    }
}

enum Prefs {
    static let trashOriginal = "trashOriginal"
    static let stripLocation = "stripLocation"
    static let hardwareEncoding = "hardwareEncoding"
    static let quality = "quality"
    static let lastShrinkMB = "lastShrinkMB"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            trashOriginal: false,
            stripLocation: true,
            hardwareEncoding: true,
            quality: QualityPreset.balanced.rawValue
        ])
    }

    /// The size box starts on the last size used, for any kind of file.
    static var lastShrink: ShrinkTarget {
        ShrinkTarget(megabytes: UserDefaults.standard.double(forKey: lastShrinkMB)) ?? .standard
    }

    static func recent(for summary: SelectionPlanner.Summary) -> ConvertChoice? {
        guard let token = SharedDefaults.store.string(forKey: SelectionPlanner.recentKey(for: summary)) else { return nil }
        return ConvertChoice(token: token)
    }

    static func recordRecent(_ choice: ConvertChoice, for files: [URL]) {
        let summary = SelectionPlanner.summarize(files)
        guard !summary.kinds.isEmpty else { return }
        SharedDefaults.store.set(choice.token, forKey: SelectionPlanner.recentKey(for: summary))
        if case .shrink(let target) = choice {
            UserDefaults.standard.set(target.megabytes, forKey: lastShrinkMB)
        }
    }
}
