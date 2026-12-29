@preconcurrency import AppKit
@preconcurrency import ApplicationServices

/// 镜像菜单的纯值节点，方便后台线程构建后回到主线程生成 NSMenu。
struct MenuNodeData: Sendable, Equatable {
    let title: String
    let isSeparator: Bool
    let isEnabled: Bool
    let isChecked: Bool
    let children: [MenuNodeData]
}

enum MenuMirrorError: LocalizedError {
    case itemNotFound
    case menuUnavailable

    var errorDescription: String? {
        switch self {
        case .itemNotFound:
            return "未找到该图标当前对应的菜单栏项，可能应用刚退出或图标已重建。"
        case .menuUnavailable:
            return "该图标没有提供标准下拉菜单（可能是自定义悬浮窗）。请右键选择「临时显示到菜单栏」后在菜单栏中操作。"
        }
    }
}

private final class ReplayTarget: NSObject, @unchecked Sendable {
    let element: AXUIElement
    let path: [Int]
    let expectedTitle: String
    init(element: AXUIElement, path: [Int], expectedTitle: String) {
        self.element = element
        self.path = path
        self.expectedTitle = expectedTitle
    }
}

/// 菜单镜像与重放：
/// 1. 静态菜单直接读取子项生成镜像 NSMenu（零闪烁）；动态菜单先 AXPress 触发并读取后关闭原菜单再弹出镜像。
/// 2. 用户选择镜像菜单项时，重新打开真实菜单，按索引路径 + 标题校验后执行真实菜单项点击。
@MainActor
final class MenuMirrorService: NSObject, NSMenuDelegate {
    static let shared = MenuMirrorService()

    private(set) var activeMenu: NSMenu?
    private var closeContinuation: (() -> Void)?

    private override init() {
        super.init()
    }

    /// 后台抓取菜单快照（可能耗时最多 ~2s，带严格超时，不阻塞主线程）。
    nonisolated static func fetchSnapshot(element: AXUIElement) async -> Result<MenuNodeData, MenuMirrorError> {
        let box = SendableAXElement(element)
        return await Task.detached(priority: .userInitiated) {
            let element = box.ref
            AXUIElementSetMessagingTimeout(element, 0.25)

            // 1. 静态菜单：关闭状态下也已有子项 -> 直接镜像
            if let sub = AXSupport.submenu(element), !AXSupport.isMenuOpen(sub),
               !AXSupport.elements(sub, kAXChildrenAttribute).isEmpty {
                let nodes = readChildren(sub, depth: 0)
                if !nodes.isEmpty {
                    return .success(MenuNodeData(title: "", isSeparator: false, isEnabled: true, isChecked: false, children: nodes))
                }
            }

            // 2. 动态菜单：AXPress 时 messaging timeout 调短，避免阻塞直到菜单关闭
            AXUIElementSetMessagingTimeout(element, 0.08)
            let pressResult = AXSupport.press(element)
            AXUIElementSetMessagingTimeout(element, 0.25)

            if let realMenu = waitForOpenMenu(element, timeoutSeconds: 1.5) {
                let nodes = readChildren(realMenu, depth: 0)
                AXSupport.closeMenu(realMenu, of: element)
                if !nodes.isEmpty {
                    return .success(MenuNodeData(title: "", isSeparator: false, isEnabled: true, isChecked: false, children: nodes))
                }
            }

            // 3. 部分自定义菜单支持 AXShowMenu
            if AXSupport.actions(element).contains("AXShowMenu") {
                AXUIElementSetMessagingTimeout(element, 0.08)
                AXUIElementPerformAction(element, "AXShowMenu" as CFString)
                AXUIElementSetMessagingTimeout(element, 0.25)
                if let realMenu = waitForOpenMenu(element, timeoutSeconds: 1.0) {
                    let nodes = readChildren(realMenu, depth: 0)
                    AXSupport.closeMenu(realMenu, of: element)
                    if !nodes.isEmpty {
                        return .success(MenuNodeData(title: "", isSeparator: false, isEnabled: true, isChecked: false, children: nodes))
                    }
                }
            }

            // pressResult == .success 但无标准菜单时，说明可能已触发普通动作或打开自定义面板
            _ = pressResult
            return .failure(.menuUnavailable)
        }.value
    }

    nonisolated private static func waitForOpenMenu(_ element: AXUIElement, timeoutSeconds: TimeInterval) -> AXUIElement? {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if let sub = AXSupport.submenu(element), AXSupport.isMenuOpen(sub) {
                return sub
            }
            usleep(40_000)
        }
        return nil
    }

    nonisolated private static func readChildren(_ menu: AXUIElement, depth: Int) -> [MenuNodeData] {
        guard depth <= 4 else { return [] }
        let children = Array(AXSupport.elements(menu, kAXChildrenAttribute).prefix(200))
        var result: [MenuNodeData] = []
        for mi in children {
            let title = AXSupport.string(mi, kAXTitleAttribute) ?? ""
            let sub = AXSupport.submenu(mi)
            let role = AXSupport.string(mi, kAXRoleAttribute) ?? ""
            if (title.isEmpty && sub == nil) || role == "AXSeparator" {
                result.append(MenuNodeData(title: "", isSeparator: true, isEnabled: false, isChecked: false, children: []))
                continue
            }
            let enabled = AXSupport.bool(mi, kAXEnabledAttribute) ?? true
            let checked = !(AXSupport.string(mi, "AXMenuItemMarkChar") ?? "").isEmpty
            let subNodes = sub.map { readChildren($0, depth: depth + 1) } ?? []
            result.append(MenuNodeData(title: title, isSeparator: false, isEnabled: enabled, isChecked: checked, children: subNodes))
        }
        return result
    }

    /// 在主线程弹出镜像菜单；onClosed 在菜单关闭（无论选中或取消）时回调一次。
    func present(snapshot: MenuNodeData, item: MenuBarItem, below anchorView: NSView, onClosed: @escaping () -> Void) {
        closeActiveMenu()
        let menu = buildMenu(snapshot: snapshot, element: item.axElement, basePath: [])
        menu.delegate = self
        closeContinuation = onClosed
        activeMenu = menu
        NSApp.activate(ignoringOtherApps: true)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchorView.bounds.height + 4), in: anchorView)
    }

    func closeActiveMenu() {
        guard let menu = activeMenu else { return }
        activeMenu = nil
        menu.cancelTracking()
        let callback = closeContinuation
        closeContinuation = nil
        callback?()
    }

    private func buildMenu(snapshot: MenuNodeData, element: AXUIElement, basePath: [Int]) -> NSMenu {
        let menu = NSMenu(title: "")
        menu.autoenablesItems = false
        for (index, node) in snapshot.children.enumerated() {
            if node.isSeparator {
                menu.addItem(.separator())
                continue
            }
            let path = basePath + [index]
            let item = NSMenuItem(title: node.title, action: #selector(pickItem(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = node.isEnabled
            item.state = node.isChecked ? .on : .off
            item.representedObject = ReplayTarget(element: element, path: path, expectedTitle: node.title)
            if !node.children.isEmpty {
                item.submenu = buildMenu(snapshot: node, element: element, basePath: path)
            }
            menu.addItem(item)
        }
        return menu
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        let id = ObjectIdentifier(menu)
        MainActor.assumeIsolated {
            guard self.activeMenu.map(ObjectIdentifier.init) == id else { return }
            self.activeMenu = nil
            let callback = self.closeContinuation
            self.closeContinuation = nil
            callback?()
        }
    }

    @objc private func pickItem(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ReplayTarget else { return }
        Task.detached(priority: .userInitiated) {
            Self.replaySelection(target: target)
        }
    }

    struct WalkStep: Sendable {
        let index: Int?
        let title: String
    }

    /// 供外部命令按标题路径直接触发菜单项（如 Settings 或 "more>About"）。
    nonisolated static func invokeByTitles(element: AXUIElement, titles: [String]) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            let steps = titles.map { WalkStep(index: nil, title: $0) }
            return walkAndPress(rootEl: element, steps: steps)
        }.value
    }

    nonisolated private static func replaySelection(target: ReplayTarget) {
        var steps: [WalkStep] = []
        // path 最后一段对应目标菜单项，其余段对应各级子菜单项；expectedTitle 仅用于末段校验
        for (i, idx) in target.path.enumerated() {
            let isLast = i == target.path.count - 1
            steps.append(WalkStep(index: idx, title: isLast ? target.expectedTitle : ""))
        }
        _ = walkAndPress(rootEl: target.element, steps: steps)
    }

    /// 打开真实菜单 -> 逐级匹配（优先索引并校验标题，或按标题匹配）-> AXPress 目标菜单项 -> 关闭残留菜单。
    /// 与镜像菜单的选中重放完全共用此函数。
    nonisolated private static func walkAndPress(rootEl: AXUIElement, steps: [WalkStep]) -> Bool {
        guard !steps.isEmpty else { return false }
        AXUIElementSetMessagingTimeout(rootEl, 0.25)
        AXUIElementSetMessagingTimeout(rootEl, 0.08)
        _ = AXSupport.press(rootEl)
        AXUIElementSetMessagingTimeout(rootEl, 0.25)

        guard let rootMenu = waitForOpenMenu(rootEl, timeoutSeconds: 1.5) ?? AXSupport.submenu(rootEl) else { return false }
        var current = rootMenu
        var leaf: AXUIElement?

        for (level, step) in steps.enumerated() {
            let kids = AXSupport.elements(current, kAXChildrenAttribute)
            let isLast = level == steps.count - 1
            var candidate: AXUIElement?

            if let idx = step.index, idx < kids.count {
                let c = kids[idx]
                if step.title.isEmpty || AXSupport.string(c, kAXTitleAttribute) == step.title {
                    candidate = c
                }
            }
            if candidate == nil, !step.title.isEmpty {
                candidate = kids.first { AXSupport.string($0, kAXTitleAttribute) == step.title }
            }
            guard let found = candidate else {
                AXSupport.closeMenu(rootMenu, of: rootEl)
                return false
            }
            if isLast {
                leaf = found
            } else {
                guard let sub = AXSupport.submenu(found) else {
                    AXSupport.closeMenu(rootMenu, of: rootEl)
                    return false
                }
                current = sub
            }
        }

        guard let targetItem = leaf else {
            AXSupport.closeMenu(rootMenu, of: rootEl)
            return false
        }
        let pressErr = AXSupport.press(targetItem)
        usleep(150_000)
        if AXSupport.isMenuOpen(rootMenu) {
            AXSupport.closeMenu(rootMenu, of: rootEl)
        }
        return pressErr == .success
    }
}
