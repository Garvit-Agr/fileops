import AppKit
import Darwin
import FileOpsCore

/// Development-only launch flags for checking the UI without screen-recording permission:
///   --demo-wheel convert|tools|actions <file…>   show the wheel at the screen centre
///   --demo-highlight <n>                         with --demo-wheel: show segment n as hovered
///   --demo-tool <tool-id> <file>                 open a tool's window/editor
///   --demo-updates                               open Check for Updates (runs a real check)
///   --demo-upgrade "<name=version …>"            start that upgrade through the updater service
///   --demo-convert <format> <file…>              convert in the real sandboxed app, write
///                                                <container>/tmp/demo-report.txt, then quit
///   --probe-network                              try a TCP connect to 127.0.0.1:9 (loopback only)
///                                                and record whether the sandbox allowed it
///   --snapshot <seconds>                         after a delay, write each window to
///                                                <container>/tmp/snap-N.png, then quit
@MainActor
enum DebugHooks {
    static func run(wheel: WheelController) {
        let args = CommandLine.arguments
        func files(after i: Int) -> [URL] {
            args.dropFirst(i + 1).prefix { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
        }
        if let i = args.firstIndex(of: "--demo-wheel"), i + 1 < args.count, let kind = WheelKind(rawValue: args[i + 1]) {
            let f = files(after: i + 1)
            let c = NSScreen.main.map { NSPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? .zero
            wheel.show(kind, files: f, at: c, keyboard: true)
            if let h = args.firstIndex(of: "--demo-highlight"), h + 1 < args.count, let n = Int(args[h + 1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { wheel.debugHighlight(n) }
            }
        }
        if let i = args.firstIndex(of: "--demo-tool"), i + 1 < args.count, let tool = Registry.shared.tool(id: args[i + 1]) {
            ToolLauncher.launch(tool, files(after: i + 1))
        }
        if args.contains("--probe-network") {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            var result = "socket() failed: errno \(errno) (\(String(cString: strerror(errno))))"
            if fd >= 0 {
                var addr = sockaddr_in()
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = in_port_t(9).bigEndian
                addr.sin_addr.s_addr = inet_addr("127.0.0.1")
                let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                result = r == 0 ? "connect() SUCCEEDED (network allowed!)" : "connect() denied: errno \(errno) (\(String(cString: strerror(errno))))"
                close(fd)
            }
            try? result.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("probe.txt"), atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
        if let i = args.firstIndex(of: "--demo-convert"), i + 1 < args.count {
            let f = files(after: i + 1)
            // For this run only (the argument domain is never saved), so your own settings stay as they are.
            UserDefaults.standard.setVolatileDomain([Pref.revealOutputs: false, Pref.sounds: false], forName: UserDefaults.argumentDomain)
            for url in f {
                if let fmt = Registry.shared.format(id: args[i + 1], for: url) { JobCenter.shared.convert([url], to: fmt) }
            }
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { t in
                MainActor.assumeIsolated {
                    guard !JobCenter.shared.jobs.contains(where: { $0.state == .running }) else { return }
                    t.invalidate()
                    let report = JobCenter.shared.jobs.map { j in
                        "\(j.title): \(j.state) \(j.outputs.map(\.lastPathComponent)) \(j.errors)"
                    }.joined(separator: "\n")
                    try? report.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("demo-report.txt"), atomically: true, encoding: .utf8)
                    NSApp.terminate(nil)
                }
            }
        }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count, let delay = Double(args[i + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                let dir = FileManager.default.temporaryDirectory
                for (n, w) in NSApp.windows.enumerated() where w.isVisible {
                    guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("snap-\(n).png"))
                }
                NSApp.terminate(nil)
            }
        }
    }
}
