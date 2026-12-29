import Carbon.HIToolbox
import AppKit

/// 使用 Carbon RegisterEventHotKey 注册全局快捷键（⌥⌘B 展开/收起收纳），无需辅助功能权限。
@MainActor
final class HotKeyService {
    static let shared = HotKeyService()

    var onTriggered: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var carbonHandler: CarbonHotKeyHandler?

    private init() {}

    var isRegistered: Bool { hotKeyRef != nil }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            register()
        } else {
            unregister()
        }
    }

    private func register() {
        guard hotKeyRef == nil else { return }
        let handler = CarbonHotKeyHandler { [weak self] in
            Task { @MainActor in
                self?.onTriggered?()
            }
        }
        carbonHandler = handler

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(handler).toOpaque()
        let installStatus = InstallEventHandler(GetApplicationEventTarget(), { (_, _, userData) -> OSStatus in
            guard let userData else { return OSStatus(eventNotHandledErr) }
            let target = Unmanaged<CarbonHotKeyHandler>.fromOpaque(userData).takeUnretainedValue()
            target.trigger()
            return noErr
        }, 1, &eventType, selfPtr, &eventHandler)
        guard installStatus == noErr else { return }

        let hotKeyID = EventHotKeyID(signature: OSType(0x504F4D48), id: 1) // 'POMH'
        let registerStatus = RegisterEventHotKey(UInt32(kVK_ANSI_B), UInt32(cmdKey | optionKey), hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        if registerStatus != noErr {
            unregister()
        }
    }

    /// 诊断用：同步派发一个 kEventHotKeyPressed 事件验证已安装的 Carbon 处理器与回调链路。
    func sendDiagnosticHotKeyEvent() -> OSStatus {
        let sel = OSType(kEventClassKeyboard)
        let kind = UInt32(kEventHotKeyPressed)
        var event: EventRef?
        guard CreateEvent(nil, sel, kind, 0, EventAttributes(kEventAttributeNone), &event) == noErr, let event else {
            return OSStatus(eventInternalErr)
        }
        var hotKeyID = EventHotKeyID(signature: OSType(0x504F4D48), id: 1)
        let setStatus = withUnsafePointer(to: &hotKeyID) { ptr in
            SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, ptr)
        }
        guard setStatus == noErr else { return setStatus }
        return SendEventToEventTarget(event, GetApplicationEventTarget())
    }

    private func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
        carbonHandler = nil
    }
}

private final class CarbonHotKeyHandler {
    let action: () -> Void
    init(action: @escaping () -> Void) { self.action = action }
    func trigger() { action() }
}
