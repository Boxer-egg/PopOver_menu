import SwiftUI
import UniformTypeIdentifiers

struct IconGridView: View {
    @State private var items: [MenuBarItem] = []
    @State private var isLoading = true
    @State private var draggedItem: MenuBarItem?
    @State private var highlightedItemID: String?

    let columns = [
        GridItem(.adaptive(minimum: 60))
    ]

    var body: some View {
        VStack(spacing: 0) {
            if isLoading {
                VStack {
                    ProgressView()
                    Text("正在扫描菜单项...")
                        .font(.caption)
                        .padding()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                VStack {
                    Image(systemName: "questionmark.circle")
                        .font(.largeTitle)
                    Text("未发现可收纳的图标")
                        .padding()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 15) {
                        ForEach(items) { item in
                            Button(action: {
                                print("UI 点击项: \(item.appName)")
                                Task {
                                    await MenuBarManager.shared.performClick(on: item)
                                }
                            }) {
                                VStack {
                                    ZStack {
                                        Circle()
                                            .fill(Color.secondary.opacity(0.1))
                                            .frame(width: 56, height: 56)

                                        MenuBarIconView(icon: item.icon)

                                        if MenuBarManager.shared.isPinned(item) {
                                            Image(systemName: "pin.fill")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundColor(.accentColor)
                                                .padding(4)
                                                .background(.thinMaterial, in: Circle())
                                                .offset(x: 18, y: -18)
                                        }
                                    }

                                    Text(item.appName)
                                        .font(.system(size: 11))
                                        .lineLimit(1)
                                        .foregroundColor(.primary)
                                }
                                .padding(4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onDrag {
                                draggedItem = item
                                return NSItemProvider(object: item.id as NSString)
                            }
                            .onDrop(of: [UTType.plainText], isTargeted: nil) { providers, _ in
                                guard let dragged = draggedItem, dragged.id != item.id else { return false }
                                moveItem(dragged, before: item)
                                draggedItem = nil
                                return true
                            }
                            .contextMenu {
                                Button("在菜单栏中临时显示") {
                                    highlightedItemID = item.id
                                    MenuBarHider.shared.temporarilyShow(duration: 10.0)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 10.0) {
                                        highlightedItemID = nil
                                    }
                                }
                                if PinStore.shared.isPinned(item) {
                                    Button("取消固定") {
                                        PinStore.shared.unpin(item: item)
                                        refreshPins()
                                    }
                                } else {
                                    Button("固定到菜单栏（始终显示）") {
                                        PinStore.shared.pin(item: item)
                                        refreshPins()
                                    }
                                }
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.accentColor, lineWidth: highlightedItemID == item.id ? 2 : 0)
                            )
                        }
                    }
                    .padding()
                }
            }

            Divider()

            HStack(spacing: 0) {
                Button(action: {
                    NotificationCenter.default.post(name: .init("ShowSetupGuide"), object: nil)
                }) {
                    HStack {
                        Image(systemName: "gear")
                        Text("重新配置位置")
                    }
                    .foregroundColor(.secondary)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())

                Divider()
                    .frame(height: 20)

                Button(action: {
                    if MenuBarHider.shared.isCollapsed {
                        MenuBarHider.shared.showItems()
                    } else {
                        Task {
                            await MenuBarManager.shared.refreshCache()
                            MenuBarHider.shared.hideItems()
                        }
                    }
                }) {
                    HStack {
                        Image(systemName: "arrow.left.arrow.right")
                        Text("展开 / 折叠")
                    }
                    .foregroundColor(.secondary)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
            }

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
        }
        .frame(width: 320, height: 450)
        .onAppear {
            startScan()
        }
    }

    private func moveItem(_ dragged: MenuBarItem, before target: MenuBarItem) {
        guard let fromIndex = items.firstIndex(where: { $0.id == dragged.id }),
              let toIndex = items.firstIndex(where: { $0.id == target.id })
        else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            var newItems = items
            newItems.remove(at: fromIndex)
            let insertIndex = toIndex > fromIndex ? toIndex - 1 : toIndex
            newItems.insert(dragged, at: insertIndex)
            items = newItems
        }
        saveCustomOrder()
    }

    private func applyCustomOrder(to items: [MenuBarItem]) -> [MenuBarItem] {
        let customOrder = UserDefaults.standard.stringArray(forKey: "PopOverMenu.customOrder") ?? []
        var orderedItems: [MenuBarItem] = []
        var remaining = items
        for id in customOrder {
            if let index = remaining.firstIndex(where: { $0.id == id }) {
                orderedItems.append(remaining.remove(at: index))
            }
        }
        orderedItems.append(contentsOf: remaining)
        return orderedItems
    }

    private func saveCustomOrder() {
        UserDefaults.standard.set(items.map { $0.id }, forKey: "PopOverMenu.customOrder")
    }

    private func startScan() {
        let cache = MenuBarManager.shared.cachedItems
        if !cache.isEmpty {
            self.items = applyCustomOrder(to: cache)
            self.isLoading = false
        } else {
            isLoading = true
        }

        Task {
            await MenuBarManager.shared.refreshCache()

            await MainActor.run {
                self.items = applyCustomOrder(to: MenuBarManager.shared.cachedItems)
                self.isLoading = false
            }
        }
    }

    private func refreshPins() {
        Task {
            await MenuBarManager.shared.refreshCache()

            await MainActor.run {
                self.items = applyCustomOrder(to: MenuBarManager.shared.cachedItems)
                MenuBarHider.shared.hideItems()
            }
        }
    }
}

struct MenuBarIconView: View {
    let icon: NSImage?

    var body: some View {
        if let icon = icon {
            Image(nsImage: icon)
                .renderingMode(.original)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 32, height: 32)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 20))
        }
    }
}
