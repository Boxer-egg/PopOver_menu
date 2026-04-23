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
        Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { _ in
            Task {
                await self.refreshCache()
            }
        }
    }

    func refreshCache() async {
        if isScanning { return }
        isScanning = true

        let windowInfos = await Task.detached {
            return self.scanWindowInfos()
        }.value

        var items: [MenuBarItem] = []
        for info in windowInfos {
            let app = NSRunningApplication(processIdentifier: info.ownerPID)
            let rawAppName = app?.localizedName ?? info.ownerName ?? "未知"

            let appName: String
            if let t = info.title, !t.isEmpty {
                appName = t
            } else {
                appName = rawAppName
            }

            let icon = app?.icon
            let id = MenuBarItem.generateID(pid: info.ownerPID, windowID: info.windowID)

            let item = MenuBarItem(
                id: id,
                appName: appName,
                frame: info.frame,
                windowID: info.windowID,
                axElement: nil,
                bundleIdentifier: app?.bundleIdentifier,
                icon: icon
            )
            items.append(item)
        }

        var seenKeys = Set<String>()
        var uniqueItems: [MenuBarItem] = []
        for item in items {
            let key = "\(item.appName)_\(item.bundleIdentifier ?? "")"
            if !seenKeys.contains(key) {
                seenKeys.insert(key)
                uniqueItems.append(item)
            }
        }

        let sortedItems = uniqueItems.sorted { $0.frame.minX < $1.frame.minX }
        self.cachedItems = sortedItems

        isScanning = false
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
            guard frame.width > 1 && frame.width < 200,
                  frame.height > 1 && frame.height < 100 else { continue }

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
        let wasCollapsed = MenuBarHider.shared.isCollapsed
        if wasCollapsed {
            MenuBarHider.shared.showItems()
        }

        let screenWidth = NSScreen.main?.frame.width ?? 1728
        var targetItem: MenuBarItem?

        // 最多重试 8 次，每次 150ms，绕过 isScanning 直接扫描
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 150_000_000)

            let windowInfos = await Task.detached {
                return self.scanWindowInfos()
            }.value

            var candidates: [(item: MenuBarItem, score: Int)] = []
            for info in windowInfos {
                let app = NSRunningApplication(processIdentifier: info.ownerPID)
                let rawAppName = app?.localizedName ?? info.ownerName ?? "未知"
                let appName = (info.title?.isEmpty == false) ? info.title! : rawAppName

                let candidate = MenuBarItem(
                    id: MenuBarItem.generateID(pid: info.ownerPID, windowID: info.windowID),
                    appName: appName,
                    frame: info.frame,
                    windowID: info.windowID,
                    axElement: nil,
                    bundleIdentifier: app?.bundleIdentifier,
                    icon: app?.icon
                )

                var score = 0
                if candidate.id == item.id { score += 100 }
                if candidate.appName == item.appName { score += 50 }
                if candidate.bundleIdentifier == item.bundleIdentifier { score += 30 }

                if score > 0 {
                    candidates.append((candidate, score))
                }
            }

            guard let best = candidates.sorted(by: { $0.score > $1.score }).first else { continue }

            // 验证位置是否合理：在菜单栏顶部区域且在屏幕内
            let inMenuBar = best.item.frame.minY >= -5 && best.item.frame.minY < 40
            let onScreen = best.item.frame.midX > 10 && best.item.frame.midX < screenWidth - 10
            if inMenuBar && onScreen {
                targetItem = best.item
                break
            }
        }

        guard let target = targetItem else { return }

        let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
        simulateMouseClick(at: center)

        if wasCollapsed {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                MenuBarHider.shared.hideItems()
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
}
