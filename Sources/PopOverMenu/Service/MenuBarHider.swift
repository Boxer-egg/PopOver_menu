import AppKit

@MainActor
class MenuBarHider {
    static let shared = MenuBarHider()

    private var separatorItem: NSStatusItem?
    private var collapseLength: CGFloat = 2000
    private let expandLength: CGFloat = 24
    private var hideTimer: Timer?

    private init() {}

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

    func hideItems() {
        hideTimer?.invalidate()
        let screenWidth = NSScreen.main?.visibleFrame.width ?? 1728
        collapseLength = max(500, min(screenWidth + 200, 4000))
        separatorItem?.length = collapseLength
    }

    func showItems() {
        hideTimer?.invalidate()
        separatorItem?.length = expandLength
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
