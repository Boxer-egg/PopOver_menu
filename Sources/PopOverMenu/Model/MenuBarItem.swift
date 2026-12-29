import AppKit

/// 一个菜单栏收纳项（对应某个运行进程 extras 菜单栏中的一个状态项）。
/// macOS 27 起隐藏以 bundleIdentifier 为粒度，pin 也以 bundleIdentifier 为粒度。
struct MenuBarItem: Identifiable, @unchecked Sendable, Equatable {
    /// 稳定的跨重启标识：bundleID#itemIndex（不再使用每次重启都会变的 windowID）
    let id: String
    let bundleIdentifier: String?
    let pid: pid_t
    let itemIndex: Int
    let appName: String
    /// 状态项自身的标题/描述（如当前输入法名称、电量文字等），可能为空
    let itemLabel: String
    /// AX 坐标系下的位置与尺寸（原点在主屏左上角）
    let frame: CGRect
    /// 当前是否实际显示在屏幕菜单栏上（false 表示被 macOS 隐藏或停靠在屏幕外）
    let isOnMenuBar: Bool
    /// 当前是否被 macOS 自带溢出 `«` 收纳（未在最新一轮 AXExtrasMenuBar 中直接返回）
    var isInSystemOverflow: Bool = false
    let axElement: AXUIElement
    let icon: NSImage?

    static func == (lhs: MenuBarItem, rhs: MenuBarItem) -> Bool {
        lhs.id == rhs.id
    }

    /// 用于 pin / 显示的粒度键（macOS 27 原生隐藏按应用 bundle 生效）
    var pinKey: String {
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            return "bundle:\(bundleIdentifier)"
        }
        return "name:\(appName)"
    }

    /// 展示名称：有额外描述且不与 appName 重复时附上简短描述
    var displayName: String {
        let firstLine = itemLabel.components(separatedBy: .newlines).first ?? ""
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != appName,
              !trimmed.localizedCaseInsensitiveContains(appName),
              !appName.localizedCaseInsensitiveContains(trimmed),
              !trimmed.contains("_") else { return appName }
        let short = String(trimmed.prefix(8))
        return "\(appName) · \(short)"
    }

    static func makeID(bundleIdentifier: String?, pid: pid_t, index: Int) -> String {
        let key = (bundleIdentifier?.isEmpty == false) ? bundleIdentifier! : "pid_\(pid)"
        return "\(key)#\(index)"
    }
}

extension AXUIElement {
    /// 安全读取 AX 属性并转换为目标类型。
    func getAttribute<T>(_ attribute: String) -> T? {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(self, attribute as CFString, &value)
        return (result == .success) ? (value as? T) : nil
    }
}
