import AppKit

struct MenuBarItem: Identifiable, @unchecked Sendable, Equatable {
    let id: UUID = UUID()
    let appName: String
    let axElement: AXUIElement
    let bundleIdentifier: String?
    let icon: NSImage?

    static func == (lhs: MenuBarItem, rhs: MenuBarItem) -> Bool {
        // 如果 PID 和 元素相同，则是同一个
        return lhs.axElement == rhs.axElement
    }
}

// 辅助扩展，用于更方便地读取 AXUIElement 属性
extension AXUIElement {
    func getAttribute<T>(_ attribute: String) -> T? {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(self, attribute as CFString, &value)
        return (result == .success) ? (value as? T) : nil
    }
}
