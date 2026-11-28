import AppKit

// Note: build uses the Command Line Tools only, which ship no SwiftUI macro plugins,
// so views avoid macro-based wrappers like @State (ObservableObject models instead).
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
    app.run()
}
