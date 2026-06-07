import AppKit

struct MenuBarItem: Identifiable, @unchecked Sendable, Equatable {
    let id: String
    let appName: String
    let frame: CGRect
    let windowID: CGWindowID?
    let axElement: AXUIElement?
    let bundleIdentifier: String?
    let icon: NSImage?

    static func == (lhs: MenuBarItem, rhs: MenuBarItem) -> Bool {
        lhs.id == rhs.id
    }

    var pinKey: String {
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            return "bundle:\(bundleIdentifier)"
        }
        return "name:\(appName)"
    }
}

extension MenuBarItem {
    static func generateID(pid: pid_t, windowID: CGWindowID) -> String {
        "\(pid)_\(windowID)"
    }
}

extension AXUIElement {
    func getAttribute<T>(_ attribute: String) -> T? {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(self, attribute as CFString, &value)
        return (result == .success) ? (value as? T) : nil
    }
}
