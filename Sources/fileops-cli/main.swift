import Foundation
import FileOpsCore

// Dev-only harness: runs the same converters/tools as the app, without UI or sandbox.
//   fileops-cli list <files…>
//   fileops-cli convert <format> <outdir> <files…> [key=value…]
//   fileops-cli tool <tool-id> <outdir> <files…> [key=value…]
//   fileops-cli formats            (every converter's outputs for a sample of extensions)

func usage() -> Never {
    FileHandle.standardError.write("""
    usage:
      fileops-cli list <files…>
      fileops-cli convert <format> <outdir> <files…> [key=value…]
      fileops-cli tool <tool-id> <outdir> <files…> [key=value…]
      fileops-cli tools

    """.data(using: .utf8)!)
    exit(2)
}

var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { usage() }
args.removeFirst()

func split(_ rest: [String]) -> ([URL], Params) {
    var urls: [URL] = []
    var p = Params()
    for a in rest {
        if let eq = a.firstIndex(of: "="), !FileManager.default.fileExists(atPath: a) {
            p[String(a[..<eq])] = String(a[a.index(after: eq)...])
        } else {
            urls.append(URL(fileURLWithPath: a).standardizedFileURL)
        }
    }
    return (urls, p)
}

func report(_ r: (outputs: [URL], errors: [(URL, Error)])) -> Never {
    for o in r.outputs { print("OK  \(o.path)") }
    for (u, e) in r.errors { print("ERR \(u.lastPathComponent): \(e.localizedDescription)") }
    exit(r.errors.isEmpty && !r.outputs.isEmpty ? 0 : 1)
}

let reg = Registry.shared
let ctx: (URL) -> JobContext = { out in
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    return JobContext(outputDirectory: out) { f, note in
        FileHandle.standardError.write(String(format: "\r%5.1f%% %@", f * 100, note ?? "").data(using: .utf8)!)
    }
}

Task {
    switch cmd {
    case "list":
        let (urls, _) = split(args)
        print("convert:", reg.outputs(for: urls).map(\.id).joined(separator: " "))
        print("tools:  ", reg.tools(for: urls).map(\.id).joined(separator: " "))
        exit(0)
    case "tools":
        for t in reg.tools { print(t.id.padding(toLength: 22, withPad: " ", startingAt: 0), t.title) }
        exit(0)
    case "convert":
        guard args.count >= 3 else { usage() }
        let fmt = args[0]
        let out = URL(fileURLWithPath: args[1])
        let (urls, p) = split(Array(args.dropFirst(2)))
        let r = await reg.convert(urls, to: fmt, params: p, ctx: ctx(out))
        FileHandle.standardError.write("\n".data(using: .utf8)!)
        report(r)
    case "tool":
        guard args.count >= 3, let tool = reg.tool(id: args[0]) else { usage() }
        let out = URL(fileURLWithPath: args[1])
        let (urls, p) = split(Array(args.dropFirst(2)))
        let r = await reg.run(tool: tool, urls, params: p, ctx: ctx(out))
        FileHandle.standardError.write("\n".data(using: .utf8)!)
        report(r)
    default:
        usage()
    }
}
// Keep the main run loop free (AppKit's HTML importer must run on the main thread).
dispatchMain()
