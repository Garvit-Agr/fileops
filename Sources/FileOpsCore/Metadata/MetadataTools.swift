import Foundation

struct MetadataStripTool: FileTool {
    let id = "meta.strip", title = "Remove Metadata", symbol = "eye.slash"
    let category = ToolCategory.metadata
    func accepts(_ url: URL) -> Bool { Metadata.supports(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        [try await Metadata.strip(inputs[0], ctx: ctx)]
    }
}

struct MetadataEditTool: FileTool {
    let id = "meta.edit", title = "Edit Metadata", symbol = "tag"
    let category = ToolCategory.metadata
    let multiInput = MultiInput.single
    let editor = EditorKind.metadata
    var params: [ParamSpec] {[
        .text(key: "changes", label: "Changes (JSON {key: value or null})", placeholder: "{}", defaultValue: "{}"),
    ]}
    func accepts(_ url: URL) -> Bool { Metadata.supports(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let raw = (try? JSONSerialization.jsonObject(with: Data(params.string("changes", "{}").utf8))) as? [String: Any] ?? [:]
        var changes: [String: String?] = [:]
        for (k, v) in raw { changes[k] = v is NSNull ? .some(nil) : .some("\(v)") }
        guard !changes.isEmpty else { throw FileOpsError.failed("No changes") }
        return [try await Metadata.write(inputs[0], changes: changes, ctx: ctx)]
    }
}

struct MetadataViewTool: FileTool {
    let id = "meta.view", title = "Metadata Report", symbol = "info.circle"
    let category = ToolCategory.metadata
    func accepts(_ url: URL) -> Bool { Metadata.supports(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let fields = try await Metadata.read(inputs[0])
        let out = ctx.outputURL(for: inputs[0], ext: "txt", suffix: "-metadata")
        try Metadata.report(fields, for: inputs[0]).write(to: out, atomically: true, encoding: .utf8)
        return [out]
    }
}
