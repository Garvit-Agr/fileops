// FileOps' update-check XPC service: the ONLY part of FileOps allowed on the network.
// It runs in its own sandbox with network.client and no file access, only when you click
// "Check for Updates…". It reads the release pages listed in its bundled copy of
// vendor-packages.txt (the caller can't make it fetch anything else) and returns the newest
// version on each. Nothing about you, your Mac or your files is sent.
import Foundation

@objc(FileOpsUpdateChecking) protocol UpdateChecking {
    func checkLatest(reply: @escaping (Data) -> Void)
}

struct Package { let name, current, index, pattern: String }
struct Found: Codable { let name, current, latest: String }

func readManifest() -> [Package] {
    guard let url = Bundle.main.url(forResource: "vendor-packages", withExtension: "txt"),
          let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap { line in
        let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 5, !f[0].hasPrefix("#"), f[3].hasPrefix("https://") else { return nil }
        return Package(name: f[0], current: f[1], index: f[3], pattern: f[4])
    }
}

func versionLess(_ a: String, _ b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) {
        let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
        if p != q { return p < q }
    }
    return false
}

/// Newest stable version on a release page. `pattern` marks the version with @V@; only plain
/// dotted numbers match, so release candidates and betas are skipped.
func newest(in page: String, pattern: String) -> String? {
    let parts = pattern.components(separatedBy: "@V@")
    guard parts.count == 2, let re = try? NSRegularExpression(pattern: parts[0] + "([0-9]+(?:\\.[0-9]+)+)" + parts[1]) else { return nil }
    let ns = page as NSString
    return re.matches(in: page, range: NSRange(location: 0, length: ns.length))
        .map { ns.substring(with: $0.range(at: 1)) }
        .max(by: versionLess)
}

final class Service: NSObject, UpdateChecking {
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral          // no cookies, cache or credentials kept
        c.httpCookieStorage = nil; c.urlCache = nil; c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = 20
        c.httpAdditionalHeaders = ["User-Agent": "fileops-update-check"]
        return URLSession(configuration: c)
    }()

    func checkLatest(reply: @escaping (Data) -> Void) {
        let packages = readManifest()
        var latest = [String: String]()
        let lock = NSLock(), group = DispatchGroup()
        for p in packages {
            guard let url = URL(string: p.index) else { continue }
            group.enter()
            session.dataTask(with: url) { data, response, _ in
                defer { group.leave() }
                guard let data, (response as? HTTPURLResponse)?.statusCode == 200,
                      let page = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
                      let v = newest(in: page, pattern: p.pattern) else { return }
                lock.lock(); latest[p.name] = v; lock.unlock()
            }.resume()
        }
        group.notify(queue: .global()) {
            let found = packages.map { Found(name: $0.name, current: $0.current, latest: latest[$0.name] ?? "") }
            reply((try? JSONEncoder().encode(found)) ?? Data("[]".utf8))
        }
    }
}

final class Delegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        c.exportedInterface = NSXPCInterface(with: UpdateChecking.self)
        c.exportedObject = Service()
        c.resume()
        return true
    }
}

let delegate = Delegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()   // never returns
