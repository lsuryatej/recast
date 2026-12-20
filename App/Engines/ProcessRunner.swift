import Foundation

enum RecastError: LocalizedError {
    case ffmpegMissing
    case failed(String)
    case verification(String)
    case skipped(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .ffmpegMissing: return "ffmpeg isn't installed. Open Recast Settings to install it."
        case .failed(let m): return m
        case .verification(let m): return "Output check failed: \(m)"
        case .skipped(let m): return m
        case .cancelled: return "Cancelled"
        }
    }
}

/// Thread-safe accumulator for a child process's output.
private final class OutputCollector {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()
    private var lineBuffer = ""
    private let onLine: ((String) -> Void)?

    init(onLine: ((String) -> Void)?) { self.onLine = onLine }

    func appendOut(_ data: Data) {
        guard !data.isEmpty else { return }
        var lines: [String] = []
        lock.lock()
        stdoutData.append(data)
        if onLine != nil, let chunk = String(data: data, encoding: .utf8) {
            lineBuffer += chunk
            while let range = lineBuffer.range(of: "\n") {
                lines.append(String(lineBuffer[..<range.lowerBound]))
                lineBuffer.removeSubrange(..<range.upperBound)
            }
        }
        lock.unlock()
        lines.forEach { onLine?($0) }
    }

    func appendErr(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        stderrData.append(data)
        if stderrData.count > 64_000 { stderrData = stderrData.suffix(32_000) }
        lock.unlock()
    }

    var stdout: String { lock.lock(); defer { lock.unlock() }; return String(decoding: stdoutData, as: UTF8.self) }
    var stderr: String { lock.lock(); defer { lock.unlock() }; return String(decoding: stderrData, as: UTF8.self) }
}

enum ProcessRunner {
    struct Result {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    /// Runs a process to completion. Cancelling the calling Task terminates the process.
    static func run(_ executable: URL,
                    _ arguments: [String],
                    environment: [String: String]? = nil,
                    onStdoutLine: ((String) -> Void)? = nil) async throws -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let collector = OutputCollector(onLine: onStdoutLine)
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { collector.appendOut(data) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { collector.appendErr(data) }
        }

        let result: Result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Result, Error>) in
                process.terminationHandler = { p in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    collector.appendOut(outPipe.fileHandleForReading.readDataToEndOfFile())
                    collector.appendErr(errPipe.fileHandleForReading.readDataToEndOfFile())
                    cont.resume(returning: Result(status: p.terminationStatus,
                                                  stdout: collector.stdout,
                                                  stderr: collector.stderr))
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    cont.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }

        if Task.isCancelled { throw RecastError.cancelled }
        return result
    }
}
