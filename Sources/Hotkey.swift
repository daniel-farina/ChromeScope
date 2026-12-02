import Carbon.HIToolbox

/// Global hotkey through Carbon's RegisterEventHotKey (needs no permission).
final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private static var callback: (() -> Void)?

    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) -> Bool {
        HotKey.callback = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.callback?() }
            return noErr
        }, 1, &spec, nil, &handler)
        guard status == noErr else { return false }
        let id = EventHotKeyID(signature: OSType(0x4353_4350), id: 1)   // 'CSCP'
        return RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr
    }
}
