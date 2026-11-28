import AppKit
import SwiftUI

/// A small always-on-top shelf that holds files so they can be dragged out again later.
@MainActor
final class FloatShelf: ObservableObject {
    static let shared = FloatShelf()
    @Published var files: [URL] = []
    private var panel: NSPanel?

    func add(_ urls: [URL]) {
        for u in urls where !files.contains(u) { files.append(u) }
        show()
    }

    func remove(_ url: URL) {
        files.removeAll { $0 == url }
        if files.isEmpty { panel?.orderOut(nil) }
    }

    func hide() { panel?.orderOut(nil) }

    func show() {
        if panel == nil {
            let p = GlassPanel.make(size: NSSize(width: 230, height: 280), cornerRadius: 24, root: ShelfView(shelf: self))
            p.isReleasedWhenClosed = false
            if let f = NSScreen.main?.visibleFrame { p.setFrameOrigin(NSPoint(x: f.maxX - 240, y: f.midY - 130)) }
            panel = p
        }
        panel?.orderFrontRegardless()
    }
}

struct ShelfView: View {
    @ObservedObject var shelf: FloatShelf
    var body: some View {
        VStack(spacing: 0) {
            if shelf.files.isEmpty {
                Text("Drop files here").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(shelf.files, id: \.self) { url in
                            HStack(spacing: 8) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 32, height: 32)
                                Text(url.lastPathComponent).font(.caption).lineLimit(2).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Button { shelf.remove(url) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                    .buttonStyle(.borderless)
                            }
                            .padding(6)
                            .glassSurface(RoundedRectangle(cornerRadius: 12), interactive: true, solid: UserDefaults.standard.bool(forKey: Pref.solidStyle))
                            .onDrag { NSItemProvider(object: url as NSURL) }
                        }
                    }
                    .padding(8)
                }
                HStack {
                    Text("\(shelf.files.count) item\(shelf.files.count == 1 ? "" : "s")").font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") { shelf.files.removeAll(); shelf.hide() }.font(.caption).glassButton()
                }
                .padding(.horizontal, 10).padding(.bottom, 8)
            }
        }
        .padding(.top, 40)
        .overlay(alignment: .topLeading) {
            HStack {
                Button { shelf.hide() } label: { Image(systemName: "xmark") }.glassButton()
                Text("Shelf").font(.headline)
            }.padding(10)
        }
        .frame(width: 230, height: 280)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in shelf.add([url]) } }
                }
            }
            return true
        }
    }
}
