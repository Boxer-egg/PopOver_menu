import AppKit
import SwiftUI

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = AccessibilityService.shared.checkPermission(prompt: false)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem?.button {
            button.title = "📦"
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        popover.behavior = .transient
    }

    @objc func togglePopover(_ sender: Any?) {
        if let button = statusItem?.button {
            if popover.isShown {
                popover.performClose(sender)
            } else {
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
                        Button("退出", role: .destructive) { NSApplication.shared.terminate(nil) }
                    }.padding().frame(width: 250, height: 200)
                    popover.contentViewController = NSHostingController(rootView: rootView)
                } else {
                    let rootView = IconGridView()
                    popover.contentViewController = NSHostingController(rootView: rootView)
                }

                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            }
        }
    }

}
