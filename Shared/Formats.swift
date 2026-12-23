import Foundation

/// Broad category of a file. Decides which engine handles it and which targets it can reach.
enum MediaKind: String, CaseIterable, Codable {
    case audio, video, image, pdf

    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "wav", "flac", "aiff", "aif", "aifc", "opus",
        "ogg", "oga", "wma", "amr", "caf", "ac3", "mp2", "alac", "weba"
    ]
    static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "webm", "avi", "wmv", "flv", "mts", "m2ts",
        "ts", "3gp", "3g2", "mpg", "mpeg", "ogv", "vob"
    ]
    static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp", "tiff", "tif", "gif",
        "bmp", "avif", "jp2", "ico", "dng", "raw", "cr2", "nef", "arw"
    ]

    static func of(_ url: URL) -> MediaKind? {
        let ext = url.pathExtension.lowercased()
        if audioExtensions.contains(ext) { return .audio }
        if videoExtensions.contains(ext) { return .video }
        if imageExtensions.contains(ext) { return .image }
        if ext == "pdf" { return .pdf }
        return nil
    }

    var displayName: String {
        switch self {
        case .audio: return "Audio"
        case .video: return "Video"
        case .image: return "Image"
        case .pdf: return "PDF"
        }
    }

    var symbolName: String {
        switch self {
        case .audio: return "waveform"
        case .video: return "film"
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        }
    }

    /// Shrink is offered for anything except PDFs.
    var canShrink: Bool { self != .pdf }
}

/// Every output format Recast can produce.
enum TargetFormat: String, CaseIterable, Codable, Identifiable {
    // Audio
    case mp3, m4a, wav, flac, aiff, opus
    // Video
    case mp4 = "mp4-h264"
    case hevc = "mp4-hevc"
    case prores = "mov-prores"
    case webm, gif
    // Image
    case jpg, png, heic, webp, avif, tiff
    // Documents
    case pdf
    case pdfCombined = "pdf-combined"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mp3: return "MP3"
        case .m4a: return "M4A (AAC)"
        case .wav: return "WAV"
        case .flac: return "FLAC"
        case .aiff: return "AIFF"
        case .opus: return "Opus"
        case .mp4: return "MP4 (H.264)"
        case .hevc: return "MP4 (HEVC)"
        case .prores: return "MOV (ProRes)"
        case .webm: return "WebM"
        case .gif: return "GIF"
        case .jpg: return "JPG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .webp: return "WebP"
        case .avif: return "AVIF"
        case .tiff: return "TIFF"
        case .pdf: return "PDF"
        case .pdfCombined: return "Combine into One PDF"
        }
    }

    var fileExtension: String {
        switch self {
        case .mp3: return "mp3"
        case .m4a: return "m4a"
        case .wav: return "wav"
        case .flac: return "flac"
        case .aiff: return "aiff"
        case .opus: return "opus"
        case .mp4, .hevc: return "mp4"
        case .prores: return "mov"
        case .webm: return "webm"
        case .gif: return "gif"
        case .jpg: return "jpg"
        case .png: return "png"
        case .heic: return "heic"
        case .webp: return "webp"
        case .avif: return "avif"
        case .tiff: return "tiff"
        case .pdf, .pdfCombined: return "pdf"
        }
    }

    /// Kind of the file this target produces.
    var outputKind: MediaKind {
        switch self {
        case .mp3, .m4a, .wav, .flac, .aiff, .opus: return .audio
        case .mp4, .hevc, .prores, .webm: return .video
        case .gif, .jpg, .png, .heic, .webp, .avif, .tiff: return .image
        case .pdf, .pdfCombined: return .pdf
        }
    }

    /// Targets reachable from a given source kind, in menu order.
    static func targets(for kind: MediaKind) -> [TargetFormat] {
        switch kind {
        case .audio: return [.mp3, .m4a, .wav, .flac, .aiff, .opus]
        case .video: return [.mp4, .hevc, .prores, .webm, .gif, .mp3, .m4a, .wav]
        case .image: return [.jpg, .png, .heic, .webp, .avif, .tiff, .pdf, .pdfCombined]
        case .pdf: return [.png, .jpg]
        }
    }

    /// True when converting `url` to this target would just copy the file.
    func isSameFormat(as url: URL) -> Bool {
        let ext = TargetFormat.normalizedExtension(url.pathExtension)
        switch self {
        case .mp4, .hevc, .prores, .pdfCombined: return false
        default: return ext == fileExtension
        }
    }

    static func normalizedExtension(_ ext: String) -> String {
        switch ext.lowercased() {
        case "jpeg": return "jpg"
        case "tif": return "tiff"
        case "aif", "aifc": return "aiff"
        case "heif": return "heic"
        default: return ext.lowercased()
        }
    }
}

/// Shrink-to-fit size limit, in megabytes (1 MB = 1,000,000 bytes, as Finder shows it).
struct ShrinkTarget: Hashable, Codable {
    static let allowed: ClosedRange<Double> = 0.05...100_000
    static let standard = ShrinkTarget(megabytes: 10)!

    let megabytes: Double

    /// Rounds to two decimals. Nil when the size is outside `allowed`.
    init?(megabytes: Double) {
        let rounded = (megabytes * 100).rounded() / 100
        guard Self.allowed.contains(rounded) else { return nil }
        self.megabytes = rounded
    }

    /// Reads what someone typed: "8", "2.5" or "2,5".
    init?(text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(cleaned) else { return nil }
        self.init(megabytes: value)
    }

    var bytes: Int64 { Int64((megabytes * 1_000_000).rounded()) }

    /// "10" or "2.5", without a trailing ".0".
    var number: String {
        megabytes == megabytes.rounded() ? String(Int(megabytes)) : String(megabytes)
    }
    var label: String { "\(number) MB" }
    var displayName: String { "Shrink Under \(label)" }
}

/// Logic shared by the Finder menu and the dialog for working out what a selection can become.
enum SelectionPlanner {
    struct Summary {
        var kinds: [MediaKind]          // distinct kinds, in first-seen order
        var files: [URL]                // convertible files
        var unsupported: [URL]          // files Recast can't read
    }

    static func summarize(_ urls: [URL]) -> Summary {
        var kinds: [MediaKind] = []
        var files: [URL] = []
        var unsupported: [URL] = []
        for url in urls {
            guard let kind = MediaKind.of(url) else { unsupported.append(url); continue }
            files.append(url)
            if !kinds.contains(kind) { kinds.append(kind) }
        }
        return Summary(kinds: kinds, files: files, unsupported: unsupported)
    }

    /// Formats every selected kind can reach. A mixed selection gets the intersection.
    static func commonTargets(for summary: Summary) -> [TargetFormat] {
        guard let first = summary.kinds.first else { return [] }
        var result = TargetFormat.targets(for: first)
        for kind in summary.kinds.dropFirst() {
            let allowed = Set(TargetFormat.targets(for: kind))
            result = result.filter { allowed.contains($0) }
        }
        // Combining only makes sense for two or more images.
        if summary.kinds != [.image] || summary.files.count < 2 {
            result.removeAll { $0 == .pdfCombined }
        }
        // Drop a target if every selected file is already in that format.
        result.removeAll { target in
            !summary.files.isEmpty && summary.files.allSatisfy { target.isSameFormat(as: $0) }
        }
        return result
    }

    static func canShrink(_ summary: Summary) -> Bool {
        summary.kinds.contains { $0.canShrink }
    }

    /// Key used to remember the last choice for this kind of selection.
    static func recentKey(for summary: Summary) -> String {
        "recent." + summary.kinds.map(\.rawValue).sorted().joined(separator: "+")
    }
}
