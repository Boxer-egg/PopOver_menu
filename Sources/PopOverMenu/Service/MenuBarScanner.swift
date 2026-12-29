import AppKit
import ApplicationServices

/// 后台扫描出的原始菜单栏项（不含 NSImage，主线程再补充图标）。
struct RawScannedItem: @unchecked Sendable {
    let id: String
    let bundleIdentifier: String?
    let pid: pid_t
    let itemIndex: Int
    let appName: String
    let itemLabel: String
    let frame: CGRect
    let isOnMenuBar: Bool
    let axElement: AXUIElement
}

/// macOS 27+ 菜单栏扫描器：从各进程 `AXExtrasMenuBar` 读取状态项（菜单栏已由 MenuBarAgent 统一绘制，不再按窗口区分）。
enum MenuBarScanner {
    private static let sharedHosts: Set<String> = [
        "com.apple.MenuBarAgent",
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
    ]

    struct AppCandidate: Sendable {
        let pid: pid_t
        let bundleID: String?
        let appName: String
    }

    /// 在主线程收集运行中应用快照（避免后台线程并发访问 NSWorkspace 共享状态）。
    /// 包含常规/辅助 UI 应用及已知拥有菜单栏项的 bundle。
    @MainActor static func candidates(excluding ownPID: pid_t, knownBundleIDs: Set<String>) -> [AppCandidate] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            let pid = app.processIdentifier
            guard pid != ownPID, !app.isTerminated else { return nil }
            let bundleID = app.bundleIdentifier
            if let bundleID, sharedHosts.contains(bundleID) { return nil }
            let policy = app.activationPolicy
            let isUI = policy == .regular || policy == .accessory
            let isKnown = bundleID.map { knownBundleIDs.contains($0) } ?? false
            guard isUI || isKnown, let bundleID, !bundleID.isEmpty else { return nil }
            let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return AppCandidate(pid: pid, bundleID: bundleID, appName: (name?.isEmpty == false ? name! : bundleID))
        }
    }

    /// 后台并发执行 AX 扫描，单次 IPC 超时 0.25s，整体耗时有上限。
    nonisolated static func scan(candidates: [AppCandidate], screens: [BarScreen]) -> [RawScannedItem] {
        guard AccessibilityService.probeActualAXAccess(), !candidates.isEmpty else { return [] }

        final class ResultsBox: @unchecked Sendable {
            var perApp: [Int: [RawScannedItem]] = [:]
            let lock = NSLock()
        }
        let box = ResultsBox()

        DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
            let c = candidates[index]
            guard let bar = AXSupport.extrasMenuBar(pid: c.pid, timeout: 0.25) else { return }
            let rawChildren = AXSupport.elements(bar, kAXChildrenAttribute)
            var found: [RawScannedItem] = []
            for (i, raw) in rawChildren.enumerated() {
                // MenuBarAgent 有时把真实 item 包在无语义动作的 AXGroup 里
                let item = AXSupport.actions(raw).isEmpty ? (AXSupport.elements(raw, kAXChildrenAttribute).first ?? raw) : raw
                let frame = AXSupport.frame(item)
                let title = AXSupport.string(item, kAXTitleAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let desc = AXSupport.string(item, kAXDescriptionAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let help = AXSupport.string(item, kAXHelpAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let label = [title, desc, help].first { !$0.isEmpty } ?? ""
                let id = MenuBarItem.makeID(bundleIdentifier: c.bundleID, pid: c.pid, index: i)
                found.append(RawScannedItem(
                    id: id,
                    bundleIdentifier: c.bundleID,
                    pid: c.pid,
                    itemIndex: i,
                    appName: c.appName,
                    itemLabel: label,
                    frame: frame,
                    isOnMenuBar: false,
                    axElement: item
                ))
            }
            if !found.isEmpty {
                box.lock.lock()
                box.perApp[index] = found
                box.lock.unlock()
            }
        }

        let all = box.perApp.keys.sorted().flatMap { box.perApp[$0] ?? [] }
        let enriched = all.map { r in
            RawScannedItem(
                id: r.id,
                bundleIdentifier: r.bundleIdentifier,
                pid: r.pid,
                itemIndex: r.itemIndex,
                appName: r.appName,
                itemLabel: r.itemLabel,
                frame: r.frame,
                isOnMenuBar: isOnBar(r.frame, screens: screens),
                axElement: r.axElement
            )
        }

        // 同一 id（同 bundleID 多进程同 index）冲突时追加 pid 区分
        var idCounts: [String: Int] = [:]
        for item in enriched { idCounts[item.id, default: 0] += 1 }
        var emitted = Set<String>()
        var result: [RawScannedItem] = []
        for item in enriched.sorted(by: { lhs, rhs in
            if lhs.frame.minX != rhs.frame.minX { return lhs.frame.minX < rhs.frame.minX }
            if lhs.appName != rhs.appName { return lhs.appName.localizedStandardCompare(rhs.appName) == .orderedAscending }
            return lhs.itemIndex < rhs.itemIndex
        }) {
            var finalID = item.id
            if idCounts[item.id, default: 0] > 1 {
                finalID = "\(item.id)@\(item.pid)"
            }
            guard !emitted.contains(finalID) else { continue }
            emitted.insert(finalID)
            result.append(RawScannedItem(
                id: finalID, bundleIdentifier: item.bundleIdentifier, pid: item.pid,
                itemIndex: item.itemIndex, appName: item.appName, itemLabel: item.itemLabel,
                frame: item.frame, isOnMenuBar: item.isOnMenuBar, axElement: item.axElement
            ))
        }
        return result
    }

    // MARK: - macOS 系统原生溢出（menu-bar-overflow-indicator）支持

    /// 查找系统溢出按钮；同时返回当前是否处于展开态。
    nonisolated static func systemOverflowButton(menuBarAgentPID: pid_t) -> (element: AXUIElement, expanded: Bool)? {
        guard let bar = AXSupport.extrasMenuBar(pid: menuBarAgentPID, timeout: 0.2) else { return nil }
        for child in AXSupport.elements(bar, kAXChildrenAttribute) {
            guard let ident = AXSupport.string(child, kAXIdentifierAttribute),
                  ident.hasPrefix("menu-bar-overflow-indicator") else { continue }
            return (child, ident.hasSuffix("-expanded"))
        }
        return nil
    }

    /// 按需展开或收起系统溢出区（仅当状态不符时才 AXPress，避免闪烁）。
    nonisolated static func setSystemOverflowExpanded(_ expand: Bool, menuBarAgentPID: pid_t) {
        guard let (button, expanded) = systemOverflowButton(menuBarAgentPID: menuBarAgentPID), expanded != expand else { return }
        AXUIElementSetMessagingTimeout(button, 0.15)
        _ = AXSupport.press(button)
        // 最多等待 0.7s 让标识符切换到位
        for _ in 0..<14 {
            usleep(50_000)
            if let (_, nowExpanded) = systemOverflowButton(menuBarAgentPID: menuBarAgentPID), nowExpanded == expand {
                return
            }
        }
    }

    private nonisolated static func isOnBar(_ frame: CGRect, screens: [BarScreen]) -> Bool {
        let primaryMaxY = screens.first?.frame.maxY ?? 0
        for screen in screens {
            let topY = screen.axTopY(primaryMaxY: primaryMaxY)
            guard (-1..<10).contains(frame.minY - topY) else { continue }
            guard (screen.frame.minX..<screen.frame.maxX).contains(frame.midX) else { continue }
            if let notch = screen.notchMinX, frame.minX < notch { return false }
            return true
        }
        return false
    }
}
