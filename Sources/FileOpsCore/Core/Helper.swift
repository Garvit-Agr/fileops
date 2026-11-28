import Foundation

/// Runs the bundled ffmpeg helper (Contents/Helpers/ffmpeg). Inside the app it inherits the sandbox,
/// so it has no network access either. Built with --disable-network as a second guard.
public enum FFmpeg {
    public static var url: URL? = {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["FILEOPS_FFMPEG"] { candidates.append(URL(fileURLWithPath: env)) }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ffmpeg"))
        // Dev CLI: binary sits in .build/<config>/, vendor build is at the repo root.
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<5 {
            candidates.append(dir.appendingPathComponent("vendor/out/bin/ffmpeg"))
            dir.deleteLastPathComponent()
        }
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("vendor/out/bin/ffmpeg"))
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }()

    public static var isAvailable: Bool { url != nil }

    /// Runs ffmpeg with `args` (input/output included). `duration` (seconds) turns its progress output into 0…1.
    @discardableResult
    public static func run(_ args: [String], duration: Double? = nil, ctx: JobContext) async throws -> String {
        guard let exe = url else { throw FileOpsError.unsupported("this format needs the bundled ffmpeg helper, which is missing") }
        let p = Process()
        p.executableURL = exe
        p.arguments = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-progress", "pipe:1", "-nostats"] + args
        // A cancelled or failed run must not leave a half-written file beside the original. The output
        // is the last argument; it is only removed if this run created it.
        let created = args.last.flatMap { $0.hasPrefix("/") && !FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        func discardPartialOutput() { if let created { try? FileManager.default.removeItem(atPath: created) } }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let errBuffer = LockedData()
        err.fileHandleForReading.readabilityHandler = { h in errBuffer.append(h.availableData) }
        out.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            guard let duration, duration > 0, let s = String(data: data, encoding: .utf8) else { return }
            for line in s.split(separator: "\n") where line.hasPrefix("out_time_us=") || line.hasPrefix("out_time_ms=") {
                if let us = Double(line.split(separator: "=").last ?? "") { ctx.progress(us / 1_000_000 / duration) }
            }
        }
        try p.run()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                p.terminationHandler = { _ in c.resume() }
            }
        } onCancel: { p.terminate() }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        errBuffer.append(err.fileHandleForReading.readDataToEndOfFile())
        let message = String(data: errBuffer.data, encoding: .utf8) ?? ""
        if Task.isCancelled { discardPartialOutput(); throw FileOpsError.cancelled }
        guard p.terminationStatus == 0 else {
            discardPartialOutput()
            throw FileOpsError.failed("ffmpeg: " + (message.split(separator: "\n").last.map(String.init) ?? "exit \(p.terminationStatus)"))
        }
        return message
    }

    /// Raw `ffmpeg -i` header dump (no ffprobe bundled), parsed by MediaInfo.
    static func header(_ input: URL) -> String {
        guard let exe = url else { return "" }
        let p = Process()
        p.executableURL = exe
        p.arguments = ["-hide_banner", "-nostdin", "-i", input.path]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var data = Data()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
}
