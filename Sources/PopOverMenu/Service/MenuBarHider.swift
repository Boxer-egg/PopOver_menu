import AppKit

@MainActor
class MenuBarHider {
    static let shared = MenuBarHider()

    private var separatorItem: NSStatusItem?
    private var collapseLength: CGFloat = 2000
    private let expandLength: CGFloat = 24
    private let collapsePadding: CGFloat = 32
    private var hideTimer: Timer?
    private var animationTimer: Timer?
    private var animationTargetObj: AnimationTarget?

    private init() {}

    @objc private class AnimationTarget: NSObject {
        weak var item: NSStatusItem?
        let startLength: CGFloat
        let targetLength: CGFloat
        let duration: TimeInterval
        let startTime: Date

        init(item: NSStatusItem, startLength: CGFloat, targetLength: CGFloat, duration: TimeInterval) {
            self.item = item
            self.startLength = startLength
            self.targetLength = targetLength
            self.duration = duration
            self.startTime = Date()
        }

        @objc func tick() {
            guard let item = item else { return }
            let elapsed = Date().timeIntervalSince(startTime)
            if elapsed >= duration {
                item.length = targetLength
                return
            }
            let progress = elapsed / duration
            let ease = progress < 0.5
                ? 2 * progress * progress
                : 1 - pow(-2 * progress + 2, 2) / 2
            item.length = startLength + (targetLength - startLength) * CGFloat(ease)
        }
    }

    func setup() {
        separatorItem = NSStatusBar.system.statusItem(withLength: expandLength)
        separatorItem?.autosaveName = "PopOverMenuSep_v3"
        separatorItem?.length = expandLength
        if let button = separatorItem?.button {
            button.title = ""
            button.image = nil

            button.wantsLayer = true
            let lineLayer = CALayer()
            lineLayer.frame = CGRect(x: 10, y: 4, width: 1, height: 14)
            lineLayer.backgroundColor = NSColor.labelColor.cgColor
            lineLayer.zPosition = 1
            button.layer?.addSublayer(lineLayer)

            button.action = #selector(toggleCollapse)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    @objc private func screenParametersChanged() {
        if isCollapsed {
            hideItems()
        }
    }

    @objc private func toggleCollapse() {
        if isCollapsed {
            showItems()
        } else {
            hideItems()
        }
    }

    func toggle() {
        toggleCollapse()
    }

    var isCollapsed: Bool {
        guard let length = separatorItem?.length else { return false }
        return length > 100
    }

    func hideItems(animated: Bool = true) {
        hideTimer?.invalidate()
        let target = calculateCollapseLength()
        collapseLength = target
        if animated {
            animateLength(to: target)
        } else {
            separatorItem?.length = target
        }
    }

    func showItems(animated: Bool = true) {
        hideTimer?.invalidate()
        if animated {
            animateLength(to: expandLength)
        } else {
            separatorItem?.length = expandLength
        }
    }

    private func calculateCollapseLength() -> CGFloat {
        let screenWidth = NSScreen.main?.frame.width ?? 1728
        if let rightmostPinnedItem = MenuBarManager.shared.rightmostPinnedItem {
            let pinnedRightEdge = rightmostPinnedItem.frame.maxX
            return max(
                expandLength,
                min(screenWidth - pinnedRightEdge + collapsePadding, 4000)
            )
        } else {
            return min(screenWidth + 200, 4000)
        }
    }

    private func animateLength(to target: CGFloat, duration: TimeInterval = 0.25) {
        animationTimer?.invalidate()
        guard let item = separatorItem else { return }

        let targetObj = AnimationTarget(
            item: item,
            startLength: item.length,
            targetLength: target,
            duration: duration
        )
        animationTargetObj = targetObj

        animationTimer = Timer.scheduledTimer(
            timeInterval: 1.0 / 60.0,
            target: targetObj,
            selector: #selector(AnimationTarget.tick),
            userInfo: nil,
            repeats: true
        )
    }

    func temporarilyShow(duration: TimeInterval = 8.0) {
        showItems()
        hideTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.hideItems()
            }
        }
    }
}
