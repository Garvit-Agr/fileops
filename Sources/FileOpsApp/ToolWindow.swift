import AppKit
import SwiftUI
import FileOpsCore

/// Opens a tool: runs it straight away if it needs no input, otherwise shows its options/editor window.
@MainActor
enum ToolLauncher {
    private static var windows: [NSWindow] = []

    static func launch(_ tool: FileTool, _ urls: [URL]) {
        if tool.params.isEmpty && tool.editor == .none {
            JobCenter.shared.run(tool: tool, urls, params: Params())
            return
        }
        let model = ToolFormModel(tool: tool, files: urls)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = tool.title
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ToolFormView(model: model) { [weak window] params in
            window?.close()
            if let params { JobCenter.shared.run(tool: tool, urls, params: params) }
        })
        let fit = window.contentView!.fittingSize
        window.setContentSize(NSSize(width: max(fit.width, tool.editor == .none ? 460 : 760), height: min(max(fit.height, 300), 860)))
        window.center()
        windows.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { n in
            Task { @MainActor in windows.removeAll { $0 === (n.object as AnyObject) } }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class ToolFormModel: ObservableObject {
    let tool: FileTool
    let files: [URL]
    @Published var values: [String: String]
    var editor: EditorState?
    init(tool: FileTool, files: [URL]) {
        self.tool = tool
        self.files = files
        values = tool.defaultParams().values
        if tool.editor != .none, let first = files.first { editor = EditorState(kind: tool.editor, url: first, form: self) }
    }
    func binding(_ key: String) -> Binding<String> {
        Binding(get: { self.values[key] ?? "" }, set: { self.values[key] = $0 })
    }
}

struct ToolFormView: View {
    @ObservedObject var model: ToolFormModel
    let done: (Params?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: model.tool.symbol).font(.title2)
                VStack(alignment: .leading) {
                    Text(model.tool.title).font(.headline)
                    Text(model.files.count == 1 ? model.files[0].lastPathComponent : "\(model.files.count) files")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            if let editor = model.editor {
                EditorHost(state: editor, form: model)
                    .frame(minWidth: 640, minHeight: 360)
            }
            if !model.tool.params.isEmpty {
                Form { ForEach(Array(model.tool.params.enumerated()), id: \.offset) { _, spec in row(spec) } }
                    .formStyle(.grouped)
            }
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction).glassButton()
                Button("Run") { done(Params(model.values)) }.keyboardShortcut(.defaultAction).glassButton(prominent: true)
            }
        }
        .padding(16)
        .frame(minWidth: 460)
    }

    @ViewBuilder func row(_ spec: ParamSpec) -> some View {
        switch spec {
        case let .number(key, label, min, max, step, _, unit):
            let b = model.binding(key)
            // Snap to the step ourselves: macOS draws one tick mark per step, so a stepped slider over a
            // wide range (e.g. 0.1–10,000 MB in 0.1 steps = 100,000 ticks) hangs the window.
            let d = Binding<Double>(get: { Swift.min(Swift.max(Double(b.wrappedValue) ?? min, min), max) }, set: { v in
                let snapped = Swift.min(Swift.max((v / step).rounded() * step, min), max)
                b.wrappedValue = step >= 1 ? String(Int(snapped)) : String(format: "%.2f", snapped)
            })
            LabeledContent(label) {
                HStack {
                    if (max - min) / step <= 50 { Slider(value: d, in: min...max, step: step) }
                    else { Slider(value: d, in: min...max) }
                    TextField("", text: b).frame(width: 64).multilineTextAlignment(.trailing)
                    if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
                }
            }
        case let .choice(key, label, options, _):
            Picker(label, selection: model.binding(key)) {
                ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
            }
        case let .toggle(key, label, _):
            let b = model.binding(key)
            Toggle(label, isOn: Binding(get: { b.wrappedValue == "1" }, set: { b.wrappedValue = $0 ? "1" : "0" }))
        case let .text(key, label, placeholder, _):
            TextField(label, text: model.binding(key), prompt: Text(placeholder))
        }
    }
}
