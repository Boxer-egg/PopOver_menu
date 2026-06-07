import AppKit
import SwiftUI

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var isShowingSetupGuide = false
    private var iconGridHostingController: NSHostingController<IconGridView>?
    private var wasMenuBarCollapsedBeforePopover = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = AccessibilityService.shared.checkPermission(prompt: false)

        // 1. 先创建 separator（位置偏右）
        MenuBarHider.shared.setup()
        // 2. 再创建 📦（位置偏左，在 separator 左侧）
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem?.autosaveName = "PopOverMenuMain_v3"
        if let button = statusItem?.button {
            button.title = "📦"
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        popover.behavior = .transient
        popover.delegate = self

        // 3. 判断是否需要首次配置
        let hasConfigured = UserDefaults.standard.bool(forKey: "PopOverMenu.hasConfigured")
        if hasConfigured {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                Task {
                    await MenuBarManager.shared.refreshCache()
                    MenuBarHider.shared.hideItems()
                }
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.showSetupGuide()
            }
        }

        // 监听重新配置通知
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShowSetupGuide),
            name: NSNotification.Name("ShowSetupGuide"),
            object: nil
        )
    }

    @objc private func handleShowSetupGuide() {
        MenuBarHider.shared.showItems()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.showSetupGuide()
        }
    }

    private func showSetupGuide() {
        guard let button = statusItem?.button else { return }
        isShowingSetupGuide = true
        popover.behavior = .applicationDefined
        let guideView = SetupGuideView(
            onComplete: {
                self.isShowingSetupGuide = false
                UserDefaults.standard.set(true, forKey: "PopOverMenu.hasConfigured")
                self.popover.performClose(nil)
                self.popover.behavior = .transient
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    Task {
                        await MenuBarManager.shared.refreshCache()
                        MenuBarHider.shared.hideItems()
                    }
                }
            },
            onSkip: {
                self.isShowingSetupGuide = false
                UserDefaults.standard.set(true, forKey: "PopOverMenu.hasConfigured")
                self.popover.performClose(nil)
                self.popover.behavior = .transient
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    Task {
                        await MenuBarManager.shared.refreshCache()
                        MenuBarHider.shared.hideItems()
                    }
                }
            }
        )
        popover.contentViewController = NSHostingController(rootView: guideView)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    @objc func togglePopover(_ sender: Any?) {
        if isShowingSetupGuide {
            if popover.isShown {
                return
            }
            isShowingSetupGuide = false
        }
        if let button = statusItem?.button {
            if popover.isShown {
                popover.performClose(sender)
            } else {
                wasMenuBarCollapsedBeforePopover = MenuBarHider.shared.isCollapsed
                if wasMenuBarCollapsedBeforePopover {
                    MenuBarHider.shared.showItems()
                }

                let isTrusted = AccessibilityService.shared.checkPermission(prompt: true)

                if !isTrusted {
                    let rootView = VStack {
                        Text("请授予辅助功能权限")
                        Text("然后在系统设置中启用本应用")
                            .font(.caption)
                        Button("打开系统设置") {
                            let url = URL(
                                string:
                                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                            )!
                            NSWorkspace.shared.open(url)
                        }
                        .padding()
                        Divider()
                        Button(action: {
                            NSApplication.shared.terminate(nil)
                        }) {
                            HStack {
                                Image(systemName: "power")
                                Text("退出")
                            }
                            .foregroundColor(.red)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                    }.padding().frame(width: 250, height: 200)
                    popover.contentViewController = NSHostingController(rootView: rootView)
                } else {
                    if iconGridHostingController == nil {
                        iconGridHostingController = NSHostingController(rootView: IconGridView())
                    }
                    popover.contentViewController = iconGridHostingController
                }

                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MenuBarHider.shared.showItems()
    }

    func popoverDidClose(_ notification: Notification) {
        if wasMenuBarCollapsedBeforePopover {
            MenuBarHider.shared.hideItems()
            wasMenuBarCollapsedBeforePopover = false
        }
    }

}
