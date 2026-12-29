import XCTest
@testable import PopOverMenu

final class AllowListPolicyTests: XCTestCase {
    /// 收起时：白名单只含 本应用 + pin + 临时显示 + 尚未识别的运行中应用，已知未固定应用被收纳。
    func testCollapsedAllowListContainsOnlyExpectedBundles() {
        let allow = AllowListPolicy.makeAllowList(
            ownBundleID: "com.test.own",
            pinned: ["com.test.pinned"],
            temporary: ["com.test.temp"],
            known: ["com.test.pinned", "com.test.hiddenA", "com.test.hiddenB"],
            runningCandidateIDs: ["com.test.pinned", "com.test.hiddenA", "com.test.newApp"],
            collapsed: true
        )
        XCTAssertEqual(allow, ["com.test.newApp", "com.test.own", "com.test.pinned", "com.test.temp"])
    }

    /// 展开时：所有已知和运行中的应用都允许显示。
    func testExpandedAllowListAllowsKnownAndRunning() {
        let allow = AllowListPolicy.makeAllowList(
            ownBundleID: "com.test.own",
            pinned: ["com.test.pinned"],
            temporary: [],
            known: ["com.test.known"],
            runningCandidateIDs: ["com.test.running"],
            collapsed: false
        )
        XCTAssertEqual(allow, ["com.test.known", "com.test.own", "com.test.pinned", "com.test.running"])
    }

    func testSystemItemIdentifiersCoverAllSystemControls() {
        let ids = AllowListPolicy.systemItemIdentifiers().map(\.intValue)
        XCTAssertEqual(ids.count, 256)
        XCTAssertEqual(ids.first, 0)
        XCTAssertEqual(ids.last, 255)
    }
}

final class CustomOrderPolicyTests: XCTestCase {
    private struct MockItem: Identifiable, Equatable {
        let id: String
        let name: String
    }

    func testOrderSurvivesAppRestartWithStableBundleIDs() {
        // 模拟重启后 items 顺序恢复为系统默认，但持久化 order 保持用户拖拽顺序
        let restarted = [
            MockItem(id: "a#0", name: "A"),
            MockItem(id: "b#0", name: "B"),
            MockItem(id: "c#0", name: "C"),
            MockItem(id: "d#0", name: "D"),
        ]
        let savedOrder = ["c#0", "a#0", "b#0"]
        let result = CustomOrderPolicy.apply(order: savedOrder, to: restarted)
        XCTAssertEqual(result.map(\.id), ["c#0", "a#0", "b#0", "d#0"])
    }

    func testMoveByClampsBounds() {
        let items = ["a", "b", "c"]
        XCTAssertEqual(CustomOrderPolicy.move(itemID: "a", by: -5, in: items), ["a", "b", "c"])
        XCTAssertEqual(CustomOrderPolicy.move(itemID: "a", by: 1, in: items), ["b", "a", "c"])
        XCTAssertEqual(CustomOrderPolicy.move(itemID: "c", by: 10, in: items), ["a", "b", "c"])
        XCTAssertEqual(CustomOrderPolicy.move(itemID: "missing", by: 1, in: items), items)
    }
}

final class BarGeometryTests: XCTestCase {
    func testVisibilityWithNotchParkedAndStackedItems() {
        // 1728 宽刘海屏：刘海右侧从 x=800 开始
        let screen = BarScreen(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), notchMinX: 800)
        let frames = [
            CGRect(x: 1500, y: 1, width: 24, height: 24), // 正常最右
            CGRect(x: 1300, y: 1, width: 24, height: 24), // 正常
            CGRect(x: 1302, y: 1, width: 24, height: 24), // 与右边邻居重叠（堆叠隐藏）
            CGRect(x: 760, y: 1, width: 24, height: 24),  // 被刘海遮挡
            CGRect(x: 0, y: 1080, width: 24, height: 24), // 被系统停靠在屏幕底部（已隐藏）
        ]
        // 输入要求按 maxX 从大到小排
        let sorted = frames.sorted { $0.maxX > $1.maxX }
        let vis = BarGeometry.visibility(frames: sorted, screens: [screen])
        // sorted: 1500, 1302, 1300, 760, 0(bottom)
        XCTAssertEqual(vis, [true, true, false, false, false])
    }

    func testSecondaryScreenAXTopCoordinate() {
        // 副屏在主屏下方（Cocoa y 为负），其菜单栏在 AX 坐标 y = 1117
        let primary = BarScreen(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), notchMinX: nil)
        let secondary = BarScreen(frame: CGRect(x: 0, y: -900, width: 1920, height: 900), notchMinX: nil)
        let topY = secondary.axTopY(primaryMaxY: primary.frame.maxY)
        XCTAssertEqual(topY, 1117)
        XCTAssertTrue(BarGeometry.isInMenuBarStrip(x: 500, y: 1118, screens: [primary, secondary]))
        XCTAssertFalse(BarGeometry.isInMenuBarStrip(x: 500, y: 1050, screens: [primary, secondary]))
    }
}

final class PinAndURLCommandTests: XCTestCase {
    func testLegacyPinMigrationExtractsBundleIDs() {
        let merged = migratedBundleIDs(
            existing: ["com.existing"],
            legacyPinnedKeys: ["bundle:com.wechat", "bundle:com.tencent.qq", "name:旧名字项"]
        )
        XCTAssertEqual(merged, ["com.existing", "com.wechat", "com.tencent.qq"])
    }

    func testURLCommandParsing() throws {
        XCTAssertEqual(PopOverURLCommand.parse(url: try XCTUnwrap(URL(string: "popovermenu://collapse"))), .collapse)
        XCTAssertEqual(PopOverURLCommand.parse(url: try XCTUnwrap(URL(string: "popovermenu://pin?bundle=com.tencent.xinWeChat"))), .pin(bundleID: "com.tencent.xinWeChat"))
        XCTAssertEqual(PopOverURLCommand.parse(url: try XCTUnwrap(URL(string: "popovermenu://show-temp?bundle=com.test&duration=30"))), .showTemporary(bundleID: "com.test", duration: 30))
        // duration 超出 2...3600 边界时使用默认 20
        XCTAssertEqual(PopOverURLCommand.parse(url: try XCTUnwrap(URL(string: "popovermenu://show-temp?bundle=com.test&duration=0"))), .showTemporary(bundleID: "com.test", duration: 20))
        XCTAssertNil(PopOverURLCommand.parse(url: try XCTUnwrap(URL(string: "popovermenu://pin"))))
        XCTAssertNil(PopOverURLCommand.parse(url: try XCTUnwrap(URL(string: "https://collapse"))))
        XCTAssertNil(PopOverURLCommand.parse(url: try XCTUnwrap(URL(string: "popovermenu://unknown-cmd"))))
    }

    func testMenuBarItemIdentityAndLabels() {
        let sysEl = AXUIElementCreateSystemWide()
        let item = MenuBarItem(
            id: MenuBarItem.makeID(bundleIdentifier: "com.test.app", pid: 123, index: 2),
            bundleIdentifier: "com.test.app",
            pid: 123,
            itemIndex: 2,
            appName: "测试应用",
            itemLabel: "未读 3 条",
            frame: CGRect(x: 1400, y: 1, width: 28, height: 24),
            isOnMenuBar: true,
            axElement: sysEl,
            icon: nil
        )
        XCTAssertEqual(item.id, "com.test.app#2")
        XCTAssertEqual(item.pinKey, "bundle:com.test.app")
        XCTAssertEqual(item.displayName, "测试应用 · 未读 3 条")

        func makeLabelItem(_ label: String) -> MenuBarItem {
            MenuBarItem(id: "x", bundleIdentifier: "com.test.app", pid: 1, itemIndex: 0, appName: "Clash Verge", itemLabel: label, frame: .zero, isOnMenuBar: true, axElement: sysEl, icon: nil)
        }
        XCTAssertEqual(makeLabelItem("Clash Verge 2.6.0").displayName, "Clash Verge")
        XCTAssertEqual(makeLabelItem("square_menu_bar_icon").displayName, "Clash Verge")
        XCTAssertEqual(makeLabelItem("天气\n第二行").displayName, "Clash Verge · 天气")
    }
}


@MainActor
final class StickyInventoryTests: XCTestCase {
    func testMissingItemRetainedWhileAppAliveAndDroppedWhenQuit() {
        let el = AXUIElementCreateSystemWide()
        let cpu = MenuBarItem(id: "eu.exelban.Stats#1", bundleIdentifier: "eu.exelban.Stats", pid: 555, itemIndex: 1, appName: "Stats", itemLabel: "CPU: 迷你", frame: .zero, isOnMenuBar: false, axElement: el, icon: nil)
        let net = MenuBarItem(id: "eu.exelban.Stats#0", bundleIdentifier: "eu.exelban.Stats", pid: 555, itemIndex: 0, appName: "Stats", itemLabel: "网络: 流量图", frame: .zero, isOnMenuBar: true, axElement: el, icon: nil)

        // 本轮只扫到网络 -> CPU 作为 retained 保留并标记溢出
        let merged = StickyInventoryPolicy.merge(fresh: [net], retained: [cpu, net], isAppAlive: { _ in true })
        XCTAssertEqual(merged.count, 2)
        XCTAssertTrue(merged.contains { $0.itemLabel == "CPU: 迷你" && $0.isInSystemOverflow })
        XCTAssertFalse(merged.contains { $0.itemLabel == "网络: 流量图" && $0.isInSystemOverflow })

        // 再次扫描：CPU 被重新直接扫到（即使 AX 元素引用不同）也不会重复
        let cpuFresh = MenuBarItem(id: "eu.exelban.Stats#1", bundleIdentifier: "eu.exelban.Stats", pid: 555, itemIndex: 1, appName: "Stats", itemLabel: "CPU: 迷你", frame: CGRect(x: 1000, y: 4, width: 38, height: 24), isOnMenuBar: true, axElement: el, icon: nil)
        let merged2 = StickyInventoryPolicy.merge(fresh: [cpuFresh, net], retained: merged, isAppAlive: { _ in true })
        XCTAssertEqual(merged2.count, 2)
        XCTAssertFalse(merged2.contains { $0.isInSystemOverflow })

        // App 退出后缺失项被清除
        let merged3 = StickyInventoryPolicy.merge(fresh: [net], retained: merged2, isAppAlive: { $0.itemLabel != "CPU: 迷你" })
        XCTAssertEqual(merged3.count, 1)
    }
}
