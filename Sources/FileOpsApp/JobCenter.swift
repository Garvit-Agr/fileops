import AppKit
import SwiftUI
import FileOpsCore

@MainActor
final class Job: ObservableObject, Identifiable {
    enum State { case running, done, failed, cancelled }
    let id = UUID()
    let title: String
    @Published var progress: Double = 0
    @Published var note: String?
    @Published var state: State = .running
    @Published var outputs: [URL] = []
    @Published var errors: [String] = []
    var task: Task<Void, Never>?
    init(title: String) { self.title = title }
}

/// Runs conversions/tools off the main thread and drives the progress HUD.
@MainActor
final class JobCenter: ObservableObject {
    static let shared = JobCenter()
    @Published var jobs: [Job] = []
    private var hud: NSPanel?
    private var hideWork: DispatchWorkItem?

    func convert(_ urls: [URL], to format: OutputFormat) {
        var params = Params()
        params["quality"] = String(UserDefaults.standard.integer(forKey: Pref.jpegQuality))
        params["dpi"] = String(UserDefaults.standard.integer(forKey: Pref.pdfDPI))
        let fixed = params
        start(title: "\(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files") → \(format.label)", urls: urls) { ctx in
            await Registry.shared.convert(urls, to: format.id, params: fixed, ctx: ctx)
        }
    }

    func run(tool: FileTool, _ urls: [URL], params: Params) {
        start(title: "\(tool.title): \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files")", urls: urls) { ctx in
            await Registry.shared.run(tool: tool, urls, params: params, ctx: ctx)
        }
    }

    private func start(title: String, urls: [URL], work: @escaping @Sendable (JobContext) async -> (outputs: [URL], errors: [(URL, Error)])) {
        // Make sure every destination folder is writable before starting.
        let dirs = Set(urls.map { $0.deletingLastPathComponent() })
        flowLog.notice("job '\(title.components(separatedBy: " ").last ?? "", privacy: .public)' for \(describe(urls), privacy: .public)")
        for dir in dirs where !FolderAccess.shared.ensureWritable(dir) {
            flowLog.error("no write permission for the destination folder")
            Feedback.error()
            let alert = NSAlert()
            alert.messageText = "No permission to save in “\(dir.lastPathComponent)”"
            alert.informativeText = "Allow the folder in FileOps Settings → Folders, then try again."
            alert.runModal()
            return
        }
        let job = Job(title: title)
        jobs.insert(job, at: 0)
        if jobs.count > 8 { jobs.removeLast(jobs.count - 8) }
        showHUD()
        job.task = Task.detached(priority: .userInitiated) {
            let ctx = JobContext { fraction, note in
                Task { @MainActor in job.progress = fraction; job.note = note }
            }
            let result = await work(ctx)
            ctx.cleanup()
            await MainActor.run {
                job.outputs = result.outputs
                job.errors = result.errors.map { "\($0.0.lastPathComponent): \($0.1.localizedDescription)" }
                if Task.isCancelled { job.state = .cancelled }
                else { job.state = result.errors.isEmpty ? .done : (result.outputs.isEmpty ? .failed : .done) }
                job.progress = 1
                JobCenter.shared.finished(job)
            }
        }
    }

    private func finished(_ job: Job) {
        flowLog.notice("job finished: \(String(describing: job.state), privacy: .public), \(job.outputs.count) output(s), \(job.errors.count) error(s)")
        for e in job.errors { flowLog.error("job error: \(e.split(separator: ":").dropFirst().joined(separator: ":"), privacy: .public)") }
        if job.state == .failed { Feedback.error() } else { Feedback.done() }
        if UserDefaults.standard.bool(forKey: Pref.revealOutputs), !job.outputs.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(job.outputs)
        }
        scheduleHide(after: job.errors.isEmpty ? 2.5 : 8)
    }

    func cancel(_ job: Job) { job.task?.cancel(); job.state = .cancelled }

    // MARK: HUD

    private func showHUD() {
        hideWork?.cancel()
        if hud == nil {
            hud = GlassPanel.make(size: NSSize(width: 340, height: 120), cornerRadius: 22, root: JobsView(center: self))
        }
        guard let hud, let screen = NSScreen.main else { return }
        hud.contentView?.layoutSubtreeIfNeeded()
        let size = hud.contentView?.fittingSize ?? NSSize(width: 340, height: 120)
        let f = screen.visibleFrame
        hud.setFrame(NSRect(x: f.maxX - size.width - 16, y: f.maxY - size.height - 16, width: size.width, height: size.height), display: true)
        hud.orderFrontRegardless()
    }

    private func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.jobs.contains(where: { $0.state == .running }) else { return }
            self.hud?.orderOut(nil)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

struct JobsView: View {
    @ObservedObject var center: JobCenter
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(center.jobs.prefix(4)) { JobRow(job: $0) }
        }
        .padding(14)
        .frame(width: 340)
    }
}

struct JobRow: View {
    @ObservedObject var job: Job
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                icon
                Text(job.title).lineLimit(1).truncationMode(.middle).font(.callout.weight(.medium))
                Spacer()
                if job.state == .running {
                    Button { JobCenter.shared.cancel(job) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                } else if !job.outputs.isEmpty {
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting(job.outputs) }
                        .font(.caption).glassButton()
                }
            }
            if job.state == .running {
                ProgressView(value: job.progress)
                if let note = job.note { Text(note).font(.caption2).foregroundStyle(.secondary) }
            }
            ForEach(job.errors.prefix(3), id: \.self) { Text($0).font(.caption).foregroundStyle(.red).lineLimit(2) }
        }
    }
    @ViewBuilder var icon: some View {
        switch job.state {
        case .running: Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
        case .done: Image(systemName: job.errors.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(job.errors.isEmpty ? .green : .yellow)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .cancelled: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }
}

enum Feedback {
    static func open() {
        if UserDefaults.standard.bool(forKey: Pref.sounds) { NSSound(named: "Pop")?.play() }
    }
    static func done() { if UserDefaults.standard.bool(forKey: Pref.sounds) { NSSound(named: "Glass")?.play() } }
    static func error() { if UserDefaults.standard.bool(forKey: Pref.sounds) { NSSound(named: "Basso")?.play() } }
}
