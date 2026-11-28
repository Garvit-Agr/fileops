import AppKit

/// Notices when the user is dragging files anywhere on screen and taps a wheel modifier.
///
/// No Accessibility or Input Monitoring permission is needed:
/// - global *mouse* monitors are allowed for any app;
/// - a new drag rewrites the system drag pasteboard, so its changeCount tells us a drag began;
/// - `NSEvent.modifierFlags` / `pressedMouseButtons` are readable class properties.
@MainActor
final class DragWatcher {
    var onWheel: ((WheelKind, [URL], NSPoint) -> Void)?
    var onDragEnded: (() -> Void)?

    private var monitors: [Any] = []
    private var poll: Timer?
    private let dragPB = NSPasteboard(name: .drag)
    private var lastChange: Int
    private var dragging = false
    private var dragFiles: [URL] = []
    private var flagsAtStart: NSEvent.ModifierFlags = []
    private var pending: (kind: WheelKind, since: Date)?
    private var shownKind: WheelKind?

    init() { lastChange = NSPasteboard(name: .drag).changeCount }

    func start() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            Task { @MainActor in self?.mouseActivity() }
        }) { monitors.append(m) }
        // Drags inside our own windows (e.g. the Float shelf) don't reach the global monitor.
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            Task { @MainActor in self?.mouseActivity() }
            return e
        }) { monitors.append(m) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        poll?.invalidate()
    }

    /// Called by the wheel once it has handled (or cancelled) the drop.
    func reset() {
        dragging = false
        pending = nil
        shownKind = nil
        poll?.invalidate()
        poll = nil
    }

    private func mouseActivity() {
        guard !dragging else { return }
        if poll == nil {
            // Poll while the button is down; cheap, and stops on mouse-up.
            let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)   // keep firing during event tracking
            poll = t
        }
    }

    private func tick() {
        let buttonDown = NSEvent.pressedMouseButtons & 1 == 1
        if !dragging {
            guard buttonDown else { poll?.invalidate(); poll = nil; return }
            let change = dragPB.changeCount
            guard change != lastChange else { return }
            lastChange = change
            // Only check the *types* first: a sandboxed app may not be allowed to read the URLs
            // until they're dropped on it. The wheel reads them on drag-enter in that case.
            let types = dragPB.types ?? []
            let isFiles = types.contains(.fileURL) || types.contains(NSPasteboard.PasteboardType("NSFilenamesPboardType"))
            guard isFiles else { flowLog.info("drag started without files (types: \(types.count))"); return }
            let urls = (dragPB.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            dragging = true
            dragFiles = urls
            // Finder uses ⌥/⌘ during drags (copy/move): if one of those is already held, wait for it to be
            // released. Shift held from the start is fine.
            let held = NSEvent.modifierFlags.intersection([.shift, .command, .option, .control])
            flagsAtStart = held.intersection([.option, .command]).isEmpty ? [] : held
            flowLog.notice("file drag detected, \(describe(urls), privacy: .public), readable before drop: \(!urls.isEmpty)")
            return
        }

        if !buttonDown {
            // Drag finished (dropped somewhere else, or on the wheel which already handled it).
            lastChange = dragPB.changeCount
            let wasShown = shownKind != nil
            reset()
            flowLog.info("mouse released (wheel was \(wasShown ? "shown" : "not shown"))")
            if wasShown { onDragEnded?() }
            return
        }

        let flags = NSEvent.modifierFlags.intersection([.shift, .command, .option, .control])
        // Ignore modifiers that were already held when the drag began until they're released once
        // (Finder uses ⌥/⌘ during drags for copy/move).
        if !flagsAtStart.isEmpty {
            if flags.isEmpty { flagsAtStart = [] }
            return
        }
        guard let kind = Pref.wheel(for: flags) else { pending = nil; return }
        if kind == shownKind { return }
        if pending?.kind != kind { pending = (kind, Date()); return }
        // Wait a moment so ⇧ on its way to ⇧⌘ doesn't flash the wrong wheel.
        let settle = Double(UserDefaults.standard.integer(forKey: Pref.settleMs)) / 1000
        if let p = pending, Date().timeIntervalSince(p.since) >= settle {
            shownKind = kind
            pending = nil
            flowLog.notice("showing \(kind.rawValue, privacy: .public) wheel")
            onWheel?(kind, dragFiles, NSEvent.mouseLocation)
        }
    }
}
