import AppKit
import SwiftUI

/// Liquid Glass on macOS 26+, translucent materials on older systems, flat colours when the user
/// picks "Solid look" in Settings. Everything glass-related goes through here.
/// The Liquid Glass calls need the macOS 26 SDK (Swift 6.2 or later) to compile; older toolchains
/// build the material look instead, so the app still builds with older Command Line Tools.
enum GlassStyle {
    static var enabled: Bool {
        if UserDefaults.standard.bool(forKey: Pref.solidStyle) { return false }
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }
}

extension View {
    /// Glass in `shape`, optionally tinted (for highlighted items) and reacting to the pointer.
    @ViewBuilder
    func glassSurface<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false, solid: Bool) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !solid {
            self.glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else { materialSurface(shape, tint: tint, solid: solid) }
        #else
        materialSurface(shape, tint: tint, solid: solid)
        #endif
    }

    @ViewBuilder
    private func materialSurface<S: Shape>(_ shape: S, tint: Color?, solid: Bool) -> some View {
        if solid {
            self.background(shape.fill(tint ?? Color(nsColor: .windowBackgroundColor)))
                .overlay(shape.stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
        } else {
            self.background(shape.fill(.regularMaterial))
                .overlay(shape.fill(tint ?? Color.clear))
                .overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
    }

    /// Groups glass shapes so neighbouring pieces blend and morph together (macOS 26+).
    @ViewBuilder
    func glassGroup(spacing: CGFloat = 6, solid: Bool) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !solid { GlassEffectContainer(spacing: spacing) { self } } else { self }
        #else
        self
        #endif
    }

    /// Primary/secondary buttons in the glass style where available.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), GlassStyle.enabled {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else { self }
        #else
        self
        #endif
    }
}

/// A floating, borderless panel whose whole background is glass (HUD, shelf).
enum GlassPanel {
    static func make<V: View>(size: NSSize, cornerRadius: CGFloat = 20, root: V) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host(root, cornerRadius: cornerRadius)
        return panel
    }

    static func host<V: View>(_ root: V, cornerRadius: CGFloat) -> NSView {
        let hosting = NSHostingView(rootView: root)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        let backdrop: NSView
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), GlassStyle.enabled {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = hosting
            return glass
        }
        #endif
        if UserDefaults.standard.bool(forKey: Pref.solidStyle) {
            let v = NSView(); v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            backdrop = v
        } else {
            let v = NSVisualEffectView(); v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active
            backdrop = v
        }
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = cornerRadius
        backdrop.layer?.masksToBounds = true
        backdrop.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor), hosting.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: backdrop.topAnchor), hosting.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
        ])
        return backdrop
    }
}
