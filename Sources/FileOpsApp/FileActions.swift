import AppKit

enum FileAction: String, CaseIterable {
    case airdrop, float, copy, move, copyPath, terminal
    var title: String {
        switch self {
        case .airdrop: return "AirDrop"
        case .float: return "Float"
        case .copy: return "Copy"
        case .move: return "Move to…"
        case .copyPath: return "Copy Path"
        case .terminal: return "Terminal"
        }
    }
    var symbol: String {
        switch self {
        case .airdrop: return "airplayaudio"
        case .float: return "tray.and.arrow.down"
        case .copy: return "doc.on.doc"
        case .move: return "folder"
        case .copyPath: return "link"
        case .terminal: return "terminal"
        }
    }
}

@MainActor
enum FileActions {
    static func perform(_ action: FileAction, _ urls: [URL]) {
        switch action {
        case .airdrop:
            guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
                Feedback.error(); return
            }
            service.perform(withItems: urls)
        case .float:
            FloatShelf.shared.add(urls)
        case .copy:
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects(urls as [NSURL])
            Feedback.done()
        case .copyPath:
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
            Feedback.done()
        case .move:
            move(urls)
        case .terminal:
            let folder: URL = {
                guard let u = urls.first else { return FileManager.default.homeDirectoryForCurrentUser }
                return u.hasDirectoryPath ? u : u.deletingLastPathComponent()
            }()
            let appURL = URL(fileURLWithPath: UserDefaults.standard.string(forKey: Pref.terminalApp) ?? "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([folder], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if error != nil { Task { @MainActor in Feedback.error() } }
            }
        }
    }

    private static func move(_ urls: [URL]) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Move Here"
        panel.message = "Move \(urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) items") to…"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        var moved: [URL] = []
        var failed: [String] = []
        for src in urls {
            let target = dest.appendingPathComponent(src.lastPathComponent)
            do {
                try FileManager.default.moveItem(at: src, to: target)
                moved.append(target)
            } catch {
                // Moving out needs write access to the source folder too.
                if FolderAccess.shared.ensureWritable(src.deletingLastPathComponent()),
                   (try? FileManager.default.moveItem(at: src, to: target)) != nil {
                    moved.append(target)
                } else { failed.append(src.lastPathComponent) }
            }
        }
        if !moved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(moved) }
        if !failed.isEmpty {
            Feedback.error()
            let a = NSAlert()
            a.messageText = "Couldn't move \(failed.joined(separator: ", "))"
            a.runModal()
        }
    }
}
