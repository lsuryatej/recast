import Foundation

/// Audio and video conversions through ffmpeg. Video prefers VideoToolbox (Apple's hardware
/// encoder) and silently retries in software if the hardware path fails.
enum AVConverter {
    private static var ff: FFmpeg { FFmpeg.shared }

    static func convert(input: URL, sourceKind: MediaKind, target: TargetFormat, output: URL,
                        options: ConvertOptions, duration: Double?,
                        progress: @escaping @Sendable (Double) -> Void) async throws {
        guard ff.isAvailable else { throw RecastError.ffmpegMissing }
        let wantHardware = options.hardwareEncoding && hasHardwarePath(target)
        do {
            let args = try arguments(input: input, sourceKind: sourceKind, target: target, output: output,
                                     options: options, hardware: wantHardware)
            try await ff.run(args, duration: duration, progress: progress)
        } catch {
            guard wantHardware, !isCancellation(error) else { throw error }
            try? FileManager.default.removeItem(at: output)
            progress(0)
            let args = try arguments(input: input, sourceKind: sourceKind, target: target, output: output,
                                     options: options, hardware: false)
            try await ff.run(args, duration: duration, progress: progress)
        }
    }

    // MARK: Shrink

    /// Re-encodes video to H.264 MP4 at a bitrate computed from duration, retrying smaller if it overshoots.
    static func shrinkVideo(input: URL, output: URL, target: ShrinkTarget, duration: Double,
                            options: ConvertOptions, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard ff.isAvailable else { throw RecastError.ffmpegMissing }
        let audioKbps = 96
        var factor = 0.92

        for _ in 0..<3 {
            let totalKbps = Double(target.bytes) * 8 / duration / 1000 * factor
            let videoKbps = Int(totalKbps) - audioKbps
            guard videoKbps >= 100 else {
                throw RecastError.failed("Too long to fit under \(target.rawValue) MB at watchable quality.")
            }
            // Cap the shorter side so low bitrates don't get spread across too many pixels.
            let side = videoKbps < 600 ? 480 : (videoKbps < 1500 ? 720 : 1080)
            let scale = "scale='if(gt(iw,ih),-2,min(\(side),iw))':'if(gt(iw,ih),min(\(side),ih),-2)'"

            func args(hardware: Bool) -> [String] {
                var a = ["-i", input.path, "-map", "0:v:0", "-map", "0:a:0?", "-vf", scale]
                if hardware {
                    a += ["-c:v", "h264_videotoolbox", "-b:v", "\(videoKbps)k",
                          "-maxrate", "\(videoKbps)k", "-bufsize", "\(videoKbps * 2)k"]
                } else {
                    a += ["-c:v", "libx264", "-preset", "veryfast", "-b:v", "\(videoKbps)k",
                          "-maxrate", "\(videoKbps * 6 / 5)k", "-bufsize", "\(videoKbps * 2)k"]
                }
                a += ["-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "\(audioKbps)k", "-ac", "2",
                      "-movflags", "+faststart"]
                a += locationStripArgs(options)
                a.append(output.path)
                return a
            }

            let wantHardware = options.hardwareEncoding
            do {
                try await ff.run(args(hardware: wantHardware), duration: duration, progress: progress)
            } catch {
                guard wantHardware, !isCancellation(error) else { throw error }
                progress(0)
                try await ff.run(args(hardware: false), duration: duration, progress: progress)
            }

            let size = fileSize(output)
            if size > 0 && size <= target.bytes { return }
            factor *= Double(target.bytes) / Double(max(size, 1)) * 0.95
            progress(0)
        }
        throw RecastError.failed("Couldn't get it under \(target.rawValue) MB.")
    }

    /// Re-encodes audio to MP3 at the bitrate that fits the size target.
    static func shrinkAudio(input: URL, output: URL, target: ShrinkTarget, duration: Double,
                            progress: @escaping @Sendable (Double) -> Void) async throws {
        guard ff.isAvailable else { throw RecastError.ffmpegMissing }
        let budget = Int(Double(target.bytes) * 8 / duration / 1000 * 0.95)
        // LAME only encodes standard MP3 bitrates and rounds anything else up (147k becomes 160k),
        // which can push the file over the limit. Round down to a standard rate instead.
        guard let kbps = mp3Bitrates.last(where: { $0 <= budget }) else {
            throw RecastError.failed("Too long to fit under \(target.rawValue) MB.")
        }
        let args = ["-i", input.path, "-vn", "-map", "0:a:0", "-map_metadata", "0",
                    "-c:a", "libmp3lame", "-b:a", "\(kbps)k", output.path]
        try await ff.run(args, duration: duration, progress: progress)
    }

    /// MPEG-1 Layer III bitrates (kbps) LAME accepts as-is, ascending.
    static let mp3Bitrates = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]

    // MARK: Argument building

    private static func hasHardwarePath(_ target: TargetFormat) -> Bool {
        [.mp4, .hevc, .prores].contains(target)
    }

    private static func arguments(input: URL, sourceKind: MediaKind, target: TargetFormat, output: URL,
                                  options: ConvertOptions, hardware: Bool) throws -> [String] {
        let q = options.quality
        var a = ["-i", input.path]
        let videoMaps = ["-map", "0:v:0", "-map", "0:a:0?"]

        switch target {
        case .mp4:
            a += videoMaps
            a += hardware
                ? ["-c:v", "h264_videotoolbox", "-q:v", "\(q.vtQuality)"]
                : ["-c:v", "libx264", "-preset", "veryfast", "-crf", "\(q.x264CRF)"]
            a += ["-pix_fmt", "yuv420p"] + audioArgs(.m4a, q) + ["-movflags", "+faststart"]

        case .hevc:
            a += videoMaps
            a += hardware
                ? ["-c:v", "hevc_videotoolbox", "-q:v", "\(q.vtQuality)"]
                : ["-c:v", "libx265", "-preset", "veryfast", "-crf", "\(q.x265CRF)"]
            // hvc1 tag so QuickTime and iOS play it.
            a += ["-tag:v", "hvc1", "-pix_fmt", "yuv420p"] + audioArgs(.m4a, q) + ["-movflags", "+faststart"]

        case .prores:
            a += videoMaps
            a += hardware
                ? ["-c:v", "prores_videotoolbox", "-profile:v", q == .small ? "lt" : (q == .high ? "hq" : "standard")]
                : ["-c:v", "prores_ks", "-profile:v", q == .small ? "1" : (q == .high ? "3" : "2"), "-pix_fmt", "yuv422p10le"]
            a += ["-c:a", "pcm_s16le"]

        case .webm:
            a += videoMaps
            a += ["-c:v", "libvpx-vp9", "-crf", "\(q.vp9CRF)", "-b:v", "0", "-row-mt", "1",
                  "-deadline", "good", "-cpu-used", "4", "-c:a", "libopus", "-b:a", "128k"]

        case .gif:
            a += ["-map", "0:v:0", "-an",
                  "-vf", "fps=15,scale='min(720,iw)':-2:flags=lanczos,split[s0][s1];[s0]palettegen=stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=4",
                  "-loop", "0"]

        case .mp3, .m4a, .wav, .flac, .aiff, .opus:
            a += ["-vn", "-map", "0:a:0", "-map_metadata", "0"] + audioArgs(target, q)

        default:
            throw RecastError.failed("\(target.displayName) isn't an audio or video format.")
        }

        if sourceKind == .video && target.outputKind == .video {
            a += locationStripArgs(options)
        }
        a.append(output.path)
        return a
    }

    private static func audioArgs(_ target: TargetFormat, _ q: QualityPreset) -> [String] {
        switch target {
        case .mp3: return ["-c:a", "libmp3lame", "-q:a", q.lameVBR]
        case .m4a:
            // aac_at is Apple's AudioToolbox AAC encoder: better than ffmpeg's built-in one.
            let codec = ff.hasEncoder("aac_at") ? "aac_at" : "aac"
            return ["-c:a", codec, "-b:a", "\(q.aacKbps)k"]
        case .wav: return ["-c:a", "pcm_s16le"]
        case .flac: return ["-c:a", "flac"]
        case .aiff: return ["-c:a", "pcm_s16be"]
        case .opus: return ["-c:a", "libopus", "-b:a", "\(q.opusKbps)k", "-ar", "48000"]
        default: return []
        }
    }

    /// Blanks the QuickTime location tags iPhones write into videos.
    private static func locationStripArgs(_ options: ConvertOptions) -> [String] {
        guard options.stripLocation else { return [] }
        return ["-metadata", "location=", "-metadata", "location-eng=",
                "-metadata", "com.apple.quicktime.location.ISO6709="]
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let recast = error as? RecastError, case .cancelled = recast { return true }
        return Task.isCancelled
    }
}

func fileSize(_ url: URL) -> Int64 {
    Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
}
