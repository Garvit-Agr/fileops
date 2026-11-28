import AppKit
import SwiftUI
import AVKit
import PDFKit
import FileOpsCore

/// Interactive editors. Each one writes the tool's parameters (rect, rects, shapes, start/end, order…)
/// into the form's values, so the app and the CLI run exactly the same code.
@MainActor
final class EditorState: ObservableObject {
    let kind: EditorKind
    let url: URL
    @Published var image: CGImage?          // preview (image, video frame or PDF page)
    @Published var pixelSize = CGSize(width: 1, height: 1)   // source size the params refer to
    @Published var rects: [CGRect] = []     // source coordinates, top-left origin
    @Published var drag: CGRect?
    @Published var shapes: [AnnotationShape] = []
    @Published var tool = "rect"
    @Published var color = "#FF3B30"
    @Published var text = "Note"
    @Published var pdfPage = 0
    @Published var pdfBoxes: [Int: [CGRect]] = [:]
    @Published var pages: [PageItem] = []
    @Published var meta: [MetaRow] = []
    @Published var player: AVPlayer?
    @Published var marks: [Double] = []
    @Published var bleeps: [(Double, Double)] = []
    var pdf: PDFDocument?
    weak var form: ToolFormModel?

    struct PageItem: Identifiable { let id: Int; var rotation: Int; let thumb: NSImage }
    struct MetaRow: Identifiable { let id: String; let group: String; let name: String; let original: String; var value: String; let editable: Bool; var removed = false }

    init(kind: EditorKind, url: URL, form: ToolFormModel) {
        self.kind = kind
        self.url = url
        self.form = form
        load()
    }

    func load() {
        switch kind {
        case .imageCrop, .imageRedact, .imageAnnotate, .imageAdjust:
            if let d = try? Images.load(url, maxPixel: 1600) {
                image = d.image
                // Params use full-resolution pixels; read the real size.
                if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                   let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
                   let w = p[kCGImagePropertyPixelWidth as String] as? CGFloat, let h = p[kCGImagePropertyPixelHeight as String] as? CGFloat {
                    let o = (p[kCGImagePropertyOrientation as String] as? Int) ?? 1
                    pixelSize = o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
                } else { pixelSize = CGSize(width: d.image.width, height: d.image.height) }
            }
        case .videoCrop, .videoRedact:
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            if let img = try? gen.copyCGImage(at: CMTime(seconds: 1, preferredTimescale: 600), actualTime: nil) {
                image = img
                pixelSize = CGSize(width: img.width, height: img.height)
            }
        case .mediaTrim, .mediaSplit, .audioBleep:
            player = AVPlayer(url: url)
        case .pdfRedact:
            pdf = PDFDocument(url: url)
            renderPDFPage()
        case .pdfPages:
            pdf = PDFDocument(url: url)
            if let pdf {
                pages = (0..<pdf.pageCount).compactMap { i in
                    guard let p = pdf.page(at: i) else { return nil }
                    return PageItem(id: i, rotation: 0, thumb: p.thumbnail(of: CGSize(width: 160, height: 200), for: .cropBox))
                }
            }
        case .metadata:
            Task {
                let fields = (try? await Metadata.read(url)) ?? []
                meta = fields.map { MetaRow(id: $0.key, group: $0.group, name: $0.name, original: $0.value, value: $0.value, editable: $0.editable) }
            }
        default: break
        }
    }

    func renderPDFPage() {
        guard let pdf, let page = pdf.page(at: pdfPage) else { return }
        image = PDFLayout.render(page, dpi: 110)
        let b = page.bounds(for: .cropBox)
        pixelSize = page.rotation % 180 == 0 ? b.size : CGSize(width: b.height, height: b.width)
        rects = pdfBoxes[pdfPage] ?? []
    }

    // MARK: writing params

    func commitRects() {
        guard let form else { return }
        let list = rects.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width)),\(Int($0.height))" }
        switch kind {
        case .imageCrop, .videoCrop: form.values["rect"] = list.last ?? ""
        case .imageRedact, .videoRedact: form.values["rects"] = list.joined(separator: ";")
        case .pdfRedact:
            pdfBoxes[pdfPage] = rects
            form.values["boxes"] = pdfBoxes.sorted { $0.key < $1.key }.flatMap { page, rs in
                rs.map { "\(page + 1):\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width)),\(Int($0.height))" }
            }.joined(separator: ";")
        default: break
        }
    }

    func commitShapes() {
        guard let data = try? JSONEncoder().encode(shapes) else { return }
        form?.values["shapes"] = String(decoding: data, as: UTF8.self)
    }

    func commitPages() {
        form?.values["order"] = pages.map { String($0.id + 1) }.joined(separator: ",")
        form?.values["rotate"] = pages.filter { $0.rotation != 0 }.map { "\($0.id + 1):\($0.rotation)" }.joined(separator: ",")
    }

    func commitMeta() {
        var changes: [String: Any] = [:]
        for r in meta where r.editable {
            if r.removed { changes[r.id] = NSNull() } else if r.value != r.original { changes[r.id] = r.value }
        }
        if let d = try? JSONSerialization.data(withJSONObject: changes, options: [.sortedKeys]) {
            form?.values["changes"] = String(decoding: d, as: UTF8.self)
        }
    }

    func commitMarks() {
        switch kind {
        case .mediaTrim:
            let s = marks.sorted()
            if let a = s.first { form?.values["start"] = String(format: "%.3f", a) }
            if s.count > 1 { form?.values["end"] = String(format: "%.3f", s.last!) }
        case .mediaSplit:
            form?.values["mode"] = "at"
            form?.values["at"] = marks.sorted().map { String(format: "%.3f", $0) }.joined(separator: ", ")
        case .audioBleep:
            form?.values["ranges"] = bleeps.map { String(format: "%.3f-%.3f", $0.0, $0.1) }.joined(separator: "; ")
        default: break
        }
    }

    var currentTime: Double { player?.currentTime().seconds ?? 0 }
}

struct AnnotationShape: Codable, Identifiable {
    var id = UUID()
    var type: String
    var points: [[Double]]
    var color: String
    var width: Double = 8
    var text: String? = nil
    var size: Double? = nil
    enum CodingKeys: String, CodingKey { case type, points, color, width, text, size }
}

struct EditorHost: View {
    @ObservedObject var state: EditorState
    @ObservedObject var form: ToolFormModel

    var body: some View {
        switch state.kind {
        case .imageCrop, .videoCrop: RegionCanvas(state: state, single: true, hint: "Drag to choose the area to keep.")
        case .imageRedact, .videoRedact: RegionCanvas(state: state, single: false, hint: "Drag over everything to black out. Click a box to remove it.")
        case .pdfRedact: VStack {
            HStack {
                Button { state.commitRects(); state.pdfPage = max(0, state.pdfPage - 1); state.renderPDFPage() } label: { Image(systemName: "chevron.left") }
                Text("Page \(state.pdfPage + 1) of \(state.pdf?.pageCount ?? 0)")
                Button { state.commitRects(); state.pdfPage = min((state.pdf?.pageCount ?? 1) - 1, state.pdfPage + 1); state.renderPDFPage() } label: { Image(systemName: "chevron.right") }
            }
            RegionCanvas(state: state, single: false, hint: "Drag boxes over what to remove, or type words to find below.")
        }
        case .imageAnnotate: AnnotateCanvas(state: state)
        case .imageAdjust: AdjustPreview(state: state, form: form)
        case .mediaTrim, .mediaSplit, .audioBleep: MediaMarker(state: state)
        case .pdfPages: PageGrid(state: state)
        case .metadata: MetadataTable(state: state)
        default:
            PreviewImage(url: state.url)
        }
    }
}

/// Maps between view space (fitted image) and source coordinates.
struct Fit {
    let frame: CGRect, source: CGSize
    init(view: CGSize, source: CGSize) {
        self.source = source
        let s = min(view.width / max(source.width, 1), view.height / max(source.height, 1))
        let w = source.width * s, h = source.height * s
        frame = CGRect(x: (view.width - w) / 2, y: (view.height - h) / 2, width: w, height: h)
    }
    var scale: CGFloat { frame.width / max(source.width, 1) }
    func toSource(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max((p.x - frame.minX) / scale, 0), source.width), y: min(max((p.y - frame.minY) / scale, 0), source.height))
    }
    func toView(_ r: CGRect) -> CGRect {
        CGRect(x: frame.minX + r.minX * scale, y: frame.minY + r.minY * scale, width: r.width * scale, height: r.height * scale)
    }
}

struct RegionCanvas: View {
    @ObservedObject var state: EditorState
    let single: Bool
    let hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let fit = Fit(view: geo.size, source: state.pixelSize)
                ZStack(alignment: .topLeading) {
                    if let img = state.image {
                        Image(decorative: img, scale: 1).resizable().frame(width: fit.frame.width, height: fit.frame.height)
                            .offset(x: fit.frame.minX, y: fit.frame.minY)
                    }
                    ForEach(Array(state.rects.enumerated()), id: \.offset) { i, r in
                        let v = fit.toView(r)
                        Rectangle()
                            .fill(single ? Color.clear : Color.black.opacity(0.85))
                            .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 2))
                            .frame(width: v.width, height: v.height).offset(x: v.minX, y: v.minY)
                            .onTapGesture { if !single { state.rects.remove(at: i); state.commitRects() } }
                    }
                    if let d = state.drag {
                        let v = fit.toView(d)
                        Rectangle().stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [5]))
                            .frame(width: v.width, height: v.height).offset(x: v.minX, y: v.minY)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 4).onChanged { g in
                    let a = fit.toSource(g.startLocation), b = fit.toSource(g.location)
                    state.drag = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                }.onEnded { _ in
                    if let d = state.drag, d.width > 2, d.height > 2 {
                        if single { state.rects = [d] } else { state.rects.append(d) }
                        state.commitRects()
                    }
                    state.drag = nil
                })
            }
            .frame(minHeight: 320)
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct AnnotateCanvas: View {
    @ObservedObject var state: EditorState
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("", selection: $state.tool) {
                    Label("Box", systemImage: "rectangle").tag("rect")
                    Label("Oval", systemImage: "circle").tag("ellipse")
                    Label("Arrow", systemImage: "arrow.up.right").tag("arrow")
                    Label("Pen", systemImage: "scribble").tag("pen")
                    Label("Text", systemImage: "textformat").tag("text")
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 300)
                ForEach(["#FF3B30", "#FFCC00", "#34C759", "#007AFF", "#000000", "#FFFFFF"], id: \.self) { c in
                    Circle().fill(Color(cgColor: parseHex(c))).frame(width: 18, height: 18)
                        .overlay(Circle().stroke(Color.primary, lineWidth: state.color == c ? 2 : 0.5))
                        .onTapGesture { state.color = c }
                }
                if state.tool == "text" { TextField("Text", text: $state.text).frame(width: 140) }
                Spacer()
                Button("Undo") { if !state.shapes.isEmpty { state.shapes.removeLast(); state.commitShapes() } }
            }
            GeometryReader { geo in
                let fit = Fit(view: geo.size, source: state.pixelSize)
                ZStack(alignment: .topLeading) {
                    if let img = state.image {
                        Image(decorative: img, scale: 1).resizable().frame(width: fit.frame.width, height: fit.frame.height)
                            .offset(x: fit.frame.minX, y: fit.frame.minY)
                    }
                    Canvas { ctx, _ in
                        for s in state.shapes { draw(s, ctx, fit) }
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let a = fit.toSource(g.startLocation), b = fit.toSource(g.location)
                    let width = max(4, Double(state.pixelSize.width) / 300)
                    if state.tool == "pen" {
                        if g.translation == .zero || state.shapes.last?.type != "pen" || state.drag == nil {
                            state.shapes.append(AnnotationShape(type: "pen", points: [[a.x, a.y]], color: state.color, width: width))
                            state.drag = .zero
                        }
                        state.shapes[state.shapes.count - 1].points.append([b.x, b.y])
                    } else {
                        if state.drag == nil {
                            state.shapes.append(AnnotationShape(type: state.tool, points: [[a.x, a.y], [b.x, b.y]], color: state.color, width: width,
                                                                text: state.tool == "text" ? state.text : nil,
                                                                size: state.tool == "text" ? Double(state.pixelSize.height) / 18 : nil))
                            state.drag = .zero
                        }
                        state.shapes[state.shapes.count - 1].points[state.shapes[state.shapes.count - 1].points.count - 1] = [b.x, b.y]
                    }
                }.onEnded { _ in state.drag = nil; state.commitShapes() })
            }
            .frame(minHeight: 320)
        }
    }

    func draw(_ s: AnnotationShape, _ ctx: GraphicsContext, _ fit: Fit) {
        let pts = s.points.map { CGPoint(x: fit.frame.minX + $0[0] * fit.scale, y: fit.frame.minY + $0[1] * fit.scale) }
        guard let a = pts.first else { return }
        let b = pts.last ?? a
        let color = Color(cgColor: parseHex(s.color))
        let lw = max(1.5, s.width * fit.scale)
        let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        switch s.type {
        case "rect": ctx.stroke(Path(box), with: .color(color), lineWidth: lw)
        case "ellipse": ctx.stroke(Path(ellipseIn: box), with: .color(color), lineWidth: lw)
        case "arrow", "line":
            var p = Path(); p.move(to: a); p.addLine(to: b)
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round))
            let ang = atan2(b.y - a.y, b.x - a.x), len = max(lw * 4, 12)
            var head = Path(); head.move(to: b)
            head.addLine(to: CGPoint(x: b.x - len * cos(ang - .pi / 7), y: b.y - len * sin(ang - .pi / 7)))
            head.addLine(to: CGPoint(x: b.x - len * cos(ang + .pi / 7), y: b.y - len * sin(ang + .pi / 7)))
            head.closeSubpath(); ctx.fill(head, with: .color(color))
        case "pen":
            var p = Path(); p.addLines(pts)
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
        case "text":
            ctx.draw(Text(s.text ?? "").font(.system(size: max(8, (s.size ?? 48) * fit.scale), weight: .bold)).foregroundColor(color), at: a, anchor: .topLeading)
        default: break
        }
    }
}

func parseHex(_ hex: String) -> CGColor {
    var s = hex; if s.hasPrefix("#") { s.removeFirst() }
    let v = UInt32(s, radix: 16) ?? 0
    return CGColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
}

struct AdjustPreview: View {
    @ObservedObject var state: EditorState
    @ObservedObject var form: ToolFormModel
    var body: some View {
        // Re-rendered whenever a slider in the form below changes.
        if let img = state.image, let small = Optional(Images.scaled(img, by: min(1, 900 / Double(max(img.width, img.height))))) {
            Image(decorative: ImageAdjust.apply(small, Params(form.values)), scale: 1).resizable().aspectRatio(contentMode: .fit)
        }
    }
}

struct MediaMarker: View {
    @ObservedObject var state: EditorState
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let p = state.player {
                PlayerView(player: p).frame(minHeight: 240)
            }
            HStack {
                switch state.kind {
                case .mediaTrim:
                    Button("Set Start") { setMark(0) }
                    Button("Set End") { setMark(1) }
                    Text(state.marks.sorted().map { String(format: "%.2fs", $0) }.joined(separator: " → ")).monospacedDigit()
                case .mediaSplit:
                    Button("Add Split Point Here") { state.marks.append(state.currentTime); state.commitMarks() }
                    Button("Clear") { state.marks = []; state.commitMarks() }
                    Text(state.marks.sorted().map { String(format: "%.2fs", $0) }.joined(separator: ", ")).monospacedDigit()
                default:
                    Button("Bleep Start") { state.marks = [state.currentTime] }
                    Button("Bleep End") {
                        if let s = state.marks.first, state.currentTime > s { state.bleeps.append((s, state.currentTime)); state.marks = []; state.commitMarks() }
                    }
                    Text(state.bleeps.map { String(format: "%.2f–%.2f", $0.0, $0.1) }.joined(separator: "; ")).monospacedDigit()
                }
            }
            Text("Play or scrub, then mark the position. Formats AVFoundation can't play (MKV, WebM, AVI, WMV) need the times typed below.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    func setMark(_ i: Int) {
        if state.marks.count < 2 { state.marks = [0, state.player?.currentItem?.duration.seconds ?? 0].map { $0.isFinite ? $0 : 0 } }
        state.marks[i] = state.currentTime
        state.commitMarks()
    }
}

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView(); v.player = player; v.controlsStyle = .inline; v.showsFrameSteppingButtons = true; return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {}
}

struct PageGrid: View {
    @ObservedObject var state: EditorState
    var body: some View {
        VStack(alignment: .leading) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130))], spacing: 12) {
                    ForEach(Array(state.pages.enumerated()), id: \.element.id) { pos, item in
                        VStack(spacing: 4) {
                            Image(nsImage: item.thumb).resizable().aspectRatio(contentMode: .fit).frame(height: 150)
                                .rotationEffect(.degrees(Double(item.rotation)))
                            Text("Page \(item.id + 1)").font(.caption)
                            HStack(spacing: 6) {
                                Button { move(pos, -1) } label: { Image(systemName: "arrow.left") }.disabled(pos == 0)
                                Button { state.pages[pos].rotation = (item.rotation + 90) % 360; state.commitPages() } label: { Image(systemName: "rotate.right") }
                                Button { state.pages.remove(at: pos); state.commitPages() } label: { Image(systemName: "trash") }
                                Button { move(pos, 1) } label: { Image(systemName: "arrow.right") }.disabled(pos == state.pages.count - 1)
                            }.buttonStyle(.borderless)
                        }
                        .padding(6).background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                    }
                }.padding(4)
            }
            Text("\(state.pages.count) pages kept").font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { state.commitPages() }
    }
    func move(_ i: Int, _ d: Int) { state.pages.swapAt(i, i + d); state.commitPages() }
}

struct MetadataTable: View {
    @ObservedObject var state: EditorState
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if state.meta.isEmpty { Text("No metadata found.").foregroundStyle(.secondary) }
                ForEach(Array(state.meta.enumerated()), id: \.element.id) { i, row in
                    HStack {
                        Text(row.group).font(.caption2).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                        Text(row.name).font(.callout).frame(width: 160, alignment: .leading).lineLimit(1)
                        if row.editable {
                            TextField("", text: Binding(get: { state.meta[i].value }, set: { state.meta[i].value = $0; state.commitMeta() }))
                                .strikethrough(row.removed)
                            Button { state.meta[i].removed.toggle(); state.commitMeta() } label: {
                                Image(systemName: row.removed ? "arrow.uturn.backward" : "minus.circle")
                            }.buttonStyle(.borderless).help(row.removed ? "Keep" : "Remove")
                        } else {
                            Text(row.value).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                            Spacer()
                        }
                    }
                }
            }.padding(4)
        }
        .frame(minHeight: 280)
    }
}

struct PreviewImage: View {
    let url: URL
    var body: some View {
        if let img = NSImage(contentsOf: url) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
        } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 128, height: 128)
        }
    }
}
