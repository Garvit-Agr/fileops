import Foundation

/// All converters and tools. The wheel asks it what applies to the dropped files.
public final class Registry: @unchecked Sendable {
    public static let shared = Registry()

    public private(set) var converters: [Converter] = []
    public private(set) var tools: [FileTool] = []

    private init() {
        converters = BuiltIns.converters()
        tools = BuiltIns.tools()
    }

    public func register(_ c: Converter) { converters.append(c) }
    public func register(_ t: FileTool) { tools.append(t) }

    /// Output formats offered for every one of `urls` (intersection), in a stable order.
    public func outputs(for urls: [URL]) -> [OutputFormat] {
        guard let first = urls.first else { return [] }
        var order: [OutputFormat] = []
        var seen = Set<String>()
        for c in converters {
            for f in c.outputs(for: first) where !seen.contains(f.id) {
                seen.insert(f.id); order.append(f)
            }
        }
        return order.filter { f in urls.dropFirst().allSatisfy { u in converter(for: u, to: f) != nil } }
    }

    public func converter(for url: URL, to format: OutputFormat) -> Converter? {
        converters.first { $0.outputs(for: url).contains { $0.id == format.id } }
    }

    public func format(id: String, for url: URL) -> OutputFormat? {
        for c in converters { if let f = c.outputs(for: url).first(where: { $0.id == id }) { return f } }
        return nil
    }

    /// Tools that accept all `urls`. Combined tools (merge/join) need 2+ files to make sense, but are still listed for one.
    public func tools(for urls: [URL]) -> [FileTool] {
        guard !urls.isEmpty else { return [] }
        return tools.filter { t in
            if t.multiInput == .single && urls.count > 1 { return false }
            return urls.allSatisfy { t.accepts($0) }
        }
    }

    public func tool(id: String) -> FileTool? { tools.first { $0.id == id } }

    // MARK: Running

    /// Converts each URL; returns all outputs. Errors are collected per file rather than aborting the batch.
    public func convert(_ urls: [URL], to formatID: String, params: Params, ctx: JobContext) async -> (outputs: [URL], errors: [(URL, Error)]) {
        var outs: [URL] = []
        var errs: [(URL, Error)] = []
        for (i, url) in urls.enumerated() {
            if Task.isCancelled { break }   // Cancel stops the whole batch, not just the file in progress
            guard let f = format(id: formatID, for: url), let c = converter(for: url, to: f) else {
                errs.append((url, FileOpsError.unsupported("\(url.lastPathComponent) → \(formatID)"))); continue
            }
            let sub = SubProgress(ctx: ctx, index: i, count: urls.count)
            do {
                let o = try await c.convert(url, to: f, params: params, ctx: sub.context)
                outs += o
            } catch {
                errs.append((url, error))
            }
        }
        return (outs, errs)
    }

    public func run(tool: FileTool, _ urls: [URL], params: Params, ctx: JobContext) async -> (outputs: [URL], errors: [(URL, Error)]) {
        var merged = tool.defaultParams()
        for (k, v) in params.values { merged[k] = v }
        switch tool.multiInput {
        case .combined, .single:
            do { return (try await tool.run(urls, params: merged, ctx: ctx), []) }
            catch { return ([], [(urls.first ?? URL(fileURLWithPath: "/"), error)]) }
        case .each:
            var outs: [URL] = []
            var errs: [(URL, Error)] = []
            for (i, url) in urls.enumerated() {
                if Task.isCancelled { break }
                let sub = SubProgress(ctx: ctx, index: i, count: urls.count)
                do { outs += try await tool.run([url], params: merged, ctx: sub.context) }
                catch { errs.append((url, error)) }
            }
            return (outs, errs)
        }
    }
}

/// Maps one file's 0…1 progress into its slice of a batch.
struct SubProgress {
    let context: JobContext
    init(ctx: JobContext, index: Int, count: Int) {
        let n = Double(max(count, 1))
        let base = Double(index) / n
        context = JobContext(outputDirectory: ctx.outputDirectory) { f, note in
            ctx.progress(base + f / n, note)
        }
    }
}
