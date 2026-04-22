import AppKit

@MainActor
class MenuBarManager {
    static let shared = MenuBarManager()

    // 缓存列表，确保 Popover 能够立即弹出
    private(set) var cachedItems: [MenuBarItem] = []
    private var isScanning = false

    private init() {
        // 启动时开启周期性扫描
        Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
            Task {
                await self.refreshCache()
            }
        }
    }

    /// 强制刷新缓存
    func refreshCache() async {
        if isScanning { return }
        isScanning = true

        // 1. 获取当前所有运行的应用 (这是主线程操作)
        let runningApps = NSWorkspace.shared.runningApplications

        // 2. 在后台执行繁重的扫描任务
        let newItems = await Task.detached {
            return self.performFullScan(runningApps: runningApps)
        }.value

        self.cachedItems = newItems
        isScanning = false
    }

    /// 执行完整的深度扫描
    nonisolated private func performFullScan(runningApps: [NSRunningApplication]) -> [MenuBarItem] {
        var items: [MenuBarItem] = []

        for app in runningApps {
            if app.processIdentifier == NSRunningApplication.current.processIdentifier { continue }

            let appElement = AXUIElementCreateApplication(app.processIdentifier)

            // 策略 1: AXExtrasMenuBar
            var extrasMenuBar: AnyObject?
            if AXUIElementCopyAttributeValue(
                appElement, "AXExtrasMenuBar" as CFString, &extrasMenuBar) == .success
            {
                if let children = getChildren(of: extrasMenuBar as! AXUIElement) {
                    for child in children {
                        if let item = processElement(child, from: app) { items.append(item) }
                    }
                }
            }

            // 策略 2: 顶层子项
            if let children = getChildren(of: appElement) {
                for child in children {
                    let role: String = child.getAttribute(kAXRoleAttribute) ?? ""
                    if role == "AXMenuBarItem" || role == "AXStatusItem" {
                        if let item = processElement(child, from: app) { items.append(item) }
                    }
                }
            }
        }

        // 策略 3: 系统进程
        let systemApps = ["com.apple.systemuiserver", "com.apple.controlcenter"]
        for bundleId in systemApps {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            for app in apps {
                let appElement = AXUIElementCreateApplication(app.processIdentifier)
                var menuBar: AnyObject?
                if AXUIElementCopyAttributeValue(
                    appElement, kAXMenuBarAttribute as CFString, &menuBar) == .success
                {
                    if let children = getChildren(of: menuBar as! AXUIElement) {
                        for child in children {
                            if let item = processElement(child, from: app) { items.append(item) }
                        }
                    }
                }
            }
        }

        // 去重
        var uniqueItems: [MenuBarItem] = []
        for item in items {
            if !uniqueItems.contains(where: { $0.axElement == item.axElement }) {
                uniqueItems.append(item)
            }
        }
        return uniqueItems
    }

    nonisolated private func getChildren(of element: AXUIElement) -> [AXUIElement]? {
        var children: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
            == .success
        {
            return children as? [AXUIElement]
        }
        return nil
    }

    nonisolated private func processElement(_ element: AXUIElement, from app: NSRunningApplication)
        -> MenuBarItem?
    {
        let role: String = element.getAttribute(kAXRoleAttribute) ?? ""
        guard role == "AXMenuBarItem" || role == "AXStatusItem" else { return nil }

        var iconImage: NSImage?
        var positionValue: AnyObject?
        var sizeValue: AnyObject?

        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue)
            == .success,
            AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue)
                == .success
        {

            var point = CGPoint.zero
            var size = CGSize.zero

            if AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
                AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
            {
                let rect = CGRect(origin: point, size: size)
                if size.width > 5 && size.width < 100 {
                    iconImage = captureIcon(at: rect)
                    return MenuBarItem(
                        appName: app.localizedName ?? "未知", axElement: element,
                        bundleIdentifier: app.bundleIdentifier, icon: iconImage)
                }
            }
        }
        return nil
    }

    func performClick(on item: MenuBarItem) {
        print("尝试点击: \(item.appName)")
        // 1. 尝试辅助功能 Press 动作
        let result = AXUIElementPerformAction(item.axElement, kAXPressAction as CFString)

        if result != .success {
            // 2. 备选方案：获取坐标并发送真实点击事件
            var positionValue: AnyObject?
            var sizeValue: AnyObject?
            if AXUIElementCopyAttributeValue(
                item.axElement, kAXPositionAttribute as CFString, &positionValue) == .success,
                AXUIElementCopyAttributeValue(
                    item.axElement, kAXSizeAttribute as CFString, &sizeValue) == .success
            {

                var point = CGPoint.zero
                var size = CGSize.zero
                if AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
                    AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
                {

                    let center = CGPoint(x: point.x + size.width / 2, y: point.y + size.height / 2)
                    simulateMouseClick(at: center)
                }
            }
        }
    }

    private func simulateMouseClick(at point: CGPoint) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let clickDown = CGEvent(
            mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point,
            mouseButton: .left)
        let clickUp = CGEvent(
            mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point,
            mouseButton: .left)

        clickDown?.post(tap: .cgSessionEventTap)
        clickUp?.post(tap: .cgSessionEventTap)
    }

    nonisolated private func captureIcon(at rect: CGRect) -> NSImage? {
        // 使用 bestResolution 配合正确的图像处理，恢复彩色
        guard
            let cgImage = CGWindowListCreateImage(
                rect, .optionOnScreenOnly, kCGNullWindowID, .bestResolution)
        else {
            return nil
        }
        let image = NSImage(cgImage: cgImage, size: rect.size)
        image.isTemplate = false
        return image
    }

}
