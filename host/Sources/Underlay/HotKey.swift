// Ctrl-Option-Cmd chords as system-wide hot keys, so the ways back to Linux
// work from any app whether or not the key tap does: the tap needs the
// Accessibility permission and macOS can switch it off; a registered hot
// key needs neither. Where the tap is running it sees the chord first and
// this never fires.
import AppKit
import Carbon.HIToolbox

final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let id: EventHotKeyID
    private let act: () -> Void

    /// Ctrl-Option-Cmd with `key`, a virtual key code; `act` runs on the
    /// main thread at each press.
    init?(key: Int, act: @escaping () -> Void) {
        id = EventHotKeyID(signature: OSType(0x554E_4459), id: UInt32(key))
        self.act = act
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        // Every hot key's handler hears every press: each takes its own.
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, me in
            let hotKey = Unmanaged<HotKey>.fromOpaque(me!).takeUnretainedValue()
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard pressed.id == hotKey.id.id else { return OSStatus(eventNotHandledErr) }
            hotKey.act()
            return noErr
        }, 1, &spec, me, &handler)
        let registered = RegisterEventHotKey(UInt32(key), UInt32(cmdKey | optionKey | controlKey), id,
                                             GetApplicationEventTarget(), 0, &ref)
        guard installed == noErr, registered == noErr else {
            NSLog("Underlay: no hot key for key %d (%d, %d)", key, installed, registered)
            return nil
        }
    }
}
