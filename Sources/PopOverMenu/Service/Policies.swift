import Foundation

/// 粘性清单合并策略（纯函数，可测试）：
/// 解决 macOS 27 系统原生溢出 `«` 在收起时把图标从 App 的 AXExtrasMenuBar 摘掉导致的“扫不到”问题。
/// 只要所属 App 仍在运行，曾经识别过但本轮未直接扫到的项继续保留在面板中并标记 isInSystemOverflow。
enum StickyInventoryPolicy {
    static func matchKey(bundleID: String?, id: String, label: String) -> String {
        if !label.isEmpty { return "\(bundleID ?? "?")|\(label)" }
        return id
    }

    static func merge(fresh: [MenuBarItem], retained: [MenuBarItem], isAppAlive: (MenuBarItem) -> Bool) -> [MenuBarItem] {
        var presentKeys = Set(fresh.map { matchKey(bundleID: $0.bundleIdentifier, id: $0.id, label: $0.itemLabel) })
        var merged = fresh.map { item -> MenuBarItem in
            var c = item
            c.isInSystemOverflow = false
            return c
        }
        for old in retained {
            let k = matchKey(bundleID: old.bundleIdentifier, id: old.id, label: old.itemLabel)
            guard !presentKeys.contains(k), isAppAlive(old) else { continue }
            var c = old
            c.isInSystemOverflow = true
            merged.append(c)
            presentKeys.insert(k)
        }
        return merged
    }
}

/// 菜单栏白名单计算策略（纯函数，便于单元测试）。
enum AllowListPolicy {
    /// 计算当前应交给 MenuBarAgent 的 bundle 白名单。
    /// - collapsed = false：放开所有已知与运行中的应用（显示完整菜单栏）
    /// - collapsed = true：只保留 本应用 + pin + 临时显示 + 尚未被识别的运行中应用（让新图标先露出来被扫描到，下一轮再收纳）
    static func makeAllowList(
        ownBundleID: String?,
        pinned: Set<String>,
        temporary: Set<String>,
        known: Set<String>,
        runningCandidateIDs: Set<String>,
        collapsed: Bool
    ) -> [String] {
        var result: Set<String>
        if collapsed {
            result = pinned.union(temporary)
            let unseen = runningCandidateIDs.subtracting(known)
            result.formUnion(unseen)
        } else {
            result = known.union(runningCandidateIDs)
            result.formUnion(pinned)
            result.formUnion(temporary)
        }
        if let ownBundleID, !ownBundleID.isEmpty {
            result.insert(ownBundleID)
        }
        return result.sorted()
    }

    /// MBSystemItemIdentifier 白名单：0..<256 保留全部系统项（时钟、控制中心、Wi-Fi、电池等）可见。
    static func systemItemIdentifiers() -> [NSNumber] {
        (0..<256).map { NSNumber(value: $0) }
    }
}

/// 自定义拖拽排序持久化策略（纯函数）。item ID 使用 bundleID#index 保证跨重启稳定。
enum CustomOrderPolicy {
    static func apply<T: Identifiable>(order: [String], to items: [T]) -> [T] where T.ID == String {
        guard !order.isEmpty else { return items }
        var remaining = items
        var result: [T] = []
        for id in order {
            if let idx = remaining.firstIndex(where: { $0.id == id }) {
                result.append(remaining.remove(at: idx))
            }
        }
        result.append(contentsOf: remaining)
        return result
    }

    /// 将 item 移动指定步数（delta < 0 左移，delta > 0 右移）
    static func move(itemID: String, by delta: Int, in items: [String]) -> [String] {
        guard let from = items.firstIndex(of: itemID) else { return items }
        let to = max(0, min(items.count - 1, from + delta))
        guard from != to else { return items }
        var copy = items
        let removed = copy.remove(at: from)
        copy.insert(removed, at: to)
        return copy
    }
}

/// popovermenu:// URL Scheme 命令解析（供 Raycast/Alfred/快捷键或自动化调用）。
enum PopOverURLCommand: Equatable {
    case togglePanel
    case collapse
    case expand
    case toggleCollapse
    case refresh
    case showAllTemporarily(duration: TimeInterval)
    case showTemporary(bundleID: String, duration: TimeInterval)
    case pin(bundleID: String)
    case unpin(bundleID: String)
    case openMenu(bundleID: String)
    case closeMenu
    case showOnboarding
    case requestPermission
    case requestGlobalPermission
    case writeDiagnostics
    case invokeItem(bundleID: String, titlePath: [String])
    case fetchMenuSnapshot(bundleID: String, labelContains: String?)
    case testHotKeyDispatch
    case quit

    static func parse(url: URL) -> PopOverURLCommand? {
        guard url.scheme?.lowercased() == "popovermenu" else { return nil }
        let host = (url.host ?? "").lowercased()
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var params: [String: String] = [:]
        for item in comps?.queryItems ?? [] {
            if let value = item.value { params[item.name] = value }
        }
        let duration: TimeInterval = {
            if let raw = params["duration"], let v = TimeInterval(raw), v >= 2, v <= 3600 { return v }
            return 20
        }()
        switch host {
        case "toggle-panel", "panel": return .togglePanel
        case "collapse", "hide": return .collapse
        case "expand", "show": return .expand
        case "toggle", "toggle-collapse": return .toggleCollapse
        case "refresh": return .refresh
        case "show-all-temp": return .showAllTemporarily(duration: duration)
        case "show-temp":
            guard let b = params["bundle"], !b.isEmpty else { return nil }
            return .showTemporary(bundleID: b, duration: duration)
        case "pin":
            guard let b = params["bundle"], !b.isEmpty else { return nil }
            return .pin(bundleID: b)
        case "unpin":
            guard let b = params["bundle"], !b.isEmpty else { return nil }
            return .unpin(bundleID: b)
        case "open":
            guard let b = params["bundle"], !b.isEmpty else { return nil }
            return .openMenu(bundleID: b)
        case "close-menu": return .closeMenu
        case "help", "onboarding": return .showOnboarding
        case "request-permission": return .requestPermission
        case "request-global-permission": return .requestGlobalPermission
        case "write-diagnostics": return .writeDiagnostics
        case "hotkey-test": return .testHotKeyDispatch
        case "snapshot":
            guard let b = params["bundle"], !b.isEmpty else { return nil }
            return .fetchMenuSnapshot(bundleID: b, labelContains: params["label"])
        case "invoke":
            guard let b = params["bundle"], !b.isEmpty,
                  let rawTitle = params["title"], !rawTitle.isEmpty else { return nil }
            let titles = rawTitle.components(separatedBy: ">").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !titles.isEmpty else { return nil }
            return .invokeItem(bundleID: b, titlePath: titles)        case "quit": return .quit
        default: return nil
        }
    }
}
