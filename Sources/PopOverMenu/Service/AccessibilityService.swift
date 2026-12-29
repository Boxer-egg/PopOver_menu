@preconcurrency import AppKit
@preconcurrency import ApplicationServices

/// 跨并发域传递 AX 元素引用的轻量包装（AXUIElement 为 CoreFoundation 引用，AX IPC 线程安全）。
final class SendableAXElement: @unchecked Sendable {
    let ref: AXUIElement
    init(_ ref: AXUIElement) { self.ref = ref }
}

enum AccessibilityError: LocalizedError, Equatable {
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "需要辅助功能权限才能读取和收纳菜单栏图标。请在系统设置 › 隐私与安全性 › 辅助功能中启用 PopOverMenu。"
        }
    }
}

/// 辅助功能权限检查与底层 AX 读取工具（AX IPC 可在后台线程执行，但每次设置超时避免卡死）。
enum AXSupport {
    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let array = value as? [AXUIElement] else { return [] }
        return array
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        guard let obj = value, CFGetTypeID(obj) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(obj, to: AXUIElement.self)
    }

    static func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        guard let obj = value, CFGetTypeID(obj) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(obj, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgPoint else { return nil }
        var p = CGPoint.zero
        guard AXValueGetValue(axValue, .cgPoint, &p), p.x.isFinite, p.y.isFinite else { return nil }
        return p
    }

    static func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        guard let obj = value, CFGetTypeID(obj) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(obj, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgSize else { return nil }
        var s = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &s), s.width.isFinite, s.height.isFinite else { return nil }
        return s
    }

    static func frame(_ element: AXUIElement) -> CGRect {
        let p = point(element, kAXPositionAttribute) ?? .zero
        let s = size(element, kAXSizeAttribute) ?? .zero
        return CGRect(origin: p, size: s)
    }

    static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    static func pid(_ element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
    }

    static func extrasMenuBar(pid: pid_t, timeout: Float = 0.25) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        guard let bar = element(app, kAXExtrasMenuBarAttribute) else { return nil }
        return bar
    }

    static func press(_ element: AXUIElement) -> AXError {
        AXUIElementPerformAction(element, kAXPressAction as CFString)
    }

    static func submenu(_ element: AXUIElement) -> AXUIElement? {
        elements(element, kAXChildrenAttribute).first {
            string($0, kAXRoleAttribute) == kAXMenuRole
        }
    }

    static func isMenuOpen(_ menu: AXUIElement) -> Bool {
        (size(menu, kAXSizeAttribute)?.width ?? 0) > 0
    }

    /// 关闭其他进程菜单：AXCancel 常被忽略，向其事件队列投递 Esc 最可靠。
    static func closeMenu(_ menu: AXUIElement, of owner: AXUIElement) {
        guard isMenuOpen(menu) else { return }
        let pid = pid(owner)
        for down in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.postToPid(pid)
        }
        for _ in 0..<15 where isMenuOpen(menu) {
            usleep(10_000)
        }
    }
}

@MainActor
final class AccessibilityService {
    static let shared = AccessibilityService()

    private init() {}

    /// 实际向系统发送一次轻量 AX 请求探测权限。
    /// macOS 27.3 起苹果拆分「无障碍」（仅读屏器等辅助器具）与「系统与App保护覆盖」，
    /// 官方头文件明确说明 AXIsProcessTrusted 返回值仅为参考，真实权限以 AX 调用是否报 apiDisabled 为准。
    nonisolated static func probeActualAXAccess() -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.3)
        var el: AXUIElement?
        // 对菜单栏右上角做点命中测试：无权限时稳定返回 kAXErrorAPIDisabled(-25211)
        let err = AXUIElementCopyElementAtPosition(systemWide, 1500, 15, &el)
        return err == .success
    }

    nonisolated private static func hiservicesDlsym(_ name: String) -> UnsafeMutableRawPointer? {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices", RTLD_NOW) else { return nil }
        return dlsym(handle, name)
    }

    /// macOS 27.3+ 新增的“控制所有 App”白名单检查。
    private static func checkAllApplicationsPermission() -> Bool {
        checkAllApplicationsPermissionNonisolated()
    }

    func checkPermission(prompt: Bool = true) -> Bool {
        // 1. 旧 API（27.3 上对部分授权模式不可靠）
        let legacyOptions = ["AXTrustedCheckOptionPrompt": prompt]
        let legacy = AXIsProcessTrustedWithOptions(legacyOptions as CFDictionary)
        if legacy { return true }
        // 2. macOS 27.3 新“控制所有 App”查询键
        if Self.checkAllApplicationsPermission() { return true }
        // 3. 真实 AX IPC 探测（最可靠的地面真值）
        let probed = Self.probeActualAXAccess()
        if prompt && !probed {
            // 若用户已授权但需提示，不反复弹旧对话框；仅在完全无权限时触发一次系统提示
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        return probed
    }

    /// 触发 macOS 27.3 官方“控制所有应用”授权提示（prompt=true + TargetBundleIdentifier="*"）。
    func requestGlobalAccessPrompt() {
        let key = "AXTrustedCheckOptionTargetBundleIdentifier"
        var value: AnyObject = NSString(string: "*")
        if let valSym = Self.hiservicesDlsym("kAXTrustedCheckTargetAllApplications") {
            value = valSym.assumingMemoryBound(to: Unmanaged<CFString>.self).pointee.takeUnretainedValue() as AnyObject
        }
        let options: [String: Any] = ["AXTrustedCheckOptionPrompt": true, key: value]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// 诊断详情：展示三种判定各自的结果，便于排障。
    nonisolated static func permissionDiagnostics() -> String {
        let legacy = AXIsProcessTrusted()
        let allApps = checkAllApplicationsPermissionNonisolated()
        let probe = probeActualAXAccess()
        return "legacyAXIsProcessTrusted=\(legacy) checkTargetAllApplications=\(allApps) actualAXProbe=\(probe)"
    }

    nonisolated private static func checkAllApplicationsPermissionNonisolated() -> Bool {
        guard let keySym = hiservicesDlsym("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let valSym = hiservicesDlsym("kAXTrustedCheckTargetAllApplications") else { return false }
        let key = keySym.assumingMemoryBound(to: Unmanaged<CFString>.self).pointee.takeUnretainedValue() as String
        let value = valSym.assumingMemoryBound(to: Unmanaged<CFString>.self).pointee.takeUnretainedValue()
        let options: [String: Any] = ["AXTrustedCheckOptionPrompt": false, key: value]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    func openSystemSettingsAccessibility() {
        // macOS 27 拆分「无障碍」（仅辅助器具）与「系统与App保护覆盖」（普通工具应用），优先跳后者
        var candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AccessibilityApps",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
        ]
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 {
            candidates = ["x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]
        }
        if let url = URL(string: candidates[0]) {
            NSWorkspace.shared.open(url)
        }
    }
}
