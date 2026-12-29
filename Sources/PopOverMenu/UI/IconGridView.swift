import SwiftUI
import UniformTypeIdentifiers
import ServiceManagement

struct IconGridView: View {
    @ObservedObject private var manager = MenuBarManager.shared
    @State private var searchText = ""
    @State private var draggedItemID: String?
    @State private var launchAtLoginOn = false
    @State private var hotkeyOn = true

    private let columns = [
        GridItem(.adaptive(minimum: 86, maximum: 112), spacing: 8)
    ]

    private var filteredItems: [MenuBarItem] {
        guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return manager.items }
        let q = searchText.lowercased()
        return manager.items.filter {
            $0.appName.lowercased().contains(q)
                || $0.itemLabel.lowercased().contains(q)
                || ($0.bundleIdentifier?.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerView
            Divider()

            if !manager.accessibilityTrusted {
                permissionBanner
            }

            if let error = manager.lastError {
                errorBanner(error)
            }

            if let message = manager.statusMessage {
                Text(message)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.08))
            }

            if manager.items.isEmpty && manager.isScanning {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在扫描菜单栏图标…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: manager.items.isEmpty ? "tray" : "magnifyingglass")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                    Text(manager.items.isEmpty ? "暂未读取到菜单栏图标" : "没有匹配「\(searchText)」的图标")
                        .font(.subheadline)
                    if manager.items.isEmpty {
                        Text("请确认：1) 已授予辅助功能权限 2) 菜单栏应用正在运行\n3) 本应用已从「应用程序」文件夹启动")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Button("立即重新扫描") {
                            Task { await manager.refresh(forceOverflowPeek: true) }
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(filteredItems) { item in
                            itemCell(item)
                        }
                    }
                    .padding(10)
                }
            }

            Divider()
            footerView
        }
        .frame(width: 380, height: 490)
        .onAppear {
            syncToggles()
            Task { await manager.refresh(forceOverflowPeek: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            syncToggles()
        }
    }

    private var headerView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "menubar.rectangle")
                    .foregroundColor(.accentColor)
                Text("菜单栏收纳")
                    .font(.headline)
                statusPill
                Spacer()
                Button {
                    Task { await manager.refresh(forceOverflowPeek: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .rotationEffect(.degrees(manager.isScanning ? 360 : 0))
                        .animation(manager.isScanning ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: manager.isScanning)
                }
                .buttonStyle(.plain)
                .help("重新扫描菜单栏")

                Button {
                    NotificationCenter.default.post(name: .init("ShowSetupGuide"), object: nil)
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .buttonStyle(.plain)
                .help("使用说明与权限设置")
            }

            HStack {
                TextField("搜索图标名称…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Button {
                    manager.toggleCollapse()
                } label: {
                    Text(manager.isCollapsed ? "展开" : "收纳")
                        .frame(minWidth: 40)
                }
                .help(manager.isCollapsed ? "临时展开菜单栏全部图标（快捷键 ⌥⌘B）" : "收纳未固定图标（快捷键 ⌥⌘B）")
            }
        }
        .padding(12)
    }

    private var statusPill: some View {
        let text: String
        let color: Color
        if manager.isCollapsed {
            if manager.isRestrictionApplied {
                text = "已收纳 \(max(0, manager.items.count - visiblePinnedCount))"
                color = .green
            } else {
                text = "暂时放行"
                color = .orange
            }
        } else {
            text = "已展开"
            color = .secondary
        }
        return Text(text)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundColor(color)
    }

    private var visiblePinnedCount: Int {
        manager.pinnedBundleIDs.count
    }

    private var permissionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield")
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("需要辅助功能权限")
                    .font(.caption)
                    .fontWeight(.semibold)
                Text("用于读取图标和打开原生菜单")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("去开启") {
                AccessibilityService.shared.openSystemSettingsAccessibility()
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.orange.opacity(0.12))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.red)
            Text(message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button {
                manager.clearError()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(Color.red.opacity(0.1))
    }

    private func itemCell(_ item: MenuBarItem) -> some View {
        let pinned = manager.isPinned(item)
        let temporary = item.bundleIdentifier.map { manager.temporaryBundleIDs.contains($0) } ?? false
        return Button {
            Task { await manager.performPrimaryClick(on: item) }
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.secondary.opacity(0.09))
                        .frame(width: 50, height: 50)
                    MenuBarIconView(icon: item.icon, appName: item.appName)
                    if pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white)
                            .padding(3)
                            .background(Color.accentColor, in: Circle())
                            .offset(x: 20, y: -20)
                    } else if temporary {
                        Image(systemName: "clock.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.white)
                            .padding(3)
                            .background(Color.orange, in: Circle())
                            .offset(x: 20, y: -20)
                    }
                }
                Text(item.displayName)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.85)
                    .foregroundColor(.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltipText(for: item))
        .onDrag {
            draggedItemID = item.id
            return NSItemProvider(object: item.id as NSString)
        }
        .onDrop(of: [UTType.text], isTargeted: nil) { providers, _ in
            if let dragged = draggedItemID, dragged != item.id {
                manager.move(draggedID: dragged, before: item.id)
                draggedItemID = nil
                return true
            }
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: NSString.self) { obj, _ in
                guard let idStr = obj as? String, idStr != item.id else { return }
                Task { @MainActor in
                    manager.move(draggedID: idStr, before: item.id)
                }
            }
            return true
        }
        .contextMenu {
            Button("打开菜单 / 触发") {
                Task { await manager.performPrimaryClick(on: item) }
            }
            if let bundleID = item.bundleIdentifier {
                Button("临时显示到菜单栏（25秒自动收回）") {
                    manager.temporarilyShow(bundleID: bundleID, duration: 25)
                }
                Button("在菜单栏中直接点击（用于右键/自定义面板）") {
                    Task { await manager.openDirectlyOnMenuBar(item: item, duration: 30) }
                }
                Divider()
                if pinned {
                    Button("取消固定（收回面板）") {
                        manager.setPin(bundleID: bundleID, pinned: false)
                    }
                } else {
                    Button("固定到菜单栏（始终显示）") {
                        manager.setPin(bundleID: bundleID, pinned: true)
                    }
                }
            }
            Divider()
            Button("向前移动") { manager.move(itemID: item.id, by: -1) }
            Button("向后移动") { manager.move(itemID: item.id, by: 1) }
        }
    }

    private func tooltipText(for item: MenuBarItem) -> String {
        var lines = [item.appName]
        if !item.itemLabel.isEmpty && item.itemLabel != item.appName {
            lines.append(item.itemLabel)
        }
        if item.isInSystemOverflow {
            lines.append("（当前被 macOS 系统溢出 « 收纳）")
        }
        lines.append("左键：打开原生菜单")
        lines.append("右键：临时显示 / 固定 / 排序")
        return lines.joined(separator: "\n")
    }

    private var footerView: some View {
        VStack(spacing: 4) {
            HStack(spacing: 12) {
                Button {
                    let enabled = manager.toggleLaunchAtLogin()
                    launchAtLoginOn = enabled || SMAppService.mainApp.status == .enabled
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: launchAtLoginOn ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(launchAtLoginOn ? .accentColor : .secondary)
                        Text("开机自启")
                    }
                }
                .buttonStyle(.plain)
                .help("通过系统 SMAppService 设置开机登录时启动")

                Button {
                    hotkeyOn.toggle()
                    manager.setHotkeyEnabled(hotkeyOn)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: hotkeyOn ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(hotkeyOn ? .accentColor : .secondary)
                        Text("快捷键 ⌥⌘B")
                    }
                }
                .buttonStyle(.plain)
                .help("全局快捷键：一键展开/收起菜单栏收纳")

                Spacer()

                Button("退出") {
                    manager.quitApp()
                }
                .buttonStyle(.plain)
                .foregroundColor(.red)
                .help("退出并恢复全部菜单栏图标")
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func syncToggles() {
        launchAtLoginOn = manager.launchAtLoginEnabled
        hotkeyOn = PinStore.shared.hotkeyEnabled
    }
}


struct MenuBarIconView: View {
    let icon: NSImage?
    let appName: String

    var body: some View {
        if let icon = icon {
            Image(nsImage: icon)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)
        } else {
            Image(systemName: appName.contains("Text") || appName.contains("输入") ? "keyboard" : "menubar.rectangle")
                .font(.system(size: 24))
                .foregroundColor(.secondary)
        }
    }
}
