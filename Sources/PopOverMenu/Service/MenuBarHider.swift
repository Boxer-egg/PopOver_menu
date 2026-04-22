import AppKit

@MainActor
class MenuBarHider {
    static let shared = MenuBarHider()

    private var separatorItem: NSStatusItem?
    private var collapseLength: CGFloat = 2000
    private let expandLength: CGFloat = 1
    private var hideTimer: Timer?

    private init() {}

    func setup() {
        separatorItem = NSStatusBar.system.statusItem(withLength: expandLength)
        separatorItem?.autosaveName = "PopOverMenuSep_v2"
        separatorItem?.length = expandLength
        if let button = separatorItem?.button {
            button.image = NSImage(systemSymbolName: "line.vertical", accessibilityDescription: nil)
            button.imagePosition = .imageOnly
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
        separatorItem?.length == collapseLength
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
