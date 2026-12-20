import AppKit
import Combine

final class Job: ObservableObject, Identifiable {
    enum State: Equatable {
        case queued, running, done, cancelled
        case failed(String)
        case skipped(String)

        var isFinished: Bool { self != .queued && self != .running }
    }

    let id = UUID()
    let batchID: UUID
    let sources: [URL]
    let action: JobAction
    let options: ConvertOptions

    @Published var progress: Double = 0
    @Published var state: State
    @Published var outputs: [URL] = []
    @Published var trash: TrashOutcome = .notRequested
    var task: Task<Void, Never>?

    init(batchID: UUID, sources: [URL], action: JobAction, options: ConvertOptions, state: State = .queued) {
        self.batchID = batchID
        self.sources = sources
        self.action = action
        self.options = options
        self.state = state
    }

    var title: String {
        sources.count == 1 ? sources[0].lastPathComponent : "\(sources.count) images"
    }

    var kind: MediaKind? { sources.first.flatMap(MediaKind.of) }
}

@MainActor
final class JobQueue: ObservableObject {
    static let shared = JobQueue()

    enum FFmpegState: Equatable {
        case ready(String)
        case missing
        case installing(String)
        case failed(String)
    }

    @Published private(set) var jobs: [Job] = []
    @Published private(set) var ffmpegState: FFmpegState = .missing

    private var running = 0
    private let maxConcurrent = 3
    private var batches: [UUID: (choice: ConvertChoice, total: Int)] = [:]

    var isBusy: Bool { jobs.contains { $0.state == .running || $0.state == .queued } }
    var activeCount: Int { jobs.filter { !$0.state.isFinished }.count }
    var failedCount: Int { jobs.filter { if case .failed = $0.state { return true } else { return false } }.count }
    /// Failures the person hasn't seen in the panel yet. Drives the menu bar icon's warning badge.
    @Published var hasUnseenFailures = false

    func markSeen() { hasUnseenFailures = false }
    var hasFinished: Bool { jobs.contains { $0.state.isFinished } }
    var ffmpegReady: Bool { if case .ready = ffmpegState { return true } else { return false } }

    // MARK: ffmpeg

    func refreshFFmpeg() {
        let ff = FFmpeg.shared
        ffmpegState = ff.locate() ? .ready(ff.ffmpegURL?.path ?? "") : .missing
    }

    func installFFmpeg() {
        if case .installing = ffmpegState { return }
        ffmpegState = .installing("Starting…")
        Task {
            do {
                try await FFmpeg.shared.install { message in
                    Task { @MainActor in self.ffmpegState = .installing(message) }
                }
                self.refreshFFmpeg()
                Notifier.shared.post(title: "ffmpeg installed", body: "Audio and video conversions are ready.", outputs: [])
            } catch {
                self.ffmpegState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Submitting

    func submit(files: [URL], choice: ConvertChoice, options: ConvertOptions) {
        let batch = UUID()
        var newJobs: [Job] = []

        func skip(_ url: URL, _ reason: String) {
            newJobs.append(Job(batchID: batch, sources: [url], action: actionFor(choice), options: options,
                               state: .skipped(reason)))
        }

        switch choice {
        case .format(.pdfCombined):
            let images = files.filter { MediaKind.of($0) == .image }
            for f in files where MediaKind.of(f) != .image { skip(f, "Only images can be combined") }
            if !images.isEmpty {
                newJobs.append(Job(batchID: batch, sources: images, action: .combinePDF, options: options))
            }

        case .format(let target):
            for f in files {
                guard let kind = MediaKind.of(f) else { skip(f, "Unsupported file type"); continue }
                if !TargetFormat.targets(for: kind).contains(target) {
                    skip(f, "\(kind.displayName) can't become \(target.displayName)")
                } else if target.isSameFormat(as: f) {
                    skip(f, "Already \(target.displayName)")
                } else {
                    newJobs.append(Job(batchID: batch, sources: [f], action: .convert(target), options: options))
                }
            }

        case .shrink(let target):
            for f in files {
                guard let kind = MediaKind.of(f) else { skip(f, "Unsupported file type"); continue }
                if !kind.canShrink {
                    skip(f, "\(kind.displayName)s can't be shrunk yet")
                } else {
                    newJobs.append(Job(batchID: batch, sources: [f], action: .shrink(target), options: options))
                }
            }
        }

        guard !newJobs.isEmpty else { return }
        batches[batch] = (choice, newJobs.count)
        jobs = newJobs + jobs
        trimHistory()
        pump()
        checkBatchFinished(batch)
    }

    private func actionFor(_ choice: ConvertChoice) -> JobAction {
        switch choice {
        case .format(let t): return t == .pdfCombined ? .combinePDF : .convert(t)
        case .shrink(let s): return .shrink(s)
        }
    }

    // MARK: Control

    func cancel(_ job: Job) {
        switch job.state {
        case .queued:
            job.state = .cancelled
            objectWillChange.send()
            checkBatchFinished(job.batchID)
        case .running:
            job.task?.cancel()
        default:
            break
        }
    }

    func cancelAll() {
        jobs.filter { !$0.state.isFinished }.forEach(cancel)
    }

    func clearFinished() {
        jobs.removeAll { $0.state.isFinished }
    }

    func reveal(_ job: Job) {
        let urls = job.outputs.isEmpty ? job.sources : job.outputs
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: Scheduling

    private func pump() {
        while running < maxConcurrent, let next = jobs.last(where: { $0.state == .queued }) {
            start(next)
        }
    }

    private func start(_ job: Job) {
        running += 1
        job.state = .running
        objectWillChange.send()

        job.task = Task { [weak self] in
            var endState: Job.State
            var outputs: [URL] = []
            var trash: TrashOutcome = .notRequested
            do {
                let result = try await Pipeline.run(sources: job.sources, action: job.action, options: job.options) { p in
                    Task { @MainActor in
                        if job.state == .running { job.progress = p }
                    }
                }
                outputs = result.outputs
                trash = result.trash
                endState = .done
            } catch let error as RecastError {
                switch error {
                case .cancelled: endState = .cancelled
                case .skipped(let reason): endState = .skipped(reason)
                default: endState = .failed(error.localizedDescription)
                }
            } catch is CancellationError {
                endState = .cancelled
            } catch {
                endState = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
            }

            job.outputs = outputs
            job.trash = trash
            if endState == .done { job.progress = 1 }
            job.state = endState
            guard let self else { return }
            if case .failed = endState { self.hasUnseenFailures = true }
            self.running -= 1
            self.objectWillChange.send()
            self.checkBatchFinished(job.batchID)
            self.pump()
        }
    }

    private func checkBatchFinished(_ batchID: UUID) {
        guard let batch = batches[batchID] else { return }
        let batchJobs = jobs.filter { $0.batchID == batchID }
        guard batchJobs.allSatisfy({ $0.state.isFinished }) else { return }
        batches[batchID] = nil

        let done = batchJobs.filter { $0.state == .done }
        let failed = batchJobs.filter { if case .failed = $0.state { return true } else { return false } }
        let skipped = batchJobs.filter { if case .skipped = $0.state { return true } else { return false } }
        let outputs = done.flatMap(\.outputs)

        // Don't notify for batches that were cancelled outright.
        if done.isEmpty && failed.isEmpty && skipped.isEmpty { return }

        let verb: String
        switch batch.choice {
        case .format(let t): verb = "to \(t == .pdfCombined ? "one PDF" : t.displayName)"
        case .shrink(let s): verb = "under \(s.rawValue) MB"
        }
        let fileWord = { (n: Int) in n == 1 ? "file" : "files" }

        let title: String
        var details: [String] = []
        if !done.isEmpty {
            let count = done.reduce(0) { $0 + $1.sources.count }
            title = batch.choice == .format(.pdfCombined)
                ? "Combined \(count) images into one PDF"
                : "\(batch.choice.isShrink ? "Shrunk" : "Converted") \(count) \(fileWord(count)) \(verb)"
            details += Self.trashDetails(for: done)
        } else if failed.count == 1, case .failed(let message) = failed[0].state {
            title = "Couldn't convert \(failed[0].title)"
            details.append(message)
        } else if !failed.isEmpty {
            title = "Couldn't convert \(failed.count) \(fileWord(failed.count))"
        } else {
            title = "Nothing to convert"
            if case .skipped(let reason) = skipped[0].state { details.append(reason) }
        }
        if !done.isEmpty && !failed.isEmpty { details.append("\(failed.count) failed.") }
        if !skipped.isEmpty && !done.isEmpty { details.append("\(skipped.count) skipped.") }

        Notifier.shared.post(title: title, body: details.joined(separator: " "), outputs: outputs)
    }

    /// One short sentence per kind of Trash outcome, so a failed or skipped move is never hidden.
    private static func trashDetails(for jobs: [Job]) -> [String] {
        let trashed = jobs.filter { $0.trash == .trashed }.count
        let unverified = jobs.filter { $0.trash == .keptUnverified }.count
        let failed = jobs.compactMap { job -> String? in
            if case .failed(let message) = job.trash { return message } else { return nil }
        }
        var lines: [String] = []
        if trashed > 0 {
            lines.append(trashed == jobs.count ? "Originals moved to Trash." : "\(trashed) originals moved to Trash.")
        }
        if unverified > 0 {
            lines.append("Kept \(unverified) original\(unverified == 1 ? "" : "s"): couldn't check the length.")
        }
        if let first = failed.first {
            lines.append(failed.count == 1
                ? "Couldn't move the original to Trash: \(first)"
                : "Couldn't move \(failed.count) originals to Trash.")
        }
        return lines
    }

    private func trimHistory() {
        let finished = jobs.filter { $0.state.isFinished }
        guard finished.count > 200 else { return }
        let drop = Set(finished.suffix(finished.count - 200).map(\.id))
        jobs.removeAll { drop.contains($0.id) }
    }
}

extension ConvertChoice {
    var isShrink: Bool { if case .shrink = self { return true } else { return false } }
}
