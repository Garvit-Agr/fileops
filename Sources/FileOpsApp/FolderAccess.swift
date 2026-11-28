import AppKit

/// Security-scoped bookmarks for folders the user has allowed FileOps to write into.
/// The sandbox lets us read a dropped file, but saving a new file beside it needs folder access.
@MainActor
final class FolderAccess: ObservableObject {
    static let shared = FolderAccess()
    private let key = "access.bookmarks"
    @Published private(set) var folders: [URL] = []

    private init() {
        let datas = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        var fresh: [Data] = []
        for data in datas {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            if url.startAccessingSecurityScopedResource() {
                folders.append(url)
                if stale, let d = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
                    fresh.append(d)
                } else { fresh.append(data) }
            }
        }
        UserDefaults.standard.set(fresh, forKey: key)
    }

    func covers(_ dir: URL) -> Bool {
        let p = dir.standardizedFileURL.path
        return folders.contains { p == $0.path || p.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/") }
    }

    /// True if we can create files in `dir`, asking the user once if needed.
    func ensureWritable(_ dir: URL) -> Bool {
        if covers(dir) || canWrite(dir) { return true }
        return requestAccess(to: dir)
    }

    private func canWrite(_ dir: URL) -> Bool {
        // The sandbox answers access(2) checks, so this reflects real permission.
        FileManager.default.isWritableFile(atPath: dir.path)
    }

    @discardableResult
    func requestAccess(to dir: URL) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = dir
        panel.prompt = "Allow"
        panel.message = "FileOps saves results next to the original. Allow it to write in “\(dir.lastPathComponent)”, or pick a parent folder (e.g. your home folder) to cover all its subfolders."
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        add(url)
        return covers(dir) || canWrite(dir)
    }

    func add(_ url: URL) {
        guard let data = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) else { return }
        _ = url.startAccessingSecurityScopedResource()
        var datas = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        datas.append(data)
        UserDefaults.standard.set(datas, forKey: key)
        folders.append(url)
    }

    func remove(_ url: URL) {
        guard let i = folders.firstIndex(of: url) else { return }
        url.stopAccessingSecurityScopedResource()
        folders.remove(at: i)
        var datas = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        if i < datas.count { datas.remove(at: i) }
        UserDefaults.standard.set(datas, forKey: key)
    }
}
