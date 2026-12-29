@preconcurrency import AppKit
@preconcurrency import ApplicationServices

/// 解决 macOS 27 assessment mode 下的副作用：白名单生效时 MenuBarAgent 会忽略时钟点击，导致通知中心打不开。
/// 这里监听全局左键抬起：若点击位置命中时钟控件，临时解除限制，必要时补一次点击，待通知中心关闭后自动恢复收纳。
@MainActor
final class NotificationCenterGuard {
    static let shared = NotificationCenterGuard()

    /// 当前是否处于白名单隐藏状态（由 MenuBarManager 同步）
    var restrictionActive = false
    /// true = 暂时为用户放行（解除限制），false = 恢复限制
    var onLiftChange: ((Bool) -> Void)?

    private var monitor: Any?
    private var pollTimer: Timer?
    private var isSuspended = false

    private init() {}

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            Task { @MainActor in
                self?.handleGlobalMouseUp()
            }
        }
    }

    private func handleGlobalMouseUp() {
        guard restrictionActive, !isSuspended else { return }
        let location = NSEvent.mouseLocation
        // 先粗判鼠标是否在某块屏幕顶部菜单栏区域内，避免非菜单栏点击也做 AX IPC
        let inBar = NSScreen.screens.contains { screen in
            location.x >= screen.frame.minX && location.x <= screen.frame.maxX
                && location.y >= screen.frame.maxY - 40 && location.y <= screen.frame.maxY
        }
        guard inBar else { return }
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height ?? NSScreen.screens.first?.frame.height ?? 1117
        let axPoint = CGPoint(x: location.x, y: primaryHeight - location.y)
        let ownPID = ProcessInfo.processInfo.processIdentifier

        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let hitBox = Self.hitTestClock(at: axPoint, excludingPID: ownPID).map { SendableAXElement($0) }
            DispatchQueue.main.async {
                guard let self, let hitBox, self.restrictionActive, !self.isSuspended else { return }
                self.beginLift(clockElement: hitBox.ref)
            }
        }
    }

    nonisolated private static func hitTestClock(at axPoint: CGPoint, excludingPID ownPID: pid_t) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(axPoint.x), Float(axPoint.y), &hit) == .success,
              let hit, AXSupport.pid(hit) != ownPID else { return nil }

        // 向上最多查 4 层父节点，找到标识为 com.apple.menuextra.clock 的元素
        var current: AXUIElement? = hit
        for _ in 0..<4 {
            guard let el = current else { break }
            if AXSupport.string(el, kAXIdentifierAttribute) == "com.apple.menuextra.clock" {
                return el
            }
            current = AXSupport.element(el, kAXParentAttribute)
        }
        // 如果命中的是 group 且其直接子项含 clock identifier
        if AXSupport.string(hit, kAXRoleAttribute) == kAXGroupRole {
            for child in AXSupport.elements(hit, kAXChildrenAttribute) {
                if AXSupport.string(child, kAXIdentifierAttribute) == "com.apple.menuextra.clock" {
                    return child
                }
            }
        }
        return nil
    }

    private func beginLift(clockElement: AXUIElement) {
        isSuspended = true
        onLiftChange?(true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if !Self.isNotificationCenterVisible() {
                let box = SendableAXElement(clockElement)
                DispatchQueue.global(qos: .userInitiated).async {
                    AXUIElementSetMessagingTimeout(box.ref, 0.1)
                    _ = AXSupport.press(box.ref)
                }
            }
            self.startPolling(needsInitialNC: true)
        }
    }

    private var pollSeenNC = false
    private var pollTicks = 0

    private func startPolling(needsInitialNC: Bool) {
        pollTimer?.invalidate()
        pollSeenNC = !needsInitialNC
        pollTicks = 0
        pollTimer = Timer.scheduledTimer(timeInterval: 0.5, target: self, selector: #selector(handlePollTick(_:)), userInfo: nil, repeats: true)
    }

    @objc private func handlePollTick(_ timer: Timer) {
        pollTicks += 1
        if Self.isNotificationCenterVisible() {
            pollSeenNC = true
            return
        }
        // 通知中心已打开又关闭，或 3.5s 内根本没打开 -> 恢复隐藏
        guard pollSeenNC || pollTicks > 7 else { return }
        timer.invalidate()
        pollTimer = nil
        isSuspended = false
        onLiftChange?(false)
    }

    nonisolated static func isNotificationCenterVisible() -> Bool {
        let pids = Set(NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == "com.apple.notificationcenterui" }.map(\.processIdentifier))
        guard !pids.isEmpty,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        return windows.contains { pids.contains($0[kCGWindowOwnerPID as String] as? pid_t ?? 0) }
    }
}
