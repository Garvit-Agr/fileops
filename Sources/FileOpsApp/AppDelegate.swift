import AppKit
import SwiftUI
import FileOpsCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private let watcher = DragWatcher()
    private let wheel = WheelController()
    private var hotKey: HotKey?
    private var settingsWindow: NSWindow?
    private var updatesWindow: NSWindow?
    private let updates = UpdatesModel()
    private var defaultsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Pref.register()
        _ = FolderAccess.shared
        updateStatusItem()
        // A failed upgrade's log is kept only until the next start (unless this start is the updater
        // reopening FileOps to show that result).
        if !CommandLine.arguments.contains("--update-finished") { UpdatesModel.removeOldLog() }
        DispatchQueue.global(qos: .utility).async {
            let n = JobContext.sweepStaleTempFolders()
            if n > 0 { flowLog.notice("removed \(n) leftover job temp folder(s)") }
        }

        watcher.onWheel = { [weak self] kind, files, point in
            self?.wheel.show(kind, files: files, at: point)
        }
        watcher.onDragEnded = { [weak self] in
            // The button is up, but a drop on the wheel is delivered a moment later than our poll
            // notices the release. Only close the wheel if no drop arrived by then.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard let self, self.wheel.isShown, !self.wheel.dropInFlight else { return }
                flowLog.notice("drag ended away from the wheel; closing it")
                self.wheel.hide()
            }
        }
        wheel.onClosed = { [weak self] in self?.watcher.reset() }
        watcher.start()
        updateHotKey()

        NSApp.servicesProvider = self
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateStatusItem(); self?.updateHotKey() }
        }
        if CommandLine.arguments.contains("--settings") { showSettings() }
        DebugHooks.run(wheel: wheel)
        // --update-finished: the updater reopened FileOps after an upgrade; show how it went.
        if CommandLine.arguments.contains("--demo-updates") || CommandLine.arguments.contains("--update-finished") { showUpdates() }
        if let i = CommandLine.arguments.firstIndex(of: "--demo-upgrade"), i + 1 < CommandLine.arguments.count {
            showUpdates(); updates.begin(CommandLine.arguments[i + 1])
        }
    }

    /// Opening the app again (e.g. from Finder) shows Settings: the way back if the menu icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    /// Files opened with FileOps (Open With, or dropped on the app icon) get the wheel at the pointer.
    func application(_ application: NSApplication, open urls: [URL]) {
        showWheelForKeyboard(urls)
    }

    // MARK: Status item

    private func updateStatusItem() {
        let want = UserDefaults.standard.bool(forKey: Pref.showMenuIcon)
        if want, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "circle.hexagongrid", accessibilityDescription: "FileOps")
            let menu = NSMenu()
            menu.addItem(withTitle: "Convert or Edit Files…", action: #selector(chooseFiles), keyEquivalent: "o").target = self
            menu.addItem(withTitle: "Show Shelf", action: #selector(showShelf), keyEquivalent: "").target = self
            menu.addItem(.separator())
            let hint = NSMenuItem(title: "Drag a file, then tap ⇧ / ⌘ / ⇧⌘", action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
            menu.addItem(.separator())
            menu.addItem(withTitle: "Check for Updates…", action: #selector(showUpdates), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
            menu.addItem(withTitle: "Quit FileOps", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            statusItem = item
        } else if !want, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func updateHotKey() {
        let want = UserDefaults.standard.bool(forKey: Pref.hotKeyEnabled)
        if want, hotKey == nil {
            let (code, mods) = HotKey.controlOptionSpace
            hotKey = HotKey(keyCode: code, modifiers: mods) { [weak self] in
                Task { @MainActor in
                    let files = FinderSelection.current()
                    if files.isEmpty { NSSound.beep() } else { self?.showWheelForKeyboard(files) }
                }
            }
        } else if !want { hotKey = nil }
    }

    func showWheelForKeyboard(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        wheel.show(.convert, files: urls, at: NSEvent.mouseLocation, keyboard: true)
    }

    @objc func chooseFiles() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Choose"
        guard panel.runModal() == .OK else { return }
        showWheelForKeyboard(panel.urls)
    }

    @objc func showShelf() { FloatShelf.shared.show() }

    @objc func showUpdates() {
        if updatesWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Check for Updates"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: UpdatesView(model: updates))
            updates.close = { [weak w] in w?.close() }
            w.delegate = self
            w.center()
            updatesWindow = w
        }
        updates.open()
        NSApp.activate(ignoringOtherApps: true)
        updatesWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === updatesWindow { updates.windowClosed() }
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 470),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "FileOps Settings"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView())
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Services menu (Finder → right-click → Services → "Open in FileOps Wheel")

    @objc func openInWheel(_ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        showWheelForKeyboard(urls)
    }
}
