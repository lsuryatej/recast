import Foundation

/// Finds, installs and runs ffmpeg/ffprobe. Nothing is bundled: Recast uses Homebrew's copy
/// if present, otherwise a static build it downloads into Application Support.
final class FFmpeg {
    static let shared = FFmpeg()

    private(set) var ffmpegURL: URL?
    private(set) var ffprobeURL: URL?
    private var encoderCache: Set<String>?
    private let lock = NSLock()

    var isAvailable: Bool { ffmpegURL != nil && ffprobeURL != nil }

    static var supportBinDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Recast/bin", isDirectory: true)
    }

    private static var searchDirectories: [URL] {
        [supportBinDirectory.path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    @discardableResult
    func locate() -> Bool {
        func find(_ name: String) -> URL? {
            FFmpeg.searchDirectories
                .map { $0.appendingPathComponent(name) }
                .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        }
        lock.lock()
        ffmpegURL = find("ffmpeg")
        ffprobeURL = find("ffprobe")
        encoderCache = nil
        lock.unlock()
        return isAvailable
    }

    // MARK: Capabilities

    func hasEncoder(_ name: String) -> Bool {
        encoders().contains(name)
    }

    private func encoders() -> Set<String> {
        lock.lock()
        if let cached = encoderCache { lock.unlock(); return cached }
        lock.unlock()
        guard let exe = ffmpegURL else { return [] }

        let process = Process()
        process.executableURL = exe
        process.arguments = ["-hide_banner", "-encoders"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        var names = Set<String>()
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            var pastHeader = false
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                if line.contains("------") { pastHeader = true; continue }
                guard pastHeader else { continue }
                let tokens = line.split(separator: " ", omittingEmptySubsequences: true)
                if tokens.count >= 2 { names.insert(String(tokens[1])) }
            }
        } catch {
            return []
        }
        lock.lock()
        encoderCache = names
        lock.unlock()
        return names
    }

    // MARK: Running

    /// Runs ffmpeg with progress reporting. `duration` (seconds) turns out_time into a 0...1 fraction.
    func run(_ arguments: [String], duration: Double?, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let exe = ffmpegURL else { throw RecastError.ffmpegMissing }
        let full = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-nostats", "-progress", "pipe:1"] + arguments
        let result = try await ProcessRunner.run(exe, full, onStdoutLine: { line in
            guard let duration, duration > 0 else { return }
            guard line.hasPrefix("out_time_us=") || line.hasPrefix("out_time_ms=") else { return }
            guard let raw = line.split(separator: "=").last, let micros = Double(raw) else { return }
            progress(min(max(micros / 1_000_000 / duration, 0), 1))
        })
        guard result.status == 0 else {
            throw RecastError.failed(Self.summarize(result.stderr))
        }
    }

    /// Container duration in seconds, or nil for stills and unreadable files.
    func probeDuration(_ url: URL) async -> Double? {
        guard let exe = ffprobeURL else { return nil }
        let args = ["-v", "error", "-show_entries", "format=duration",
                    "-of", "default=noprint_wrappers=1:nokey=1", url.path]
        guard let result = try? await ProcessRunner.run(exe, args), result.status == 0 else { return nil }
        return Double(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func summarize(_ stderr: String) -> String {
        let lines = stderr.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let tail = lines.suffix(2).joined(separator: " ")
        if tail.isEmpty { return "ffmpeg failed" }
        return tail.count > 300 ? String(tail.prefix(300)) + "…" : tail
    }

    // MARK: Installing

    /// Installs ffmpeg + ffprobe: `brew install ffmpeg` when Homebrew exists, otherwise a static build.
    func install(status: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        if let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: { fm.isExecutableFile(atPath: $0) }) {
            status("Installing with Homebrew (takes a few minutes)…")
            var env = ProcessInfo.processInfo.environment
            env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
            env["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            let result = try await ProcessRunner.run(URL(fileURLWithPath: brew), ["install", "ffmpeg"], environment: env)
            if result.status == 0, locate() { return }
            status("Homebrew install failed, downloading a static build instead…")
        }
        try await downloadStaticBuild(status: status)
        guard locate() else { throw RecastError.failed("ffmpeg downloaded but couldn't be found afterwards.") }
    }

    private func downloadStaticBuild(status: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        let binDir = Self.supportBinDirectory
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "amd64"
        #endif

        for tool in ["ffmpeg", "ffprobe"] {
            status("Downloading \(tool)…")
            guard let remote = URL(string: "https://ffmpeg.martin-riedl.de/redirect/latest/macos/\(arch)/release/\(tool).zip") else { continue }
            let (downloaded, response) = try await URLSession.shared.download(from: remote)
            let zip = fm.temporaryDirectory.appendingPathComponent("recast-\(tool)-\(UUID().uuidString).zip")
            try fm.moveItem(at: downloaded, to: zip)
            defer { try? fm.removeItem(at: zip) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw RecastError.failed("Couldn't download \(tool) (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
            }

            // The build host publishes `<zip>.sha256` next to each versioned download. The redirect
            // URL has none, so ask for the one next to the URL we were redirected to.
            status("Checking \(tool)…")
            try await verifyChecksum(of: zip, downloadedFrom: response.url ?? remote, tool: tool)

            status("Unpacking \(tool)…")
            let unpackDir = fm.temporaryDirectory.appendingPathComponent("recast-unpack-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: unpackDir) }
            let unzip = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", zip.path, unpackDir.path])
            guard unzip.status == 0 else { throw RecastError.failed("Couldn't unpack \(tool).") }

            let candidates = (fm.enumerator(at: unpackDir, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
            guard let binary = candidates.first(where: { $0.lastPathComponent == tool }) else {
                throw RecastError.failed("\(tool) wasn't inside the download.")
            }
            let dest = binDir.appendingPathComponent(tool)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: binary, to: dest)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
            _ = try? await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/xattr"), ["-d", "com.apple.quarantine", dest.path])
        }
    }

    private func verifyChecksum(of file: URL, downloadedFrom url: URL, tool: String) async throws {
        let checksumURL = url.appendingPathExtension("sha256")
        let (data, response) = try await URLSession.shared.data(from: checksumURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let expected = Checksum.expectedSHA256(fromChecksumFile: data) else {
            throw RecastError.failed("Couldn't get the checksum for \(tool), so it wasn't installed.")
        }
        guard try Checksum.sha256Hex(of: file) == expected else {
            throw RecastError.failed("\(tool) didn't match its published checksum, so it wasn't installed.")
        }
    }
}
