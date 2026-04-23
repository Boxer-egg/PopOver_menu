import SwiftUI
import UniformTypeIdentifiers

struct IconGridView: View {
    @State private var items: [MenuBarItem] = []
    @State private var isLoading = true
    @State private var draggedItem: MenuBarItem?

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
                                    MenuBarHider.shared.temporarilyShow()
                                }
                                if PinStore.shared.isPinned(item.id) {
                                    Button("取消固定") {
                                        PinStore.shared.unpin(item: item)
                                    }
                                } else {
                                    Button("固定到菜单栏（始终显示）") {
                                        PinStore.shared.pin(item: item)
                                    }
                                }
                            }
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
                    MenuBarHider.shared.toggle()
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
    }

    private func startScan() {
        let cache = MenuBarManager.shared.cachedItems
        if !cache.isEmpty {
            self.items = cache
            self.isLoading = false
        } else {
            isLoading = true
        }

        Task {
            await MenuBarManager.shared.refreshCache()

            await MainActor.run {
                self.items = MenuBarManager.shared.cachedItems
                self.isLoading = false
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
