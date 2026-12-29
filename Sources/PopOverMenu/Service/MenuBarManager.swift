import AppKit
import ServiceManagement

@MainActor
final class MenuBarManager: ObservableObject {
    static let shared = MenuBarManager()

    // MARK: - Published UI State
    @Published private(set) var items: [MenuBarItem] = []
    @Published private(set) var isScanning = false
    @Published private(set) var isCollapsed = false
    @Published private(set) var pinnedBundleIDs: Set<String> = []
    @Published private(set) var temporaryBundleIDs: Set<String> = []
    @Published private(set) var accessibilityTrusted = false
    @Published private(set) var lastError: String?
    @Published private(set) var statusMessage: String?

    // MARK: - Wiring provided by AppDelegate
    var anchorViewProvider: (@MainActor () -> NSView?)?
    var ownWindowFrameProvider: (@MainActor () -> CGRect?)?
    var closePopoverHandler: (() -> Void)?
    var requestShowOnboarding: (() -> Void)?
    @Published private(set) var isRestrictionApplied = false

    // MARK: - Engines & Helpers
    private let nativeEngine: NativeAssessmentHidingEngine
    private let legacyEngine = LegacySeparatorHidingEngine()
    private let pinStore = PinStore.shared

    private var didStart = false
    private var hasScannedOnce = false
    private var isApplyingRestriction = false
    private var reapplyAfterCurrent = false
    private var needsRescan = false
    private var lastAppliedAllowList: [String]?
    private var collapsedRestorePending = false

    private var tempTimers: [String: Timer] = [:]
    private var pollingTimer: Timer?
    private var permissionTimer: Timer?
    private var iconCache: [String: NSImage] = [:]
    private var retainedItems: [MenuBarItem] = []
    private var lastDirectMatchKeys: Set<String> = []
    private var launchRefreshTask: Task<Void, Never>?

    private(set) var isMacOS27OrLater: Bool

    private init() {
        isMacOS27OrLater = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        nativeEngine = NativeAssessmentHidingEngine()
        pinnedBundleIDs = pinStore.pinnedBundleIDs
        isCollapsed = pinStore.isCollapsed
    }

    private var ownBundleID: String {
        Bundle.main.bundleIdentifier ?? "com.user.PopOverMenu"
    }

    var isRunningFromApplications: Bool {
        let path = Bundle.main.bundleURL.standardizedFileURL.path
        return path.hasPrefix("/Applications/")
    }

    var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    // MARK: - Lifecycle

    func start() {
        guard !didStart else { return }
        didStart = true

        NotificationCenterGuard.shared.onLiftChange = { [weak self] lift in
            guard let self else { return }
            if lift {
                if self.isMacOS27OrLater {
                    self.nativeEngine.release()
                } else {
                    self.legacyEngine.release()
                }
                self.isRestrictionApplied = false
                self.lastAppliedAllowList = nil
            } else {
                self.applyRestriction(force: true)
            }
        }
        NotificationCenterGuard.shared.start()

        HotKeyService.shared.onTriggered = { [weak self] in
            self?.toggleCollapse()
        }
        HotKeyService.shared.setEnabled(pinStore.hotkeyEnabled)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(handleScreenOrWakeChange), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(handleScreenOrWakeChange), name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(handleWorkspaceAppChange), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(handleWorkspaceAppChange), name: NSWorkspace.didTerminateApplicationNotification, object: nil)

        accessibilityTrusted = AccessibilityService.shared.checkPermission(prompt: false)
        if accessibilityTrusted {
            collapsedRestorePending = pinStore.isCollapsed
            // 启动先保证菜单栏完整显示，完成首轮扫描后再恢复用户上次的收纳状态
            releaseEngineOnly()
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                await refresh()
            }
        }

        pollingTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.accessibilityTrusted else { return }
                await self.refresh()
            }
        }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollPermissionState()
            }
        }
    }

    private func pollPermissionState() {
        let trusted = AccessibilityService.shared.checkPermission(prompt: false)
        guard trusted != accessibilityTrusted else { return }
        accessibilityTrusted = trusted
        if trusted {
            statusMessage = "辅助功能权限已就绪"
            collapsedRestorePending = pinStore.isCollapsed
            Task { await refresh() }
        } else {
            // 权限被收回时引擎应立即释放，避免留下不可控的隐藏状态
            releaseEngineOnly()
            isCollapsed = false
            isRestrictionApplied = false
            statusMessage = nil
        }
    }

    @objc private func handleScreenOrWakeChange() {
        if isMacOS27OrLater, isRestrictionApplied {
            // 屏幕变化/唤醒后 MenuBarAgent 可能残留旧布局：先释放再扫描重应用
            releaseEngineOnly()
            collapsedRestorePending = pinStore.isCollapsed
        }
        launchRefreshTask?.cancel()
        launchRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(1000))
            guard !Task.isCancelled else { return }
            await self.refresh()
        }
    }

    @objc private func handleWorkspaceAppChange() {
        launchRefreshTask?.cancel()
        launchRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            await self.refresh()
        }
    }

    // MARK: - Scanning & Icons

    func refresh(forceOverflowPeek: Bool = false) async {
        if isScanning {
            needsRescan = true
            return
        }
        isScanning = true
        defer {
            isScanning = false
            if needsRescan {
                needsRescan = false
                Task { await self.refresh() }
            }
        }

        accessibilityTrusted = AccessibilityService.shared.checkPermission(prompt: false)
        guard accessibilityTrusted else { return }

        let candidates = MenuBarScanner.candidates(excluding: ProcessInfo.processInfo.processIdentifier, knownBundleIDs: pinStore.knownBundleIDs)
        let screens = BarScreen.currentScreens()
        let mbaPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier
        let rawItems: [RawScannedItem] = await Task.detached(priority: .userInitiated) {
            // 手动刷新或打开面板时做一次安静窥视：临时展开系统溢出 -> 扫描 -> 立即关闭溢出（保证恢复）
            if forceOverflowPeek, let mbaPID {
                MenuBarScanner.setSystemOverflowExpanded(true, menuBarAgentPID: mbaPID)
                usleep(120_000)
            }
            let found = MenuBarScanner.scan(candidates: candidates, screens: screens)
            if forceOverflowPeek, let mbaPID {
                MenuBarScanner.setSystemOverflowExpanded(false, menuBarAgentPID: mbaPID)
            }
            return found
        }.value

        // 更新已知菜单栏 bundle 记忆
        var known = pinStore.knownBundleIDs
        known.formUnion(rawItems.compactMap(\.bundleIdentifier))
        if known != pinStore.knownBundleIDs {
            pinStore.knownBundleIDs = known
        }

        let mapped: [MenuBarItem] = rawItems.map { raw in
            MenuBarItem(
                id: raw.id,
                bundleIdentifier: raw.bundleIdentifier,
                pid: raw.pid,
                itemIndex: raw.itemIndex,
                appName: raw.appName,
                itemLabel: raw.itemLabel,
                frame: raw.frame,
                isOnMenuBar: raw.isOnMenuBar,
                axElement: raw.axElement,
                icon: icon(for: raw.bundleIdentifier, pid: raw.pid)
            )
        }

        let merged = StickyInventoryPolicy.merge(fresh: mapped, retained: retainedItems) { item in
            if NSRunningApplication(processIdentifier: item.pid) != nil { return true }
            if let b = item.bundleIdentifier, !NSRunningApplication.runningApplications(withBundleIdentifier: b).isEmpty { return true }
            return false
        }
        retainedItems = merged
        lastDirectMatchKeys = Set(mapped.map { StickyInventoryPolicy.matchKey(bundleID: $0.bundleIdentifier, id: $0.id, label: $0.itemLabel) })
        items = CustomOrderPolicy.apply(order: pinStore.customOrder, to: merged)
        hasScannedOnce = true

        if collapsedRestorePending {
            collapsedRestorePending = false
            applyRestriction(force: true)
        } else if pinStore.isCollapsed && isMacOS27OrLater {
            applyRestriction()
        } else if isMacOS27OrLater && isRestrictionApplied {
            // 展开状态下确保 allow-list 包含所有已发现应用，不遗留旧隐藏
            applyRestriction()
        }
    }

    /// 若目标图标不在本轮直接扫描结果里（被系统溢出摘走），临时展开系统溢出获取新的 AX 元素并关闭溢出。
    func ensureFreshElement(for item: MenuBarItem) async -> MenuBarItem {
        let key = StickyInventoryPolicy.matchKey(bundleID: item.bundleIdentifier, id: item.id, label: item.itemLabel)
        guard !lastDirectMatchKeys.contains(key) else { return item }
        guard let mbaPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier else { return item }
        let hasOverflow = await Task.detached { MenuBarScanner.systemOverflowButton(menuBarAgentPID: mbaPID) != nil }.value
        guard hasOverflow else { return item }
        await Task.detached { MenuBarScanner.setSystemOverflowExpanded(true, menuBarAgentPID: mbaPID) }.value
        await refresh()
        await Task.detached { MenuBarScanner.setSystemOverflowExpanded(false, menuBarAgentPID: mbaPID) }.value
        return items.first(where: {
            StickyInventoryPolicy.matchKey(bundleID: $0.bundleIdentifier, id: $0.id, label: $0.itemLabel) == key
        }) ?? item
    }

    private func fetchSnapshotViaOverflowAssist(item: MenuBarItem) async -> Result<MenuNodeData, MenuMirrorError> {
        let fresh = await ensureFreshElement(for: item)
        return await MenuMirrorService.fetchSnapshot(element: fresh.axElement)
    }

    private func icon(for bundleID: String?, pid: pid_t) -> NSImage? {
        if let bundleID, let cached = iconCache[bundleID] { return cached }
        let icon = NSRunningApplication(processIdentifier: pid)?.icon
        if let icon, let bundleID { iconCache[bundleID] = icon }
        return icon
    }

    // MARK: - Hiding / Expanding

    var isHiddenNow: Bool {
        pinStore.isCollapsed && isRestrictionApplied
    }

    func toggleCollapse() {
        if pinStore.isCollapsed {
            setCollapsed(false)
        } else {
            setCollapsed(true)
        }
    }

    func setCollapsed(_ collapsed: Bool) {
        guard accessibilityTrusted else {
            lastError = AccessibilityError.permissionDenied.localizedDescription
            _ = AccessibilityService.shared.checkPermission(prompt: true)
            return
        }
        pinStore.isCollapsed = collapsed
        isCollapsed = collapsed
        lastError = nil
        if collapsed {
            Task {
                await refresh()
                if !self.isRestrictionApplied {
                    self.applyRestriction(force: true)
                }
            }
        } else {
            releaseEngineOnly()
            Task { await refresh() }
        }
    }

    private func applyRestriction(force: Bool = false) {
        guard accessibilityTrusted else { return }

        if isMacOS27OrLater {
            guard nativeEngine.isAvailable else {
                lastError = MenuBarHidingError.frameworkUnavailable.localizedDescription
                pinStore.isCollapsed = false
                isCollapsed = false
                return
            }
            let runningIDs = Set(
                MenuBarScanner.candidates(excluding: ProcessInfo.processInfo.processIdentifier, knownBundleIDs: pinStore.knownBundleIDs)
                    .compactMap(\.bundleID)
            )
            // 临时显示的应用若在 /Applications 之外不能被 MenuBarAgent 按白名单保留，但允许列表仍保留尝试；自身始终在列
            let allow = AllowListPolicy.makeAllowList(
                ownBundleID: ownBundleID,
                pinned: pinStore.pinnedBundleIDs,
                temporary: temporaryBundleIDs,
                known: pinStore.knownBundleIDs,
                runningCandidateIDs: runningIDs,
                collapsed: pinStore.isCollapsed
            )
            guard pinStore.isCollapsed else {
                // 展开态直接释放引擎即可，无需维持白名单
                releaseEngineOnly()
                return
            }
            guard force || !isRestrictionApplied || allow != lastAppliedAllowList else { return }

            if isApplyingRestriction {
                reapplyAfterCurrent = true
                return
            }
            isApplyingRestriction = true
            nativeEngine.restrict(allowedBundleIDs: allow) { [weak self] error in
                guard let self else { return }
                self.isApplyingRestriction = false
                if let error {
                    self.releaseEngineOnly()
                    self.pinStore.isCollapsed = false
                    self.isCollapsed = false
                    self.lastError = error.localizedDescription
                } else if self.pinStore.isCollapsed {
                    self.isRestrictionApplied = true
                    self.lastAppliedAllowList = allow
                    self.isCollapsed = true
                    self.lastError = nil
                    NotificationCenterGuard.shared.restrictionActive = true
                    self.scheduleOwnIconSafetyCheck()
                } else {
                    self.nativeEngine.release()
                    self.isRestrictionApplied = false
                    self.lastAppliedAllowList = nil
                    NotificationCenterGuard.shared.restrictionActive = false
                }
                if self.reapplyAfterCurrent {
                    self.reapplyAfterCurrent = false
                    self.applyRestriction(force: true)
                }
            }
        } else {
            // macOS 14–26 兼容路径
            if pinStore.isCollapsed {
                legacyEngine.restrict(allowedBundleIDs: []) { _ in }
            } else {
                legacyEngine.release()
            }
            isCollapsed = pinStore.isCollapsed
            isRestrictionApplied = pinStore.isCollapsed
        }
    }

    private func releaseEngineOnly() {
        nativeEngine.release()
        legacyEngine.release()
        isRestrictionApplied = false
        lastAppliedAllowList = nil
        NotificationCenterGuard.shared.restrictionActive = false
    }

    func releaseAllAndMarkExpanded() {
        pinStore.isCollapsed = false
        isCollapsed = false
        releaseEngineOnly()
    }

    private func scheduleOwnIconSafetyCheck() {
        // 首次激活白名单时 MenuBarAgent 布局与 AX frame 更新可能滞后，做两次检查避免瞬时抖动误报
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1800))
            guard let self, self.isRestrictionApplied, self.pinStore.isCollapsed, !self.ownIconVisibleOnBar() else { return }
            try? await Task.sleep(for: .milliseconds(1800))
            guard self.isRestrictionApplied, self.pinStore.isCollapsed, !self.ownIconVisibleOnBar() else { return }
            self.releaseAllAndMarkExpanded()
            self.lastError = MenuBarHidingError.ownIconHidden.localizedDescription
            self.statusMessage = nil
        }
    }

    private(set) var lastOwnCheckDebug = "never-ran"

    private func ownIconVisibleOnBar() -> Bool {
        let winDesc = ownWindowFrameProvider?().map { "x=\(Int($0.minX)),y=\(Int($0.minY)),w=\(Int($0.width)),h=\(Int($0.height)),maxY=\(Int($0.maxY))" } ?? "nil"
        guard let bar = AXSupport.extrasMenuBar(pid: ProcessInfo.processInfo.processIdentifier, timeout: 0.2) else {
            lastOwnCheckDebug = "extrasBar=nil winFrame=[\(winDesc)]"
            return false
        }
        let screens = BarScreen.currentScreens()
        let rawChildren = AXSupport.elements(bar, kAXChildrenAttribute)
        var childDescs: [String] = []
        for raw in rawChildren {
            let child = AXSupport.actions(raw).isEmpty ? (AXSupport.elements(raw, kAXChildrenAttribute).first ?? raw) : raw
            let f = AXSupport.frame(child)
            childDescs.append("(\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width))x\(Int(f.height)))")
            if BarGeometry.isInMenuBarStrip(x: f.midX, y: f.minY, screens: screens) {
                lastOwnCheckDebug = "visible-by-ax child=\(Int(f.minX)),\(Int(f.minY)) winFrame=[\(winDesc)]"
                return true
            }
        }
        // 兜底检查 AppKit 窗口 frame（Cocoa 坐标：窗口上沿接近屏幕顶部即认为在菜单栏上）
        if let winFrame = ownWindowFrameProvider?(), winFrame.width > 0 {
            for screen in screens {
                if abs(winFrame.maxY - screen.frame.maxY) < 45, winFrame.minX >= screen.frame.minX - 5, winFrame.maxX <= screen.frame.maxX + 5 {
                    lastOwnCheckDebug = "visible-by-window winFrame=[\(winDesc)] axChildren=\(childDescs.joined(separator: ","))"
                    return true
                }
            }
        }
        lastOwnCheckDebug = "NOT-visible winFrame=[\(winDesc)] axChildren=\(childDescs.joined(separator: ",")) screenMaxY=\(Int(screens.first?.frame.maxY ?? 0))"
        return false
    }

    // MARK: - Pin / Temporary Show / Order

    func clearError() {
        lastError = nil
    }

    func setPin(bundleID: String, pinned: Bool) {
        pinStore.setPinned(pinned, bundleID: bundleID)
        pinnedBundleIDs = pinStore.pinnedBundleIDs
        if pinStore.isCollapsed { applyRestriction(force: true) }
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            await refresh()
        }
    }

    func isPinned(_ item: MenuBarItem) -> Bool {
        pinStore.isPinned(bundleID: item.bundleIdentifier)
    }

    func setPinned(_ pinned: Bool, for item: MenuBarItem) {
        guard let bundleID = item.bundleIdentifier else {
            lastError = "该图标无法获取应用标识，无法固定。"
            return
        }
        pinStore.setPinned(pinned, bundleID: bundleID)
        pinnedBundleIDs = pinStore.pinnedBundleIDs
        if pinStore.isCollapsed {
            applyRestriction(force: true)
        }
        // pin 变化后图标在菜单栏上的位置可能改变，延迟补一次扫描
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            await refresh()
        }
    }

    func temporarilyShow(bundleID: String, duration: TimeInterval = 20.0) {
        tempTimers[bundleID]?.invalidate()
        temporaryBundleIDs.insert(bundleID)
        tempTimers[bundleID] = Timer.scheduledTimer(withTimeInterval: max(2, duration), repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.temporaryBundleIDs.remove(bundleID)
                self.tempTimers[bundleID] = nil
                if self.pinStore.isCollapsed {
                    self.applyRestriction(force: true)
                }
            }
        }
        if pinStore.isCollapsed {
            applyRestriction(force: true)
        }
        showTransientMessage("「\(displayNameForBundle(bundleID))」已临时显示，\(Int(duration)) 秒后自动收回")
    }

    func showAllTemporarily(duration: TimeInterval = 20.0) {
        pinStore.isCollapsed = false
        isCollapsed = false
        releaseEngineOnly()
        showTransientMessage("已展开全部图标，\(Int(duration)) 秒后自动重新收纳")
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(duration * 1000)))
            guard let self else { return }
            self.setCollapsed(true)
        }
    }

    private func displayNameForBundle(_ bundleID: String) -> String {
        items.first(where: { $0.bundleIdentifier == bundleID })?.appName ?? bundleID
    }

    private func showTransientMessage(_ text: String) {
        statusMessage = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard let self, self.statusMessage == text else { return }
            self.statusMessage = nil
        }
    }

    func saveOrder() {
        pinStore.customOrder = items.map(\.id)
    }

    func move(itemID: String, by delta: Int) {
        let order = CustomOrderPolicy.move(itemID: itemID, by: delta, in: items.map(\.id))
        var lookup: [String: MenuBarItem] = [:]
        for item in items { lookup[item.id] = item }
        items = order.compactMap { lookup[$0] }
        saveOrder()
    }

    func move(draggedID: String, before targetID: String) {
        guard draggedID != targetID,
              let fromIndex = items.firstIndex(where: { $0.id == draggedID }),
              let toIndex = items.firstIndex(where: { $0.id == targetID }) else { return }
        var list = items
        let dragged = list.remove(at: fromIndex)
        let insertIndex = toIndex > fromIndex ? toIndex - 1 : toIndex
        list.insert(dragged, at: max(0, min(insertIndex, list.count)))
        items = list
        saveOrder()
    }

    // MARK: - Open Menus / Trigger Items

    /// 主点击：优先弹出镜像原生菜单（不展开菜单栏）；无标准菜单时提示可临时显示。
    func performPrimaryClick(on item: MenuBarItem) async {
        lastError = nil
        let previousFront = NSWorkspace.shared.frontmostApplication
        var result = await MenuMirrorService.fetchSnapshot(element: item.axElement)
        if case .failure = result {
            // 缓存引用失效（常见于被 macOS 系统溢出收纳的图标）：短暂打开系统溢出取最新元素再试
            result = await fetchSnapshotViaOverflowAssist(item: item)
        }
        switch result {
        case .success(let snapshot):
            let anchor = anchorViewProvider?()
            closePopoverHandler?()
            // 等 popover 关闭动画结束再弹菜单，避免被 popover dismiss 连带关闭
            try? await Task.sleep(for: .milliseconds(150))
            guard let anchor else { return }
            MenuMirrorService.shared.present(snapshot: snapshot, item: item, below: anchor) { [weak previousFront] in
                // 若用户没有选择菜单项且焦点仍在本应用，把焦点还给之前的应用
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                    previousFront?.activate()
                }
            }
        case .failure(.menuUnavailable):
            closePopoverHandler?()
            showTransientMessage("已尝试触发「\(item.displayName)」。若未弹出窗口，请右键选择「临时显示到菜单栏」。")
        case .failure(let error):
            lastError = error.localizedDescription
        }
    }

    /// 临时把应用显示到真实菜单栏并在真实菜单栏上模拟点击（用于自定义面板或右键场景）。
    func openDirectlyOnMenuBar(item: MenuBarItem, duration: TimeInterval = 25.0) async {
        guard let bundleID = item.bundleIdentifier else { return }
        temporarilyShow(bundleID: bundleID, duration: duration)
        closePopoverHandler?()
        // 给 MenuBarAgent 留出生成窗口的时间
        try? await Task.sleep(for: .milliseconds(900))
        await refresh()
        guard let fresh = items.first(where: { $0.id == item.id }) ?? items.first(where: { $0.bundleIdentifier == bundleID }) else {
            lastError = "临时显示后仍未找到该图标（若应用不在 /Applications 中，macOS 27 可能不允许其进入菜单栏）。"
            return
        }
        let point = CGPoint(x: fresh.frame.midX, y: fresh.frame.midY)
        if !fresh.isOnMenuBar {
            // 尝试 AXPress 兜底
            let err = AXSupport.press(fresh.axElement)
            if err != .success {
                lastError = "该图标暂未出现在可见菜单栏上，请在系统菜单栏中查找或稍后重试。"
            }
            return
        }
        simulateLeftClick(at: point)
        showTransientMessage("已点击菜单栏中的「\(fresh.appName)」，将在 \(Int(duration)) 秒后收回")
    }

    private func simulateLeftClick(at point: CGPoint) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)
        let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
    }

    func openMenuForBundleID(_ bundleID: String) async {
        if !items.contains(where: { $0.bundleIdentifier == bundleID }) {
            await refresh()
        }
        guard let item = items.first(where: { $0.bundleIdentifier == bundleID }) else {
            lastError = MenuMirrorError.itemNotFound.localizedDescription
            return
        }
        await performPrimaryClick(on: item)
    }

    // MARK: - System Settings Helpers

    func toggleLaunchAtLogin() -> Bool {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            return SMAppService.mainApp.status == .enabled
        } catch {
            lastError = "设置开机自启失败：\(error.localizedDescription)"
            return false
        }
    }

    func setHotkeyEnabled(_ enabled: Bool) {
        pinStore.hotkeyEnabled = enabled
        HotKeyService.shared.setEnabled(enabled)
    }

    func quitApp() {
        releaseAllAndMarkExpanded()
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Diagnostics (read-only)

    nonisolated private static func axDescribe(_ el: AXUIElement, indent: String) -> String {
        let f = AXSupport.frame(el)
        let role = AXSupport.string(el, kAXRoleAttribute) ?? ""
        let title = AXSupport.string(el, kAXTitleAttribute) ?? ""
        let desc = AXSupport.string(el, kAXDescriptionAttribute) ?? ""
        let ident = AXSupport.string(el, kAXIdentifierAttribute) ?? ""
        let hidden = AXSupport.bool(el, kAXHiddenAttribute).map { String($0) } ?? "?"
        let act = AXSupport.actions(el).joined(separator: "|")
        return "\(role) frame=(\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))) hidden=\(hidden) title=\(title.prefix(20)) desc=\(desc.prefix(20)) id=\(ident) act=[\(act)]"
    }

    func runDiagnostics() async -> String {
        var lines: [String] = []
        let trusted = AccessibilityService.shared.checkPermission(prompt: false)
        lines.append("macOS=\(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("accessibilityTrusted=\(trusted)")
        lines.append("permissionDetails: \(AccessibilityService.permissionDiagnostics())")
        lines.append("bundleID=\(ownBundleID)")
        lines.append("bundlePath=\(Bundle.main.bundleURL.path)")
        lines.append("inApplications=\(isRunningFromApplications)")
        lines.append("lsResolvedURL=\(NSWorkspace.shared.urlForApplication(withBundleIdentifier: ownBundleID)?.path ?? "nil")")
        lines.append("nativeEngineAvailable=\(nativeEngine.isAvailable)")
        lines.append("state isCollapsed=\(isCollapsed) isRestrictionApplied=\(isRestrictionApplied) pinned=\(Array(pinnedBundleIDs).sorted()) temp=\(Array(temporaryBundleIDs).sorted()) panelItemsCount=\(items.count) hotkeyRegistered=\(HotKeyService.shared.isRegistered) lastError=\(lastError ?? "nil")")
        lines.append("ownCheck last=\(lastOwnCheckDebug) now=[\(ownWindowFrameProvider?().map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height)) maxY=\(Int($0.maxY))" } ?? "nil")]")
        guard trusted else {
            return lines.joined(separator: "\n")
        }

        // 精确探测系统级菜单栏与 MenuBarAgent 的 AX 结构
        let sw = AXUIElementCreateSystemWide()
        var mbVal: AnyObject?
        let mbErr = AXUIElementCopyAttributeValue(sw, kAXMenuBarAttribute as CFString, &mbVal)
        lines.append("systemWide kAXMenuBarAttribute err=\(mbErr.rawValue)")
        let mbErr2 = AXUIElementCopyAttributeValue(sw, "AXMenuBar" as CFString, &mbVal)
        lines.append("systemWide AXMenuBar err=\(mbErr2.rawValue)")

        if let agentApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first {
            let agentEl = AXUIElementCreateApplication(agentApp.processIdentifier)
            AXUIElementSetMessagingTimeout(agentEl, 0.3)
            var attrs: CFArray?
            let attrErr = AXUIElementCopyAttributeNames(agentEl, &attrs)
            lines.append("MenuBarAgent attributeNames err=\(attrErr.rawValue) names=\(attrs as? [String] ?? [])")
            for key in ["AXExtrasMenuBar", "AXMenuBar"] {
                var val: AnyObject?
                let e = AXUIElementCopyAttributeValue(agentEl, key as CFString, &val)
                let kids = (e == .success && val != nil) ? AXSupport.elements(unsafeDowncast(val!, to: AXUIElement.self), kAXChildrenAttribute).count : -1
                lines.append("MenuBarAgent \(key) err=\(e.rawValue) kids=\(kids)")
            }
        }

        let candidates = MenuBarScanner.candidates(excluding: ProcessInfo.processInfo.processIdentifier, knownBundleIDs: pinStore.knownBundleIDs)
        lines.append("candidateCount=\(candidates.count)")
        // 对前 25 个候选直接测试 extras/menuBar 返回错误码
        for c in candidates.prefix(25) {
            let appEl = AXUIElementCreateApplication(c.pid)
            AXUIElementSetMessagingTimeout(appEl, 0.2)
            var v1: AnyObject?
            let e1 = AXUIElementCopyAttributeValue(appEl, "AXExtrasMenuBar" as CFString, &v1)
            var v2: AnyObject?
            let e2 = AXUIElementCopyAttributeValue(appEl, "AXMenuBar" as CFString, &v2)
            let kids1 = (e1 == .success && v1 != nil) ? AXSupport.elements(unsafeDowncast(v1!, to: AXUIElement.self), kAXChildrenAttribute).count : -1
            lines.append("APP \(c.appName) (\(c.bundleID ?? "?")) extrasErr=\(e1.rawValue) extrasKids=\(kids1) menuBarErr=\(e2.rawValue)")
        }
        let screens = BarScreen.currentScreens()
        // 深度探测共享宿主进程（MenuBarAgent / ControlCenter / SystemUIServer）与 Stats 的原始子树结构
        for (name, bundleID) in [("MenuBarAgent", "com.apple.MenuBarAgent"), ("Stats", "eu.exelban.Stats"), ("ControlCenter", "com.apple.controlcenter"), ("SystemUIServer", "com.apple.systemuiserver")] {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                if let bar = AXSupport.extrasMenuBar(pid: app.processIdentifier, timeout: 0.25) {
                    let kids = AXSupport.elements(bar, kAXChildrenAttribute)
                    lines.append("HOST \(name) extrasKids=\(kids.count)")
                    for (idx, k) in kids.enumerated() {
                        let desc = Self.axDescribe(k, indent: "  ")
                        lines.append("  [\(idx)] \(desc)")
                        let sub = AXSupport.elements(k, kAXChildrenAttribute)
                        if !sub.isEmpty, sub.count <= 15 {
                            for (j, s) in sub.enumerated() {
                                lines.append("      child[\(j)] \(Self.axDescribe(s, indent: ""))")
                            }
                        }
                    }
                } else {
                    lines.append("HOST \(name) extrasBar=nil")
                }
            }
        }

        let raw = await Task.detached(priority: .userInitiated) { MenuBarScanner.scan(candidates: candidates, screens: screens) }.value
        lines.append("scannedItemCount=\(raw.count)")
        for item in raw {
            let sub = AXSupport.submenu(item.axElement)
            let subKids = sub.map { AXSupport.elements($0, kAXChildrenAttribute).count } ?? -1
            let actions = AXSupport.actions(item.axElement).joined(separator: ",")
            let frameDesc = Int(item.frame.minX).description + "," + Int(item.frame.minY).description + " " + Int(item.frame.width).description + "x" + Int(item.frame.height).description
            lines.append("ITEM | \(item.id) | \(item.appName) | label=\(item.itemLabel) | onBar=\(item.isOnMenuBar) | pos=\(frameDesc) | subItems=\(subKids) | actions=[\(actions)]")
        }
        return lines.joined(separator: "\n")
    }
}
