import AppKit

/// 纯值类型的屏幕信息，可安全传入后台扫描线程。
struct BarScreen: Sendable, Equatable {
    let frame: CGRect          // Cocoa 坐标（左下角原点）
    let notchMinX: CGFloat?    // 刘海右侧起始 x（若有刘海）

    init(frame: CGRect, notchMinX: CGFloat? = nil) {
        self.frame = frame
        self.notchMinX = notchMinX
    }

    /// 屏幕菜单栏在 AX 坐标（左上角原点）中的 top y
    func axTopY(primaryMaxY: CGFloat) -> CGFloat {
        primaryMaxY - frame.maxY
    }

    @MainActor static func currentScreens() -> [BarScreen] {
        NSScreen.screens.map { screen in
            let frame = screen.frame
            let notchMinX: CGFloat? = screen.auxiliaryTopRightArea.map { area in
                abs(area.maxX - frame.maxX) < 1 ? area.minX : area.minX + frame.minX
            }
            return BarScreen(frame: frame, notchMinX: notchMinX)
        }
    }
}

enum BarGeometry {
    /// 判断一个 AX 位置是否位于某块屏幕的菜单栏高度范围内
    static func isInMenuBarStrip(x: CGFloat, y: CGFloat, screens: [BarScreen], slack: ClosedRange<CGFloat> = -1...10) -> Bool {
        let primaryMaxY = screens.first?.frame.maxY ?? 0
        for screen in screens {
            let topY = screen.axTopY(primaryMaxY: primaryMaxY)
            if slack.contains(y - topY), x >= screen.frame.minX, x <= screen.frame.maxX {
                return true
            }
        }
        return false
    }

    /// 给定按 x 从大到小排序的菜单栏项 frame 数组，计算每一项是否在栏上可见（未被刘海/屏幕外/堆叠遮挡）
    static func visibility(frames: [CGRect], screens: [BarScreen]) -> [Bool] {
        let primaryMaxY = screens.first?.frame.maxY ?? 0
        var rightNeighborMinX: [Int: CGFloat] = [:]
        return frames.map { f in
            guard let index = screens.firstIndex(where: { s in
                let topY = s.axTopY(primaryMaxY: primaryMaxY)
                return (-1..<10).contains(f.minY - topY) && (s.frame.minX..<s.frame.maxX).contains(f.midX)
            }) else { return false }
            let screen = screens[index]
            defer { rightNeighborMinX[index] = f.minX }
            let leftLimit = screen.notchMinX ?? screen.frame.minX
            let rightLimit = rightNeighborMinX[index] ?? CGFloat.infinity
            return f.minX >= leftLimit && f.midX <= rightLimit
        }
    }
}
