import AppKit
import Combine
import SwiftUI

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var isShowingOnboarding = false
    private var iconGridHostingController: NSHostingController<IconGridView>?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )

        // 创建唯一入口状态项（macOS 27 白名单收纳不需要分隔条；<27 由 legacyEngine 另建分隔条）
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "PopOverMenuMain_v4"
        statusItem = item
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.action = #selector(handleStatusItemClick(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "PopOver Menu — 左键打开收纳面板，右键快捷菜单"
        }
        updateStatusButtonIcon()

        popover.behavior = .transient
        popover.delegate = self

        let manager = MenuBarManager.shared
        manager.anchorViewProvider = { [weak self] in self?.statusItem?.button }
        manager.ownWindowFrameProvider = { [weak self] in self?.statusItem?.button?.window?.frame }
        manager.closePopoverHandler = { [weak self] in self?.closePopoverIfShown() }
        manager.requestShowOnboarding = { [weak self] in self?.showSetupGuide() }
        manager.start()

        manager.$isCollapsed
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButtonIcon() }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShowSetupGuideNotification),
            name: NSNotification.Name("ShowSetupGuide"),
            object: nil
        )

        if !PinStore.shared.hasCompletedOnboarding {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                self?.showSetupGuide()
            }
        }
    }

    private func updateStatusButtonIcon() {
        guard let button = statusItem?.button else { return }
        let symbolName = MenuBarManager.shared.isCollapsed ? "chevron.left.2" : "chevron.right.2"
        let fallback = "menubar.rectangle"
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        let image = (NSImage(systemSymbolName: symbolName, accessibilityDescription: "PopOver Menu") ?? NSImage(systemSymbolName: fallback, accessibilityDescription: "PopOver Menu"))?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        button.image = image
    }

    // MARK: - Status Item Click

    @objc private func handleStatusItemClick(_ sender: Any?) {
        let type = NSApp.currentEvent?.type
        if type == .rightMouseUp || type == .rightMouseDown {
            showStatusContextMenu()
        } else {
            togglePopover(sender)
        }
    }

    private func showStatusContextMenu() {
        guard let button = statusItem?.button else { return }
        MenuMirrorService.shared.closeActiveMenu()
        let manager = MenuBarManager.shared
        let menu = NSMenu()
        menu.autoenablesItems = false

        func addItem(_ title: String, _ action: Selector, checked: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = checked ? .on : .off
            menu.addItem(item)
        }

        addItem(manager.isCollapsed ? "展开菜单栏图标（⌥⌘B）" : "收纳菜单栏图标（⌥⌘B）", #selector(menuToggleCollapse))
        addItem("打开收纳面板", #selector(menuShowPanel))
        menu.addItem(.separator())
        addItem("全部临时显示 20 秒", #selector(menuShowAllTemp))
        addItem("重新扫描图标", #selector(menuRefresh))
        menu.addItem(.separator())
        addItem("启用快捷键 ⌥⌘B", #selector(menuToggleHotkey), checked: PinStore.shared.hotkeyEnabled)
        addItem("开机自动启动", #selector(menuToggleLogin), checked: manager.launchAtLoginEnabled)
        menu.addItem(.separator())
        addItem("使用指南与权限…", #selector(menuShowGuide))
        addItem("退出 PopOver Menu", #selector(menuQuit))

        NSApp.activate(ignoringOtherApps: true)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func menuToggleCollapse() { MenuBarManager.shared.toggleCollapse() }
    @objc private func menuShowPanel() { showPanel() }
    @objc private func menuShowAllTemp() { MenuBarManager.shared.showAllTemporarily(duration: 20) }
    @objc private func menuRefresh() { Task { await MenuBarManager.shared.refresh() } }
    @objc private func menuToggleHotkey() {
        let next = !PinStore.shared.hotkeyEnabled
        MenuBarManager.shared.setHotkeyEnabled(next)
    }
    @objc private func menuToggleLogin() { _ = MenuBarManager.shared.toggleLaunchAtLogin() }
    @objc private func menuShowGuide() { showSetupGuide() }
    @objc private func menuQuit() { MenuBarManager.shared.quitApp() }

    // MARK: - Popover & Onboarding

    @objc func togglePopover(_ sender: Any?) {
        if popover.isShown {
            closePopoverIfShown()
            return
        }
        showPanel()
    }

    private func showPanel() {
        guard let button = statusItem?.button else { return }
        MenuMirrorService.shared.closeActiveMenu()
        isShowingOnboarding = false
        popover.behavior = .transient
        if iconGridHostingController == nil {
            iconGridHostingController = NSHostingController(rootView: IconGridView())
        }
        popover.contentViewController = iconGridHostingController
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        clampPopoverToVisibleScreen()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// macOS 27 中 statusItem.button.window.frame 可能不准导致 NSPopover 超出屏幕右缘，这里显式钳制到 visibleFrame。
    private func clampPopoverToVisibleScreen() {
        clampPopoverFrameOnce()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            self?.clampPopoverFrameOnce()
        }
    }

    private func clampPopoverFrameOnce() {
        guard let win = popover.contentViewController?.view.window else { return }
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(win.frame) }) ?? NSScreen.main
        guard let screen else { return }
        let vf = screen.visibleFrame
        let newX = min(max(win.frame.minX, vf.minX + 6), max(vf.minX + 6, vf.maxX - win.frame.width - 6))
        let newY = max(win.frame.minY, vf.minY + 6)
        if newX != win.frame.minX || newY != win.frame.minY {
            win.setFrameOrigin(NSPoint(x: newX, y: newY))
        }
    }

    private func closePopoverIfShown() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    @objc private func handleShowSetupGuideNotification() {
        showSetupGuide()
    }

    private func showSetupGuide() {
        guard let button = statusItem?.button else { return }
        isShowingOnboarding = true
        popover.behavior = .applicationDefined
        popover.contentViewController = NSHostingController(rootView: SetupGuideView(
            onComplete: { [weak self] in
                guard let self else { return }
                self.isShowingOnboarding = false
                self.popover.behavior = .transient
                PinStore.shared.hasCompletedOnboarding = true
                self.popover.performClose(nil)
                if MenuBarManager.shared.accessibilityTrusted {
                    MenuBarManager.shared.setCollapsed(true)
                } else {
                    _ = AccessibilityService.shared.checkPermission(prompt: true)
                }
            },
            onSkip: { [weak self] in
                guard let self else { return }
                self.isShowingOnboarding = false
                self.popover.behavior = .transient
                PinStore.shared.hasCompletedOnboarding = true
                self.popover.performClose(nil)
            },
            onMoveToApplications: { [weak self] in
                self?.moveToApplicationsAndRelaunch()
            }
        ))
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        clampPopoverToVisibleScreen()
        NSApp.activate(ignoringOtherApps: true)
    }

    func popoverDidClose(_ notification: Notification) {
        if isShowingOnboarding {
            isShowingOnboarding = false
            popover.behavior = .transient
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown {
            if PinStore.shared.hasCompletedOnboarding { showPanel() } else { showSetupGuide() }
        }
        return true
    }

    // MARK: - Move to /Applications & Relaunch

    private func moveToApplicationsAndRelaunch() {
        let source = Bundle.main.bundleURL
        let dest = URL(fileURLWithPath: "/Applications/PopOverMenu.app")
        guard source.standardizedFileURL != dest.standardizedFileURL else {
            showSetupGuide()
            return
        }

        do {
            let fm = FileManager.default
            let staging = URL(fileURLWithPath: "/Applications/.PopOverMenu-staging.app")
            if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
            try runProcess("/usr/bin/ditto", [source.path, staging.path])
            let signIdentity = (try? runProcessOutput("/usr/bin/security", ["find-identity"]))?.contains("Spk Local Code Signing") == true
                ? "Spk Local Code Signing" : "-"
            try runProcess("/usr/bin/codesign", ["--force", "--deep", "--sign", signIdentity, staging.path])
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: staging, to: dest)
            let ls = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            try? runProcess(ls, ["-f", dest.path])

            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.openApplication(at: dest, configuration: config) { _, error in
                DispatchQueue.main.async {
                    if let error {
                        self.presentAlert(title: "已复制到新位置，但自动启动失败", message: error.localizedDescription)
                    }
                    NSApp.terminate(nil)
                }
            }
        } catch {
            presentAlert(title: "移动到应用程序文件夹失败", message: error.localizedDescription)
        }
    }

    private func runProcess(_ executable: String, _ arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw NSError(domain: "PopOverMenu.Process", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "\(executable) 返回状态码 \(p.terminationStatus)"])
        }
    }

    private func runProcessOutput(_ executable: String, _ arguments: [String]) throws -> String {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardOutput = pipe
        p.standardError = Pipe()
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw NSError(domain: "PopOverMenu.Process", code: Int(p.terminationStatus)) }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func presentAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }

    // MARK: - URL Scheme & Termination

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let urlString = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: urlString),
              let command = PopOverURLCommand.parse(url: url) else { return }
        executeURLCommand(command)
    }

    private func executeURLCommand(_ command: PopOverURLCommand) {
        let manager = MenuBarManager.shared
        switch command {
        case .togglePanel:
            togglePopover(nil)
        case .collapse:
            manager.setCollapsed(true)
        case .expand:
            manager.setCollapsed(false)
        case .toggleCollapse:
            manager.toggleCollapse()
        case .refresh:
            Task { await manager.refresh(forceOverflowPeek: true) }
        case .showAllTemporarily(let duration):
            manager.showAllTemporarily(duration: duration)
        case .showTemporary(let bundleID, let duration):
            manager.temporarilyShow(bundleID: bundleID, duration: duration)
        case .pin(let bundleID):
            manager.setPin(bundleID: bundleID, pinned: true)
        case .unpin(let bundleID):
            manager.setPin(bundleID: bundleID, pinned: false)
        case .openMenu(let bundleID):
            Task { await manager.openMenuForBundleID(bundleID) }
        case .closeMenu:
            MenuMirrorService.shared.closeActiveMenu()
        case .showOnboarding:
            showSetupGuide()
        case .requestPermission:
            _ = AccessibilityService.shared.checkPermission(prompt: true)
        case .requestGlobalPermission:
            AccessibilityService.shared.requestGlobalAccessPrompt()
        case .writeDiagnostics:
            Task {
                let text = await MenuBarManager.shared.runDiagnostics()
                try? text.write(toFile: "/tmp/PopOverMenu-diagnostics.txt", atomically: true, encoding: .utf8)
            }
        case .testHotKeyDispatch:
            let registeredBefore = HotKeyService.shared.isRegistered
            let beforeCollapsed = MenuBarManager.shared.isCollapsed
            let status = HotKeyService.shared.sendDiagnosticHotKeyEvent()
            // 回调内部经 MainActor Task 异步触发 toggleCollapse，下一轮主循环读取结果
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                let afterCollapsed = MenuBarManager.shared.isCollapsed
                let line = "hotkeyRegistered=\(registeredBefore) carbonEventStatus=\(status) collapsedBefore=\(beforeCollapsed) collapsedAfter=\(afterCollapsed)\n"
                try? line.write(toFile: "/tmp/PopOverMenu-hotkey-test.txt", atomically: true, encoding: .utf8)
            }
        case .fetchMenuSnapshot(let bundleID, let labelContains):
            Task {
                var item = MenuBarManager.shared.items.first(where: { $0.bundleIdentifier == bundleID })
                if item == nil {
                    await MenuBarManager.shared.refresh()
                    item = MenuBarManager.shared.items.first(where: { $0.bundleIdentifier == bundleID && (labelContains == nil || $0.itemLabel.localizedCaseInsensitiveContains(labelContains!)) })
                }
                if item == nil, let lc = labelContains {
                    item = MenuBarManager.shared.items.first(where: { $0.bundleIdentifier == bundleID && $0.itemLabel.localizedCaseInsensitiveContains(lc) })
                }
                var out = "bundle=\(bundleID) found=\(item != nil)\n"
                if let item {
                    let fresh = await MenuBarManager.shared.ensureFreshElement(for: item)
                    let res = await MenuMirrorService.fetchSnapshot(element: fresh.axElement)
                    switch res {
                    case .success(let node):
                        out += "snapshot=success topCount=\(node.children.count)\n"
                        for (i, c) in node.children.prefix(15).enumerated() {
                            out += "[\(i)] \(c.isSeparator ? "<sep>" : c.title) enabled=\(c.isEnabled) subCount=\(c.children.count)\n"
                        }
                    case .failure(let e):
                        out += "snapshot=failure \(e.localizedDescription)\n"
                    }
                }
                try? out.write(toFile: "/tmp/PopOverMenu-snapshot.txt", atomically: true, encoding: .utf8)
            }
        case .invokeItem(let bundleID, let titlePath):
            Task {
                var ok = false
                var item = MenuBarManager.shared.items.first(where: { $0.bundleIdentifier == bundleID })
                if item == nil {
                    await MenuBarManager.shared.refresh()
                    item = MenuBarManager.shared.items.first(where: { $0.bundleIdentifier == bundleID })
                }
                if let item {
                    let fresh = await MenuBarManager.shared.ensureFreshElement(for: item)
                    ok = await MenuMirrorService.invokeByTitles(element: fresh.axElement, titles: titlePath)
                }
                let report = "bundle=\(bundleID) titles=\(titlePath) success=\(ok)\n"
                try? report.write(toFile: "/tmp/PopOverMenu-invoke-result.txt", atomically: true, encoding: .utf8)
            }        case .quit:
            manager.quitApp()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MenuMirrorService.shared.closeActiveMenu()
        MenuBarManager.shared.releaseAllAndMarkExpanded()
    }
}
