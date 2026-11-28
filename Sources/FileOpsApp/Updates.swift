import AppKit
import SwiftUI

// "Check for Updates…": works like any app's updater, with no Terminal and no permission prompts.
// Two small XPC services do the parts this sandboxed, offline process may not:
//  - UpdateCheck (sandboxed, network only) reads the release pages and reports the newest versions;
//  - Updater (not sandboxed) runs scripts/check_updates.sh in the background for the upgrades you pick:
//    download, build, test, then swap the new helper in and restart FileOps.
// This window lists old → new, asks before anything is downloaded, and shows the progress.

@objc(FileOpsUpdateChecking) protocol UpdateChecking {
    func checkLatest(reply: @escaping (Data) -> Void)
}

@objc(FileOpsUpdating) protocol Updating {
    func start(_ request: String, reply: @escaping (String) -> Void)
    func status(reply: @escaping (String) -> Void)
    func cancel(reply: @escaping () -> Void)
    func acknowledge(reply: @escaping () -> Void)
    func takeLog(reply: @escaping (String) -> Void)
}

struct LibraryVersion: Identifiable, Decodable {
    let name, current, latest: String
    var id: String { name }
    var isNewer: Bool { !latest.isEmpty && Self.less(current, latest) }
    var isMajor: Bool { isNewer && current.split(separator: ".").first != latest.split(separator: ".").first }

    static func less(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q }
        }
        return false
    }
}

@MainActor final class UpdatesModel: ObservableObject {
    enum State: Equatable {
        case checking, failed(String), done
        case homebrew   // installed with Homebrew: it updates the app, not this window
        case updating(Double, String, cancellable: Bool)
        case finished(ok: Bool, String)
    }
    @Published var state = State.checking
    @Published var rows: [LibraryVersion] = []
    @Published var selected = Set<String>()
    var close: () -> Void = {}
    private var connection: NSXPCConnection?
    private var updater: NSXPCConnection?
    private var poll: Timer?

    var outdated: [LibraryVersion] { rows.filter(\.isNewer) }

    /// Called when the window opens: an upgrade in progress or just finished is shown first.
    static let brewCommand = "brew update && brew upgrade fileops"

    static var installedWithHomebrew: Bool {
        Bundle.main.object(forInfoDictionaryKey: "FileOpsInstalledWith") as? String == "Homebrew"
    }

    func open() {
        if Self.installedWithHomebrew { state = .homebrew; return }
        state = .checking; rows = []; selected = []
        guard let proxy = updaterProxy() else { check(); return }
        proxy.status { line in
            Task { @MainActor in
                guard self.state == .checking else { return }   // something else was started meanwhile
                if line == "idle" { self.check() } else { self.apply(line); self.startPolling() }
            }
        }
    }

    func check() {
        stopPolling()
        state = .checking; rows = []; selected = []
        connection?.invalidate()
        let c = NSXPCConnection(serviceName: "local.fileops.FileOps.UpdateCheck")
        c.remoteObjectInterface = NSXPCInterface(with: UpdateChecking.self)
        c.resume(); connection = c
        let fail: @Sendable (String) -> Void = { msg in Task { @MainActor in self.state = .failed(msg) } }
        guard let proxy = c.remoteObjectProxyWithErrorHandler({ e in fail("The update checker couldn't start (\(e.localizedDescription)).") }) as? UpdateChecking else {
            fail("The update checker is missing from this build."); return
        }
        proxy.checkLatest { data in
            let rows = (try? JSONDecoder().decode([LibraryVersion].self, from: data)) ?? []
            Task { @MainActor in
                self.connection?.invalidate(); self.connection = nil
                if rows.isEmpty || rows.allSatisfy({ $0.latest.isEmpty }) {
                    self.state = .failed("Couldn't reach any release page. Check your internet connection and try again.")
                } else {
                    self.rows = rows
                    self.selected = Set(rows.filter(\.isNewer).map(\.name))
                    self.state = .done
                }
            }
        }
        flowLog.notice("update check started")
    }

    /// Starts the background upgrade for the chosen libraries. Clicking the button is the go-ahead.
    func upgrade(_ names: Set<String>) {
        let picks = rows.filter { names.contains($0.name) && $0.isNewer }
        guard !picks.isEmpty else { return }
        guard !JobCenter.shared.jobs.contains(where: { $0.state == .running }) else {
            state = .failed("A conversion is still running. FileOps restarts at the end of an upgrade, so try again when it has finished."); return
        }
        begin(picks.map { "\($0.name)=\($0.latest)" }.joined(separator: " "))
        flowLog.notice("upgrade started for \(picks.count) package(s)")
    }

    /// `request` is "name=version …"; the updater and the script each check it again.
    func begin(_ request: String) {
        guard let proxy = updaterProxy() else { return }
        state = .updating(0, "Starting", cancellable: true)
        proxy.start(request) { problem in
            Task { @MainActor in
                if problem.isEmpty { self.startPolling() } else { self.state = .failed(problem) }
            }
        }
    }

    func cancelUpgrade() { updaterProxy()?.cancel {} }
    /// The log of the last failed upgrade lives in FileOps' own temporary folder (the updater hands it
    /// over and deletes its copy). It is removed the next time FileOps starts.
    static let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("Upgrade log.txt")
    @Published var hasLog = false

    func showLog() { NSWorkspace.shared.open(Self.logURL) }

    static func removeOldLog() { try? FileManager.default.removeItem(at: logURL) }

    private func collectLog() {
        updaterProxy()?.takeLog { text in
            Task { @MainActor in
                if !text.isEmpty { try? text.write(to: Self.logURL, atomically: true, encoding: .utf8) }
                self.hasLog = FileManager.default.fileExists(atPath: Self.logURL.path)
            }
        }
    }

    /// Leaves a finished result: it is forgotten, and the list is checked again.
    func dismissResult() {
        updaterProxy()?.acknowledge {}
        check()
    }

    func windowClosed() {
        stopPolling()
        if case .finished = state { updaterProxy()?.acknowledge {} }
        connection?.invalidate(); connection = nil
        updater?.invalidate(); updater = nil    // lets the services exit; a running upgrade carries on by itself
    }

    private func updaterProxy() -> Updating? {
        if updater == nil {
            let c = NSXPCConnection(serviceName: "local.fileops.FileOps.Updater")
            c.remoteObjectInterface = NSXPCInterface(with: Updating.self)
            c.invalidationHandler = { Task { @MainActor in self.updater = nil } }
            c.resume(); updater = c
        }
        let proxy = updater?.remoteObjectProxyWithErrorHandler { e in
            Task { @MainActor in
                self.stopPolling()
                self.state = .failed("The updater couldn't start (\(e.localizedDescription)).")
            }
        } as? Updating
        if proxy == nil { state = .failed("The updater is missing from this build.") }
        return proxy
    }

    private func startPolling() {
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { _ in
            MainActor.assumeIsolated {
                self.updaterProxy()?.status { line in Task { @MainActor in self.apply(line) } }
            }
        }
    }

    private func stopPolling() { poll?.invalidate(); poll = nil }

    /// "state|fraction|message" from the updater.
    private func apply(_ line: String) {
        guard poll != nil || state == .checking else { return }   // a late reply after leaving the progress view
        let f = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard f.count == 3 else { if line == "idle" { stopPolling(); check() }; return }
        switch f[0] {
        case "run", "swap": state = .updating(Double(f[1]) ?? 0, f[2], cancellable: f[0] == "run")
        case "ok": stopPolling(); state = .finished(ok: true, f[2])
        default: stopPolling(); state = .finished(ok: false, f[2]); collectLog()
        }
    }
}

struct UpdatesView: View {
    @ObservedObject var model: UpdatesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Libraries in FileOps' audio/video helper").font(.headline)
            switch model.state {
            case .checking:
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking the release pages…") }
                    .frame(maxWidth: .infinity, minHeight: 160)
            case .homebrew:
                VStack(alignment: .leading, spacing: 10) {
                    Text("FileOps was installed with Homebrew, which keeps it and its libraries up to date. To update, run this in Terminal:")
                        .fixedSize(horizontal: false, vertical: true)
                    Text(UpdatesModel.brewCommand).font(.body.monospaced()).textSelection(.enabled)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                }
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
            case .failed(let msg):
                Text(msg).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 160)
            case .done:
                list
            case .updating(let fraction, let message, _):
                VStack(alignment: .leading, spacing: 10) {
                    ProgressView(value: min(max(fraction, 0), 1))
                    Text(message).foregroundStyle(.secondary)
                    Text("You can close this window or keep using FileOps; open Check for Updates again to see how it's going.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            case .finished(let ok, let message):
                VStack(spacing: 10) {
                    Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 34)).foregroundStyle(ok ? Color.green : Color.orange)
                    Text(message).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            }
            if model.state != .homebrew {
                Text("Checking reads only the projects' public release pages, in a separate part of FileOps with no access to your files. An upgrade downloads the source code of what changed (up to about 35 MB) and builds it on this Mac in the background, which takes a few minutes; FileOps restarts itself at the end, and the downloads and build files are deleted. If a build or test fails, the versions you have now stay in place.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(20)
        .frame(width: 520)
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(model.rows) { row in
                HStack(spacing: 10) {
                    if row.isNewer {
                        Toggle("", isOn: Binding(
                            get: { model.selected.contains(row.name) },
                            set: { on in if on { model.selected.insert(row.name) } else { model.selected.remove(row.name) } }
                        )).labelsHidden().toggleStyle(.checkbox).frame(width: 18)
                    } else {
                        Image(systemName: "checkmark.circle").foregroundStyle(.secondary).frame(width: 18)
                    }
                    Text(row.name).font(.body.monospaced()).frame(width: 90, alignment: .leading)
                    Text(row.current).font(.body.monospaced()).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                    if row.isNewer {
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Text(row.latest).font(.body.monospaced().weight(.semibold))
                        if row.isMajor {
                            Text("major").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.orange.opacity(0.2)))
                                .help("A major version is more likely to need build changes. If it fails, the old version is kept.")
                        }
                    } else {
                        Text(row.latest.isEmpty ? "couldn't check" : "up to date").foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 6)
                if row.id != model.rows.last?.id { Divider() }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack {
            switch model.state {
            case .homebrew:
                Button("Copy Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(UpdatesModel.brewCommand, forType: .string)
                }.glassButton()
                Spacer()
                Button("Close") { model.close() }.keyboardShortcut(.defaultAction).glassButton(prominent: true)
            case .checking:
                Spacer()
                Button("Close") { model.close() }.keyboardShortcut(.cancelAction).glassButton()
            case .updating(_, _, let cancellable):
                Button("Cancel Upgrade") { model.cancelUpgrade() }.disabled(!cancellable).glassButton()
                Spacer()
                Button("Close") { model.close() }.keyboardShortcut(.cancelAction).glassButton()
            case .finished(let ok, _):
                if !ok && model.hasLog { Button("Show Log") { model.showLog() }.glassButton() }
                Spacer()
                Button("OK") { model.dismissResult() }.keyboardShortcut(.defaultAction).glassButton(prominent: true)
            case .failed, .done:
                Button("Check Again") { model.check() }.glassButton()
                Spacer()
                Button(model.outdated.isEmpty ? "Close" : "Ignore") { model.close() }.keyboardShortcut(.cancelAction).glassButton()
                if model.state == .done && !model.outdated.isEmpty {
                    Button("Upgrade Selected") { model.upgrade(model.selected) }
                        .disabled(model.selected.isEmpty).glassButton()
                    Button("Upgrade All") { model.upgrade(Set(model.outdated.map(\.name))) }
                        .keyboardShortcut(.defaultAction).glassButton(prominent: true)
                }
            }
        }
    }
}
