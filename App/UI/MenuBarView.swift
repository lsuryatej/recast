import SwiftUI

struct MenuBarView: View {
    @ObservedObject var queue: JobQueue

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if !queue.ffmpegReady {
                ffmpegBanner
                Divider()
            }
            if queue.jobs.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(queue.jobs) { job in
                            JobRow(job: job, queue: queue)
                            Divider().padding(.leading, 44)
                        }
                    }
                }
                .frame(maxHeight: 380)
                Divider()
                footer
            }
        }
        .frame(width: 360)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Recast").font(.headline)
            Spacer()
            Button { DialogController.shared.pickAndShow() } label: { Label("Convert Files…", systemImage: "plus") }
                .help("Convert files…")
            Button { SettingsWindowController.shared.show() } label: { Label("Settings", systemImage: "gearshape") }
                .help("Settings")
            Button { NSApp.terminate(nil) } label: { Label("Quit Recast", systemImage: "power") }
                .help("Quit Recast")
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var ffmpegBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                switch queue.ffmpegState {
                case .installing(let message):
                    Text("Installing ffmpeg").font(.subheadline.weight(.semibold))
                    Text(message).font(.caption).foregroundStyle(.secondary)
                    ProgressView().controlSize(.small)
                case .failed(let message):
                    Text("ffmpeg install failed").font(.subheadline.weight(.semibold))
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    Button("Try again") { queue.installFFmpeg() }
                default:
                    Text("ffmpeg not found").font(.subheadline.weight(.semibold))
                    Text("Needed for audio, video, WebP and AVIF. Images and PDFs work without it.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Install ffmpeg") { queue.installFFmpeg() }
                }
            }
        }
        .padding(14)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "cursorarrow.click.2").font(.system(size: 26)).foregroundStyle(.secondary)
            Text("Right-click files in Finder → Recast").font(.subheadline)
            Text("or click + to pick files").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private var footer: some View {
        HStack {
            let active = queue.jobs.filter { !$0.state.isFinished }.count
            Text(active > 0 ? "\(active) in progress" : "All done")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            if active > 0 { Button("Cancel all") { queue.cancelAll() } }
            if queue.hasFinished { Button("Clear finished") { queue.clearFinished() } }
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct JobRow: View {
    @ObservedObject var job: Job
    let queue: JobQueue

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: job.kind?.symbolName ?? "doc")
                .frame(width: 20)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(job.title).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                    Text(job.action.displayName).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.callout)
                status
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var status: some View {
        switch job.state {
        case .queued:
            Text("Waiting…").font(.caption).foregroundStyle(.secondary)
        case .running:
            if job.progress > 0 {
                ProgressView(value: job.progress).controlSize(.small)
            } else {
                ProgressView().progressViewStyle(.linear).controlSize(.small)
            }
        case .done:
            Text(doneText).font(.caption).foregroundStyle(.green)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red).lineLimit(2).help(message)
        case .skipped(let reason):
            Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        case .cancelled:
            Text("Cancelled").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var doneText: String {
        guard let out = job.outputs.first else { return "Done" }
        let size = fileSize(out)
        var parts = [out.lastPathComponent]
        if size > 0 { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        switch job.trash {
        case .keptUnverified: parts.append("original kept")
        case .failed: parts.append("original not trashed")
        default: break
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var trailing: some View {
        switch job.state {
        case .queued, .running:
            Button { queue.cancel(job) } label: { Label("Cancel \(job.title)", systemImage: "xmark.circle.fill") }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Cancel")
        case .done:
            Button { queue.reveal(job) } label: { Label("Reveal \(job.title) in Finder", systemImage: "magnifyingglass") }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless).help("Reveal in Finder")
        default:
            EmptyView()
        }
    }
}
