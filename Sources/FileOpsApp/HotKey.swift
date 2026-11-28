import AppKit
import Carbon.HIToolbox

/// A system-wide hotkey through the Carbon Event Manager. Unlike key-event monitors, this needs no
/// Accessibility or Input Monitoring permission.
final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private static var instances: [UInt32: HotKey] = [:]
    private static var nextID: UInt32 = 1
    private let hotKeyID: UInt32

    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        self.action = action
        hotKeyID = HotKey.nextID
        HotKey.nextID += 1
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            HotKey.instances[hk.id]?.action()
            return noErr
        }, 1, &spec, nil, &handler)
        guard status == noErr else { return nil }
        let id = EventHotKeyID(signature: OSType(0x464F5053), id: hotKeyID) // 'FOPS'
        guard RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr else { return nil }
        HotKey.instances[hotKeyID] = self
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
        HotKey.instances[hotKeyID] = nil
    }

    static var controlOptionSpace: (UInt32, UInt32) { (UInt32(kVK_Space), UInt32(controlKey | optionKey)) }
}

enum FinderSelection {
    /// POSIX paths of the files selected in the frontmost Finder window (asks for Automation permission once).
    static func current() -> [URL] {
        let source = """
        tell application "Finder"
            set out to {}
            repeat with i in (get selection)
                set end of out to POSIX path of (i as alias)
            end repeat
            return out
        end tell
        """
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error) else { return [] }
        var urls: [URL] = []
        if result.numberOfItems == 0, let s = result.stringValue { return [URL(fileURLWithPath: s)] }
        for i in stride(from: 1, through: result.numberOfItems, by: 1) {
            if let s = result.atIndex(i)?.stringValue { urls.append(URL(fileURLWithPath: s)) }
        }
        return urls
    }
}
