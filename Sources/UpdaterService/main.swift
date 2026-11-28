// FileOps' updater XPC service: runs the upgrade you choose in Check for Updates, in the background.
// It is the one part of FileOps that is NOT sandboxed, because an upgrade has to download source code,
// compile it with the developer tools and rebuild the app in the project folder, none of which a
// sandboxed process may do. It starts only when you open Check for Updates, does nothing but start,
// watch or cancel scripts/check_updates.sh, and never reads or sends any of your files.
import Foundation

@objc(FileOpsUpdating) protocol Updating {
    /// Starts `check_updates.sh --apply --yes <request>`; replies "" or why it couldn't start.
    func start(_ request: String, reply: @escaping (String) -> Void)
    /// "idle", or "state|fraction|message" with state run, swap, ok or fail.
    func status(reply: @escaping (String) -> Void)
    func cancel(reply: @escaping () -> Void)
    /// Forgets a finished result so it is shown only once.
    func acknowledge(reply: @escaping () -> Void)
    /// Hands over the log of a failed upgrade and deletes it from the project folder.
    func takeLog(reply: @escaping (String) -> Void)
}

final class Service: NSObject, Updating {
    private static let lock = NSLock()
    private static var spawned: pid_t = 0

    private let project = Bundle.main.object(forInfoDictionaryKey: "FileOpsProjectDir") as? String ?? ""
    private var script: String { project + "/scripts/check_updates.sh" }
    private var statusFile: String { project + "/vendor/update-status.txt" }
    private var pidFile: String { project + "/vendor/update.pid" }
    private var logFile: String { project + "/vendor/update.log" }
    /// …/FileOps.app/Contents/XPCServices/<this>.xpc → the app that is running us.
    private var appPath: String {
        Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
    }

    private func runningPid() -> pid_t? {
        Self.lock.lock(); let mine = Self.spawned; Self.lock.unlock()
        let filed = (try? String(contentsOfFile: pidFile, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        return [mine, filed].first { $0 > 1 && kill($0, 0) == 0 }
    }

    private func readStatus() -> String? {
        (try? String(contentsOfFile: statusFile, encoding: .utf8))?.split(separator: "\n").first.map(String.init)
    }

    func status(reply: @escaping (String) -> Void) {
        guard var line = readStatus() else { reply(runningPid() != nil ? "run|0|Starting" : "idle"); return }
        if (line.hasPrefix("run|") || line.hasPrefix("swap|")), runningPid() == nil {
            line = readStatus() ?? line     // it may have finished between the two looks
            if line.hasPrefix("run|") || line.hasPrefix("swap|") {
                line = "fail|0|The upgrade stopped unexpectedly. Start it again: it first puts things back in order."
            }
        }
        reply(line)
    }

    func start(_ request: String, reply: @escaping (String) -> Void) {
        let words = request.split(separator: " ").map(String.init)
        guard !words.isEmpty, words.allSatisfy({ $0.range(of: #"^[a-z0-9]+=[0-9]+(\.[0-9]+)+$"#, options: .regularExpression) != nil }) else {
            reply("That isn't a valid upgrade request."); return
        }
        guard FileManager.default.isExecutableFile(atPath: script) else {
            reply("The FileOps project folder wasn't found at \(project). Upgrades are built there."); return
        }
        guard runningPid() == nil else { reply(""); return }   // already running: just show its progress
        try? FileManager.default.createDirectory(atPath: project + "/vendor", withIntermediateDirectories: true)
        try? "run|0|Starting".write(toFile: statusFile, atomically: true, encoding: .utf8)

        // Own session (POSIX_SPAWN_SETSID): the script must outlive this service and the app, because
        // it closes and rebuilds the app at the end. Output goes to vendor/update.log.
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, logFile, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        defer { posix_spawnattr_destroy(&attr); posix_spawn_file_actions_destroy(&actions) }

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["FILEOPS_STATUS_FILE"] = statusFile
        env["FILEOPS_INSTALLED_APP"] = appPath
        let argv = ["/bin/zsh", script, "--apply", "--yes"] + words
        var cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        var cEnv: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for p in cArgs + cEnv { free(p) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, "/bin/zsh", &actions, &attr, &cArgs, &cEnv)
        guard rc == 0 else {
            try? FileManager.default.removeItem(atPath: statusFile)
            reply("Couldn't start the upgrade (\(String(cString: strerror(rc))))."); return
        }
        Self.lock.lock(); Self.spawned = pid; Self.lock.unlock()
        reply("")
    }

    func cancel(reply: @escaping () -> Void) {
        // The script leads its own process group; it ignores this once it is installing.
        if let pid = runningPid() { kill(-pid, SIGTERM) }
        reply()
    }

    func acknowledge(reply: @escaping () -> Void) {
        if runningPid() == nil {
            try? FileManager.default.removeItem(atPath: statusFile)
            try? FileManager.default.removeItem(atPath: logFile)
        }
        reply()
    }

    func takeLog(reply: @escaping (String) -> Void) {
        guard runningPid() == nil, let data = FileManager.default.contents(atPath: logFile) else { reply(""); return }
        try? FileManager.default.removeItem(atPath: logFile)
        reply(String(decoding: data.suffix(300_000), as: UTF8.self))
    }
}

final class Delegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        c.exportedInterface = NSXPCInterface(with: Updating.self)
        c.exportedObject = Service()
        c.resume()
        return true
    }
}

signal(SIGCHLD, SIG_IGN)   // finished scripts are reaped automatically
let delegate = Delegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()   // never returns
