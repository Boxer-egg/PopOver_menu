@preconcurrency import AppKit

enum AccessibilityError: Error {
    case permissionDenied
}

@MainActor
class AccessibilityService {
    static let shared = AccessibilityService()

    private init() {}

    /// 检查并请求辅助功能权限
    func checkPermission(prompt: Bool = true) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// 获取系统菜单栏元素
    func getSystemMenuBar() -> AXUIElement? {
        let systemWideElement = AXUIElementCreateSystemWide()
        var menuBar: AnyObject?
        let result = AXUIElementCopyAttributeValue(
            systemWideElement, kAXMenuBarAttribute as CFString, &menuBar)

        if result == .success {
            return (menuBar as! AXUIElement)
        }
        return nil
    }
}
