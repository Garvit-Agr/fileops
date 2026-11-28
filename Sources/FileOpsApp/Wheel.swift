import AppKit
import SwiftUI
import FileOpsCore

struct WheelItem: Identifiable {
    enum Action { case convert(OutputFormat), tool(FileTool), action(FileAction) }
    let id: String
    let label: String
    let symbol: String
    let action: Action
}

/// Ring layout shared by drawing and hit-testing. Angles are in degrees, clockwise from 12 o'clock.
/// One compact ring; more than `perPage` items are paged with a MORE segment.
struct WheelGeometry {
    struct Segment { let index: Int; let start: Double; let end: Double }
    static let size: CGFloat = 300        // window
    static let dish: CGFloat = 136        // outer radius of the glass dish
    static let outer: CGFloat = 124       // segments
    static let inner: CGFloat = 46
    static let well: CGFloat = 38         // centre well
    static let perPage = 8
    let segments: [Segment]

    init(count: Int) {
        let step = 360.0 / Double(max(count, 1))
        segments = (0..<count).map { k in
            let mid = Double(k) * step
            return Segment(index: k, start: mid - step / 2, end: mid + step / 2)
        }
    }

    /// Index under a point relative to the wheel centre (y up, AppKit style). nil = centre or outside.
    func hit(_ p: CGPoint) -> Int? {
        let r = hypot(p.x, p.y)
        guard r > Self.inner - 4, r < Self.dish + 26, !segments.isEmpty else { return nil }
        var deg = atan2(p.x, p.y) * 180 / .pi
        if deg < 0 { deg += 360 }
        for s in segments {
            var a = deg
            if a > s.end { a -= 360 }
            if a < s.start { a += 360 }
            if a >= s.start && a < s.end { return s.index }
        }
        return nil
    }
}

@MainActor
final class WheelModel: ObservableObject {
    @Published var kind: WheelKind
    @Published var items: [WheelItem]
    @Published var highlighted: Int?
    @Published var files: [URL]
    @Published var page = 0
    @Published var appeared = false

    init(kind: WheelKind, files: [URL]) {
        self.kind = kind
        self.files = files
        self.items = WheelItems.items(kind, files)
    }
    func switchKind(_ k: WheelKind) {
        kind = k
        items = WheelItems.items(k, files)
        highlighted = nil
        page = 0
    }

    static let more = WheelItem(id: "more", label: "More", symbol: "ellipsis", action: .action(.copy))
    var pageCount: Int {
        items.count <= WheelGeometry.perPage ? 1 : Int(ceil(Double(items.count) / Double(WheelGeometry.perPage - 1)))
    }
    /// Items on the current page (with a trailing MORE segment when paged).
    var visible: [WheelItem] {
        guard pageCount > 1 else { return items }
        let n = WheelGeometry.perPage - 1
        let slice = Array(items.dropFirst(page * n).prefix(n))
        return slice + [Self.more]
    }
    func nextPage() { page = (page + 1) % max(pageCount, 1); highlighted = nil }
    var geometry: WheelGeometry { WheelGeometry(count: visible.count) }
}

/// A wedge of the ring with soft, rounded corners and a gap to its neighbours ("pillow").
struct PillowSector: Shape {
    let start: Double, end: Double
    var inner: CGFloat = WheelGeometry.inner, outer: CGFloat = WheelGeometry.outer
    var gap: CGFloat = 5, radius: CGFloat = 11

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = radius
        let ri = inner + r, ro = outer - r
        let half = gap / 2 + r
        // Angular inset so straight sides stay `half` away from the dividing line at each radius.
        let ai = asin(min(1, half / ri)) * 180 / .pi, ao = asin(min(1, half / ro)) * 180 / .pi
        var core = Path()
        core.addArc(center: c, radius: ro, startAngle: .degrees(start + ao - 90), endAngle: .degrees(end - ao - 90), clockwise: false)
        core.addArc(center: c, radius: ri, startAngle: .degrees(end - ai - 90), endAngle: .degrees(start + ai - 90), clockwise: true)
        core.closeSubpath()
        // Grow the shrunken core back by `r` with round joins = rounded corners.
        if #available(macOS 14.0, *) {
            let grown = core.cgPath.copy(strokingWithWidth: 2 * r, lineCap: .round, lineJoin: .round, miterLimit: 1)
            return Path(core.cgPath.union(grown))
        }
        var p = Path()
        let g = gap / 2 / outer * 180 / .pi
        p.addArc(center: c, radius: outer, startAngle: .degrees(start + g - 90), endAngle: .degrees(end - g - 90), clockwise: false)
        p.addArc(center: c, radius: inner, startAngle: .degrees(end - g - 90), endAngle: .degrees(start + g - 90), clockwise: true)
        p.closeSubpath()
        return p
    }
}

struct WheelView: View {
    @ObservedObject var model: WheelModel
    @AppStorage(Pref.solidStyle) var solid = false
    private let S = WheelGeometry.size

    var body: some View {
        let geo = model.geometry
        let items = model.visible
        ZStack {
            dish
            ForEach(geo.segments, id: \.index) { s in
                segment(items[s.index], s, hot: model.highlighted == s.index)
            }
        }
        .frame(width: S, height: S)
        .glassGroup(spacing: 2, solid: solid)
        // Outside the glass group: inside it, the glass is drawn over the centre's text.
        .overlay(centre)
        .scaleEffect(model.appeared ? 1 : 0.55)
        .opacity(model.appeared ? 1 : 0)
        .animation(.spring(response: 0.32, dampingFraction: 0.72), value: model.appeared)
        .animation(.easeInOut(duration: 0.18), value: model.page)
        .onAppear { DispatchQueue.main.async { model.appeared = true } }
    }

    /// The round glass plate with a glossy rim that holds the segments.
    var dish: some View {
        let d = WheelGeometry.dish * 2
        return ZStack {
            Color.clear.frame(width: d, height: d)
                .glassSurface(Circle(), solid: solid)
                .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
            Circle()
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.25), .black.opacity(0.18), .white.opacity(0.6)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2.5)
                .frame(width: d, height: d)
            Circle()
                .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                .frame(width: d - 9, height: d - 9)
        }
        .allowsHitTesting(false)
    }

    /// FileOps' selection colour: the teal → indigo of the app icon.
    static let selection = LinearGradient(colors: [Color(red: 0.10, green: 0.62, blue: 0.62), Color(red: 0.20, green: 0.27, blue: 0.66)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing)

    func segment(_ item: WheelItem, _ s: WheelGeometry.Segment, hot: Bool) -> some View {
        let shape = PillowSector(start: s.start, end: s.end)
        let lp = labelPoint(s)
        return ZStack {
            // Soft "pillow" light: bright top edge fading down.
            shape.fill(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                .blendMode(.plusLighter)
            // Selection: a solid colour fill fades in under the label (no size change, so no overlap).
            shape.fill(Self.selection).opacity(hot ? 0.92 : 0)
            shape.stroke(Color.white.opacity(hot ? 0.45 : 0.8), lineWidth: 0.8)
            label(item, hot: hot).position(lp)
        }
        .frame(width: S, height: S)
        // Same frosted surface whether hovered or not; non-interactive so it doesn't morph on hover.
        .glassSurface(shape, tint: Color.white.opacity(solid ? 1 : 0.35), interactive: false, solid: solid)
        .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
        .animation(.easeOut(duration: 0.15), value: hot)
    }

    func labelPoint(_ s: WheelGeometry.Segment) -> CGPoint {
        let mid = (s.start + s.end) / 2 * .pi / 180
        let r = (WheelGeometry.inner + WheelGeometry.outer) / 2 + 2
        return CGPoint(x: S / 2 + r * sin(mid), y: S / 2 - r * cos(mid))
    }

    func label(_ item: WheelItem, hot: Bool) -> some View {
        let isFormat: Bool = { if case .convert = item.action { return true }; return false }()
        return VStack(spacing: 4) {
            if !isFormat { Image(systemName: item.symbol).font(.system(size: 15, weight: .medium)) }
            Text(item.label.uppercased())
                .font(.system(size: isFormat ? 12.5 : 9, weight: .bold))
                .tracking(isFormat ? 0.4 : 0.6)
                .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.75)
        }
        .frame(width: 66)
        .foregroundStyle(hot ? Color.white : Color.primary.opacity(0.88))
    }

    /// Inset well in the middle: says what will happen.
    var centre: some View {
        let d = WheelGeometry.well * 2
        return ZStack {
            Circle().fill(Color.black.opacity(solid ? 0.06 : 0.10))
            Circle().strokeBorder(LinearGradient(colors: [.black.opacity(0.28), .white.opacity(0.85)], startPoint: .top, endPoint: .bottom), lineWidth: 2)
            VStack(spacing: 2) {
                if let h = model.highlighted, h < model.visible.count {
                    Text(model.visible[h].id == "more" ? "NEXT PAGE" : model.visible[h].label.uppercased())
                        .font(.system(size: 9.5, weight: .heavy)).tracking(0.4)
                        .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.7)
                } else {
                    Text(model.kind.title.uppercased()).font(.system(size: 9.5, weight: .heavy)).tracking(0.6)
                    Text(model.files.count == 1 ? model.files[0].pathExtension.uppercased() : model.files.isEmpty ? "" : "\(model.files.count) FILES")
                        .font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.secondary)
                    if model.items.isEmpty { Text("NOTHING HERE").font(.system(size: 7.5, weight: .semibold)).foregroundStyle(.secondary) }
                }
                if model.pageCount > 1 {
                    HStack(spacing: 3) {
                        ForEach(0..<model.pageCount, id: \.self) { i in
                            Circle().fill(i == model.page ? Color.primary.opacity(0.75) : Color.primary.opacity(0.2)).frame(width: 4, height: 4)
                        }
                    }.padding(.top, 2)
                }
            }
            .frame(width: d - 10)
        }
        .frame(width: d, height: d)
        .allowsHitTesting(false)
    }
}

final class WheelPanel: NSPanel {
    var keyboardMode = false
    override var canBecomeKey: Bool { keyboardMode }
}

/// Transparent top view: receives the drop (and mouse/keys in keyboard mode).
final class WheelDropView: NSView {
    var model: WheelModel!
    var onChoose: ((WheelItem, [URL]) -> Void)?
    var onCancel: (() -> Void)?
    var onDropStarted: (() -> Void)?
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        // macOS treats fully transparent window pixels as "not there", so drags over the gaps,
        // centre or rim would fall through to Finder folders behind the wheel (spring-loading,
        // or even dropping into them). An invisible 1%-alpha disc makes the whole wheel solid
        // for hit-testing while staying visually clear; the square's corners still pass through.
        wantsLayer = true
        let catcher = CAShapeLayer()
        catcher.path = CGPath(ellipseIn: bounds.insetBy(dx: 2, dy: 2), transform: nil)
        catcher.fillColor = NSColor.black.withAlphaComponent(0.01).cgColor
        layer?.addSublayer(catcher)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func index(at windowPoint: NSPoint) -> Int? {
        let p = convert(windowPoint, from: nil)
        return model.geometry.hit(CGPoint(x: p.x - bounds.midX, y: p.y - bounds.midY))
    }

    private var moreTimer: Timer?

    private func setHighlight(_ i: Int?) {
        guard i != model.highlighted else { return }
        model.highlighted = i
        moreTimer?.invalidate(); moreTimer = nil
        guard let i else { return }
        // Resting on MORE flips to the next page (works mid-drag, no click needed).
        if i < model.visible.count, model.visible[i].id == "more" {
            moreTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.model.highlighted == i else { return }
                    self.model.nextPage()
                    Feedback.open()
                }
            }
        }
    }

    /// The real item under `i` (nil for MORE / out of range).
    private func item(_ i: Int?) -> WheelItem? {
        guard let i, i < model.visible.count, model.visible[i].id != "more" else { return nil }
        return model.visible[i]
    }

    // MARK: drag destination
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // The sandbox lets a drop target read the dragged files; fill the wheel if it opened without them.
        if model.files.isEmpty {
            let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            flowLog.notice("drag entered wheel, read \(describe(urls), privacy: .public)")
            if !urls.isEmpty { model.files = urls; model.switchKind(model.kind) }
        } else {
            flowLog.info("drag entered wheel")
        }
        return draggingUpdated(sender)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDropStarted?()
        return true
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        setHighlight(index(at: sender.draggingLocation))
        return model.highlighted == nil ? .generic : .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { setHighlight(nil) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard let chosen = item(index(at: sender.draggingLocation)), !urls.isEmpty else {
            flowLog.notice("dropped on wheel centre/outside a segment (\(describe(urls), privacy: .public)); cancelled")
            onCancel?(); return true   // dropped in the centre = cancel
        }
        flowLog.notice("dropped on '\(chosen.label, privacy: .public)' with \(describe(urls), privacy: .public)")
        onChoose?(chosen, urls)
        return true
    }

    // MARK: mouse + keyboard (keyboard mode)
    override func updateTrackingAreas() {
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseMoved(with event: NSEvent) { setHighlight(index(at: event.locationInWindow)) }
    override func mouseDown(with event: NSEvent) {
        let i = index(at: event.locationInWindow)
        if let i, i < model.visible.count, model.visible[i].id == "more" { model.nextPage(); return }
        if let chosen = item(i) { onChoose?(chosen, model.files) } else { onCancel?() }
    }
    override func keyDown(with event: NSEvent) {
        let n = model.visible.count
        switch event.keyCode {
        case 53: onCancel?()                                         // esc
        case 36, 76:                                                 // return / enter
            if let i = model.highlighted, i < n, model.visible[i].id == "more" { model.nextPage() }
            else if let chosen = item(model.highlighted) { onChoose?(chosen, model.files) }
        case 48:                                                     // tab: next wheel
            let all = WheelKind.allCases
            let next = all[(all.firstIndex(of: model.kind)! + (event.modifierFlags.contains(.shift) ? all.count - 1 : 1)) % all.count]
            model.switchKind(next)
        case 123, 126:                                               // left / up
            guard n > 0 else { return }
            setHighlight(((model.highlighted ?? 0) - 1 + n) % n)
        case 124, 125:                                               // right / down
            guard n > 0 else { return }
            setHighlight(model.highlighted.map { ($0 + 1) % n } ?? 0)
        default: super.keyDown(with: event)
        }
    }
}

/// Shows/hides the wheel and dispatches the chosen item.
@MainActor
final class WheelController {
    private var panel: WheelPanel?
    private var model: WheelModel?
    var onClosed: (() -> Void)?
    /// True from the moment a drop starts on the wheel until it has been handled.
    private(set) var dropInFlight = false

    var isShown: Bool { panel?.isVisible == true }

    func show(_ kind: WheelKind, files: [URL], at point: NSPoint, keyboard: Bool = false) {
        if let model, isShown {          // already open: just switch wheels
            // Keep files the wheel already read from the drag when the caller couldn't read them.
            if !files.isEmpty { model.files = files }
            model.switchKind(kind)
            return
        }
        let model = WheelModel(kind: kind, files: files)
        self.model = model
        let size = WheelGeometry.size
        var origin = NSPoint(x: point.x - size / 2, y: point.y - size / 2)
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) ?? NSScreen.main {
            let f = screen.visibleFrame
            origin.x = min(max(origin.x, f.minX), f.maxX - size)
            origin.y = min(max(origin.y, f.minY), f.maxY - size)
        }
        let panel = WheelPanel(contentRect: NSRect(origin: origin, size: NSSize(width: size, height: size)),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.keyboardMode = keyboard
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false

        let root = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        let host = NSHostingView(rootView: WheelView(model: model))
        host.frame = root.bounds
        root.addSubview(host)
        let drop = WheelDropView(frame: root.bounds)
        drop.model = model
        drop.onChoose = { [weak self] item, urls in self?.choose(item, urls) }
        drop.onCancel = { [weak self] in self?.hide() }
        drop.onDropStarted = { [weak self] in self?.dropInFlight = true }
        root.addSubview(drop)
        panel.contentView = root
        self.panel = panel

        if keyboard {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(drop)
        } else {
            panel.orderFrontRegardless()
        }
        Feedback.open()
    }

    /// Development aid: pretend segment `i` is hovered (for snapshots).
    func debugHighlight(_ i: Int) { model?.highlighted = i }

    func hide() {
        dropInFlight = false
        panel?.orderOut(nil)
        panel = nil
        model = nil
        onClosed?()
    }

    private func choose(_ item: WheelItem, _ urls: [URL]) {
        hide()
        switch item.action {
        case .convert(let format): JobCenter.shared.convert(urls, to: format)
        case .tool(let tool): ToolLauncher.launch(tool, urls)
        case .action(let a): FileActions.perform(a, urls)
        }
    }
}
