import AppKit
import SwiftUI
import ServiceManagement

/// Modifier combinations that can open a wheel.
enum ModifierCombo: String, CaseIterable, Identifiable {
    case shift, command, option, control, shiftCommand, shiftOption, optionCommand, controlOption, off
    var id: String { rawValue }

    var flags: NSEvent.ModifierFlags {
        switch self {
        case .shift: return [.shift]
        case .command: return [.command]
        case .option: return [.option]
        case .control: return [.control]
        case .shiftCommand: return [.shift, .command]
        case .shiftOption: return [.shift, .option]
        case .optionCommand: return [.option, .command]
        case .controlOption: return [.control, .option]
        case .off: return []
        }
    }
    var label: String {
        switch self {
        case .shift: return "⇧ Shift"
        case .command: return "⌘ Command"
        case .option: return "⌥ Option"
        case .control: return "⌃ Control"
        case .shiftCommand: return "⇧⌘ Shift+Command"
        case .shiftOption: return "⇧⌥ Shift+Option"
        case .optionCommand: return "⌥⌘ Option+Command"
        case .controlOption: return "⌃⌥ Control+Option"
        case .off: return "Off"
        }
    }
}

enum WheelKind: String, CaseIterable {
    case convert, tools, actions
    var title: String {
        switch self {
        case .convert: return "Convert"
        case .tools: return "Tools"
        case .actions: return "Actions"
        }
    }
}

/// Thin typed wrapper over UserDefaults. Views use @AppStorage with the same keys.
enum Pref {
    static let convertKeys = "wheel.convert"
    static let toolKeys = "wheel.tools"
    static let actionKeys = "wheel.actions"
    static let settleMs = "wheel.settleMs"
    static let hotKeyEnabled = "hotkey.enabled"
    static let jpegQuality = "img.jpegQuality"
    static let pdfDPI = "pdf.dpi"
    static let revealOutputs = "jobs.reveal"
    static let sounds = "fx.sounds"
    static let showMenuIcon = "ui.menuIcon"
    static let solidStyle = "ui.solid"
    static let terminalApp = "actions.terminalApp"

    static func register() {
        UserDefaults.standard.register(defaults: [
            convertKeys: ModifierCombo.shift.rawValue,
            toolKeys: ModifierCombo.command.rawValue,
            actionKeys: ModifierCombo.shiftCommand.rawValue,
            settleMs: 120,
            hotKeyEnabled: true,
            jpegQuality: 85,
            pdfDPI: 300,
            revealOutputs: true,
            sounds: true,
            showMenuIcon: true,
            solidStyle: false,
            terminalApp: "/System/Applications/Utilities/Terminal.app",
        ])
    }

    static var d: UserDefaults { .standard }
    static func combo(_ kind: WheelKind) -> ModifierCombo {
        let key: String = kind == .convert ? convertKeys : kind == .tools ? toolKeys : actionKeys
        return ModifierCombo(rawValue: d.string(forKey: key) ?? "") ?? .off
    }
    /// Which wheel (if any) the currently held modifiers select. Exact match, so ⇧ and ⇧⌘ don't collide.
    static func wheel(for flags: NSEvent.ModifierFlags) -> WheelKind? {
        let f = flags.intersection([.shift, .command, .option, .control])
        guard !f.isEmpty else { return nil }
        return WheelKind.allCases.first { combo($0) != .off && combo($0).flags == f }
    }
}

struct SettingsView: View {
    @AppStorage(Pref.convertKeys) var convertKeys = ModifierCombo.shift.rawValue
    @AppStorage(Pref.toolKeys) var toolKeys = ModifierCombo.command.rawValue
    @AppStorage(Pref.actionKeys) var actionKeys = ModifierCombo.shiftCommand.rawValue
    @AppStorage(Pref.hotKeyEnabled) var hotKey = true
    @AppStorage(Pref.jpegQuality) var jpegQuality = 85.0
    @AppStorage(Pref.pdfDPI) var pdfDPI = 300.0
    @AppStorage(Pref.revealOutputs) var reveal = true
    @AppStorage(Pref.sounds) var sounds = true
    @AppStorage(Pref.showMenuIcon) var menuIcon = true
    @AppStorage(Pref.solidStyle) var solid = false
    @AppStorage(Pref.terminalApp) var terminalApp = "/System/Applications/Utilities/Terminal.app"
    @ObservedObject var access = FolderAccess.shared
    @ObservedObject var login = LoginItem.shared

    var body: some View {
        TabView {
            Form {
                Section("While dragging a file, tap…") {
                    comboPicker("Convert wheel", $convertKeys)
                    comboPicker("Tools wheel", $toolKeys)
                    comboPicker("Actions wheel", $actionKeys)
                }
                Section("Keyboard") {
                    Toggle("⌃⌥Space opens the wheel for the Finder selection", isOn: $hotKey)
                    Text("Arrows choose, Tab switches wheel, Return applies, Esc cancels.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Feedback") {
                    Toggle("Sounds", isOn: $sounds)
                    Toggle("Reveal results in Finder", isOn: $reveal)
                }
                Section("App") {
                    Toggle("Show menu bar icon (reopen the app to get back here)", isOn: $menuIcon)
                    Toggle("Solid look instead of translucent", isOn: $solid)
                    Toggle("Open at login", isOn: $login.enabled)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Section("Images") {
                    LabeledContent("JPEG/HEIC/WebP quality") {
                        Slider(value: $jpegQuality, in: 30...100, step: 1) { Text("\(Int(jpegQuality))") }
                    }
                }
                Section("PDF") {
                    Picker("Page images resolution", selection: $pdfDPI) {
                        ForEach([72.0, 150, 300, 600], id: \.self) { Text("\(Int($0)) DPI").tag($0) }
                    }
                }
                Section("Actions") {
                    TextField("Terminal app", text: $terminalApp)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Output", systemImage: "slider.horizontal.3") }

            Form {
                Section {
                    Text("FileOps is sandboxed and has no network access. To save results next to your files it needs your permission for each folder (a parent folder covers everything inside).")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section("Allowed folders") {
                    if access.folders.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                    ForEach(access.folders, id: \.self) { url in
                        HStack {
                            Image(systemName: "folder")
                            Text(url.path).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button(role: .destructive) { access.remove(url) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                    Button("Add Folder…") { access.requestAccess(to: FileManager.default.homeDirectoryForCurrentUser) }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Folders", systemImage: "folder.badge.gearshape") }

            AboutView()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 520, height: 470)
    }

    func comboPicker(_ title: String, _ value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            ForEach(ModifierCombo.allCases) { Text($0.label).tag($0.rawValue) }
        }
    }
}

struct AboutView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("FileOps").font(.title2.bold())
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                .foregroundStyle(.secondary)
            Text("Private, offline file conversion. Nothing leaves this Mac: the app has no network entitlement and the sandbox blocks all connections.")
                .multilineTextAlignment(.center).font(.callout).padding(.horizontal, 30)
            Button("Third-party licences…") {
                if let url = Bundle.main.url(forResource: "Licenses", withExtension: nil) { NSWorkspace.shared.open(url) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
final class LoginItem: ObservableObject {
    static let shared = LoginItem()
    @Published var enabled: Bool = SMAppService.mainApp.status == .enabled {
        didSet {
            guard enabled != (SMAppService.mainApp.status == .enabled) else { return }
            do { if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { DispatchQueue.main.async { self.enabled = SMAppService.mainApp.status == .enabled } }
        }
    }
}
