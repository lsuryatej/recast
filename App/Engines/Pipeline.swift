import AppKit
import ImageIO
import PDFKit

enum JobAction {
    case convert(TargetFormat)
    case shrink(ShrinkTarget)
    case combinePDF

    var displayName: String {
        switch self {
        case .convert(let t): return t.displayName
        case .shrink(let s): return "Under \(s.rawValue) MB"
        case .combinePDF: return "Combined PDF"
        }
    }
}

enum OutputNamer {
    /// `base.ext`, or `base (1).ext`, `base (2).ext`… if taken. `ext == nil` names a folder.
    static func uniqueURL(in directory: URL, base: String, ext: String?) -> URL {
        let fm = FileManager.default
        func make(_ name: String) -> URL {
            if let ext { return directory.appendingPathComponent(name).appendingPathExtension(ext) }
            return directory.appendingPathComponent(name, isDirectory: true)
        }
        var candidate = make(base)
        var n = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = make("\(base) (\(n))")
            n += 1
        }
        return candidate
    }

    /// Hidden scratch file next to the final destination, so a failed or cancelled job never leaves
    /// a half-written file with a real name.
    static func tempURL(in directory: URL, base: String, ext: String) -> URL {
        directory.appendingPathComponent(".\(base).recast-\(UUID().uuidString.prefix(8))").appendingPathExtension(ext)
    }
}

/// Checks an output is real before anything touches the original.
enum Verifier {
    static func verify(_ output: URL, kind: MediaKind, expectedDuration: Double?, isGIF: Bool = false) async throws {
        let size = fileSize(output)
        guard size > 0 else { throw RecastError.verification("output is empty") }

        switch kind {
        case .audio, .video:
            guard let expected = expectedDuration, expected > 0 else { return }
            guard let actual = await FFmpeg.shared.probeDuration(output) else {
                throw RecastError.verification("couldn't read the output's duration")
            }
            let tolerance = isGIF ? max(1.5, expected * 0.05) : max(1.0, expected * 0.02)
            guard abs(actual - expected) <= tolerance else {
                throw RecastError.verification(String(format: "duration is %.1fs, expected %.1fs", actual, expected))
            }
        case .image:
            guard let src = CGImageSourceCreateWithURL(output as CFURL, nil),
                  CGImageSourceGetCount(src) > 0,
                  CGImageSourceGetStatus(src) == .statusComplete,
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  (props[kCGImagePropertyPixelWidth] as? Int ?? 0) > 0 else {
                throw RecastError.verification("output image doesn't decode")
            }
        case .pdf:
            guard let doc = PDFDocument(url: output), doc.pageCount > 0 else {
                throw RecastError.verification("output PDF has no pages")
            }
        }
    }
}

/// What happened to the originals after a job, when "Move original to Trash" was on.
enum TrashOutcome: Equatable {
    case notRequested
    case trashed
    /// The output's length couldn't be checked against the original, so the original stays.
    case keptUnverified
    case failed(String)
}

/// Runs one job end to end: convert into a hidden temp file, verify, move into place, then
/// (only if everything checked out) move the originals to the Trash.
enum Pipeline {
    struct Result {
        var outputs: [URL]
        var trash: TrashOutcome
    }

    static func run(sources: [URL], action: JobAction, options: ConvertOptions,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Result {
        guard let first = sources.first else { throw RecastError.skipped("Nothing to convert") }
        let fm = FileManager.default
        let directory = options.outputDirectory ?? first.deletingLastPathComponent()
        let base = first.deletingPathExtension().lastPathComponent
        guard let kind = MediaKind.of(first) else { throw RecastError.skipped("Unsupported file type") }

        var outputs: [URL] = []
        // Audio and video outputs only count as verified when their duration matched the
        // original's. If the original's duration couldn't be read, that check never ran.
        var lengthVerified = true

        switch action {
        case .combinePDF:
            let temp = OutputNamer.tempURL(in: directory, base: base, ext: "pdf")
            do {
                try ImageConverter.makePDF(from: sources, to: temp, options: options, progress: progress)
                try await Verifier.verify(temp, kind: .pdf, expectedDuration: nil)
                let suffix = sources.count > 1 ? " and \(sources.count - 1) more" : ""
                let destination = OutputNamer.uniqueURL(in: directory, base: base + suffix, ext: "pdf")
                try fm.moveItem(at: temp, to: destination)
                outputs = [destination]
            } catch {
                try? fm.removeItem(at: temp)
                throw error
            }

        case .convert(let target) where kind == .pdf:
            outputs = try ImageConverter.rasterizePDF(input: first, target: target, outputDirectory: directory,
                                                      baseName: base, options: options, progress: progress)

        case .convert(let target):
            var duration: Double? = nil
            if kind == .audio || kind == .video {
                guard FFmpeg.shared.isAvailable else { throw RecastError.ffmpegMissing }
                duration = await FFmpeg.shared.probeDuration(first)
            }
            let temp = OutputNamer.tempURL(in: directory, base: base, ext: target.fileExtension)
            do {
                switch kind {
                case .audio, .video:
                    try await AVConverter.convert(input: first, sourceKind: kind, target: target, output: temp,
                                                  options: options, duration: duration, progress: progress)
                case .image:
                    try await ImageConverter.convert(input: first, target: target, output: temp, options: options)
                case .pdf:
                    break
                }
                let checkDuration = target.outputKind == .image && target != .gif ? nil : duration
                if (kind == .audio || kind == .video) && checkDuration == nil { lengthVerified = false }
                try await Verifier.verify(temp, kind: target.outputKind, expectedDuration: checkDuration,
                                          isGIF: target == .gif)
                let destination = OutputNamer.uniqueURL(in: directory, base: base, ext: target.fileExtension)
                try fm.moveItem(at: temp, to: destination)
                outputs = [destination]
            } catch {
                try? fm.removeItem(at: temp)
                throw error
            }

        case .shrink(let target):
            let originalSize = fileSize(first)
            if originalSize > 0 && originalSize <= target.bytes {
                throw RecastError.skipped("Already under \(target.rawValue) MB")
            }
            let ext: String
            switch kind {
            case .video: ext = "mp4"
            case .audio: ext = "mp3"
            case .image: ext = "jpg"
            case .pdf: throw RecastError.skipped("PDFs can't be shrunk yet")
            }
            let temp = OutputNamer.tempURL(in: directory, base: base, ext: ext)
            do {
                var duration: Double? = nil
                switch kind {
                case .video, .audio:
                    guard let d = await FFmpeg.shared.probeDuration(first), d > 0 else {
                        throw FFmpeg.shared.isAvailable ? RecastError.failed("Couldn't read the duration.") : RecastError.ffmpegMissing
                    }
                    duration = d
                    if kind == .video {
                        try await AVConverter.shrinkVideo(input: first, output: temp, target: target, duration: d,
                                                          options: options, progress: progress)
                    } else {
                        try await AVConverter.shrinkAudio(input: first, output: temp, target: target, duration: d,
                                                          progress: progress)
                    }
                case .image:
                    try ImageConverter.shrink(input: first, output: temp, target: target, options: options)
                case .pdf:
                    break
                }
                let outKind: MediaKind = kind == .image ? .image : (kind == .video ? .video : .audio)
                try await Verifier.verify(temp, kind: outKind, expectedDuration: duration)
                guard fileSize(temp) <= target.bytes else {
                    throw RecastError.verification("still over \(target.rawValue) MB")
                }
                let destination = OutputNamer.uniqueURL(in: directory, base: "\(base) (under \(target.rawValue) MB)", ext: ext)
                try fm.moveItem(at: temp, to: destination)
                outputs = [destination]
            } catch {
                try? fm.removeItem(at: temp)
                throw error
            }
        }

        if Task.isCancelled {
            throw RecastError.cancelled
        }
        progress(1)

        var trash: TrashOutcome = .notRequested
        if options.trashOriginal {
            let originals = sources.filter { src in !outputs.contains { $0.standardizedFileURL == src.standardizedFileURL } }
            if originals.isEmpty {
                trash = .notRequested
            } else if !lengthVerified {
                trash = .keptUnverified
            } else {
                do {
                    _ = try await NSWorkspace.shared.recycle(originals)
                    trash = .trashed
                } catch {
                    trash = .failed(error.localizedDescription)
                }
            }
        }
        return Result(outputs: outputs, trash: trash)
    }
}
