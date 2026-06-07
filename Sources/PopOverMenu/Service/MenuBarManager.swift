import AppKit
import CoreGraphics

struct WindowScanInfo {
    let windowID: CGWindowID
    let frame: CGRect
    let ownerPID: pid_t
    let ownerName: String?
    let title: String?
}

@MainActor
class MenuBarManager {
    static let shared = MenuBarManager()

    private(set) var cachedItems: [MenuBarItem] = []
    private var isScanning = false

    private init() {
        Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { _ in
            Task {
                await self.refreshCache()
            }
        }
    }

    var rightmostPinnedItem: MenuBarItem? {
        cachedItems
            .filter { PinStore.shared.isPinned($0) }
            .max { $0.frame.maxX < $1.frame.maxX }
    }

    func isPinned(_ item: MenuBarItem) -> Bool {
        PinStore.shared.isPinned(item)
    }

    func refreshCache() async {
        if isScanning { return }
        isScanning = true
        defer { isScanning = false }

        let windowInfos = await Task.detached {
            return self.scanWindowInfos()
        }.value

        var items: [MenuBarItem] = []
        let screenHeight = NSScreen.main?.frame.height ?? 900
        for info in windowInfos {
            let app = NSRunningApplication(processIdentifier: info.ownerPID)
            let rawAppName = app?.localizedName ?? info.ownerName ?? "未知"

            let appName: String
            if let bundleName = app?.localizedName, !bundleName.isEmpty {
                appName = bundleName
            } else if let t = info.title, !t.isEmpty {
                appName = t
            } else {
                appName = rawAppName
            }

            let icon = app?.icon
            let id = MenuBarItem.generateID(pid: info.ownerPID, windowID: info.windowID)

            let systemWide = AXUIElementCreateSystemWide()
            var axElement: AXUIElement?
            let axResult = AXUIElementCopyElementAtPosition(systemWide, Float(info.frame.midX), Float(info.frame.midY), &axElement)
            if axResult != .success {
                AXUIElementCopyElementAtPosition(systemWide, Float(info.frame.midX), Float(screenHeight - info.frame.midY), &axElement)
            }

            let item = MenuBarItem(
                id: id,
                appName: appName,
                frame: info.frame,
                windowID: info.windowID,
                axElement: axElement,
                bundleIdentifier: app?.bundleIdentifier,
                icon: icon
            )
            items.append(item)
        }

        var seenIDs = Set<String>()
        var uniqueItems: [MenuBarItem] = []
        for item in items {
            if !seenIDs.contains(item.id) {
                seenIDs.insert(item.id)
                uniqueItems.append(item)
            }
        }

        let sortedItems = uniqueItems.sorted { $0.frame.minX < $1.frame.minX }
        self.cachedItems = sortedItems
    }

    nonisolated private func scanWindowInfos() -> [WindowScanInfo] {
        guard let windowList = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [CFDictionary] else {
            return []
        }

        var infos: [WindowScanInfo] = []
        let currentPID = NSRunningApplication.current.processIdentifier

        for windowDict in windowList {
            guard let info = windowDict as? [CFString: AnyObject] else { continue }

            guard let windowID = info[kCGWindowNumber] as? CGWindowID,
                  let boundsDict = info[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict),
                  let layer = info[kCGWindowLayer] as? Int,
                  let ownerPID = info[kCGWindowOwnerPID] as? pid_t else {
                continue
            }

            guard layer == kCGStatusWindowLevel else { continue }
            if ownerPID == currentPID { continue }
            guard frame.width > 1 && frame.width < 600,
                  frame.height > 1 && frame.height < 200 else { continue }

            let title = info[kCGWindowName] as? String
            let ownerName = info[kCGWindowOwnerName] as? String

            infos.append(WindowScanInfo(
                windowID: windowID,
                frame: frame,
                ownerPID: ownerPID,
                ownerName: ownerName,
                title: title
            ))
        }

        return infos.sorted { $0.frame.minX < $1.frame.minX }
    }

    func performClick(on item: MenuBarItem) async {
        // 1. 直接扫描获取最新坐标
        let windowInfos = await Task.detached {
            return self.scanWindowInfos()
        }.value

        // 2. 匹配目标
        var bestMatch: WindowScanInfo?
        var bestScore = 0

        for info in windowInfos {
            let app = NSRunningApplication(processIdentifier: info.ownerPID)
            let rawAppName = app?.localizedName ?? info.ownerName ?? "未知"
            let appName = (info.title?.isEmpty == false) ? info.title! : rawAppName

            var score = 0
            if info.windowID == item.windowID { score += 100 }
            if appName == item.appName { score += 50 }
            if app?.bundleIdentifier == item.bundleIdentifier { score += 30 }

            let dx = info.frame.midX - item.frame.midX
            let dy = info.frame.midY - item.frame.midY
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance < 5 { score += 40 }
            else if distance < 30 { score += 25 }
            else if distance < 100 { score += 10 }

            if score > bestScore {
                bestScore = score
                bestMatch = info
            }
        }

        guard let match = bestMatch else { return }

        // 3. 先尝试 Accessibility API 直接触发（不展开菜单栏）
        let screenHeight = NSScreen.main?.frame.height ?? 900
        let cocoaCenter = CGPoint(x: match.frame.midX, y: screenHeight - match.frame.midY)

        if tryAXPressAt(x: match.frame.midX, y: match.frame.midY) {
            return
        }
        if tryAXPressAt(x: cocoaCenter.x, y: cocoaCenter.y) {
            return
        }

        // 4. Fallback: 展开 + 鼠标模拟点击（同样需要辅助功能权限，无权限则跳过）
        guard AccessibilityService.shared.checkPermission(prompt: false) else { return }
        let wasCollapsed = MenuBarHider.shared.isCollapsed
        if wasCollapsed {
            MenuBarHider.shared.showItems()
        }

        // CGWindow 返回 Quartz 坐标（左下角原点）的概率更高，fallback 优先使用转换后的 Cocoa 坐标
        simulateMouseClick(at: cocoaCenter)

        if wasCollapsed {
            MenuBarHider.shared.temporarilyShow(duration: 15.0)
        }
    }

    private func tryAXPressAt(x: CGFloat, y: CGFloat) -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(systemWide, Float(x), Float(y), &element)

        guard result == .success, let el = element else { return false }

        var actionNames: CFArray?
        guard AXUIElementCopyActionNames(el, &actionNames) == .success,
              let actions = actionNames as? [String],
              actions.contains(kAXPressAction) else {
            return false
        }

        return AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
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
}
