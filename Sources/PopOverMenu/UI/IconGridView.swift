import SwiftUI

struct IconGridView: View {
    @State private var items: [MenuBarItem] = []
    @State private var isLoading = true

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
                                MenuBarManager.shared.performClick(on: item)
                            }) {
                                VStack {
                                    ZStack {
                                        Circle()
                                            .fill(Color.secondary.opacity(0.1))
                                            .frame(width: 48, height: 48)

                                        MenuBarIconView(icon: item.icon)
                                    }

                                    Text(item.appName)
                                        .font(.system(size: 10))
                                        .lineLimit(1)
                                        .foregroundColor(.primary)
                                }
                                .padding(4)
                                .contentShape(Rectangle())  // 确保整个区域可点
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }

            Divider()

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
        }
        .frame(width: 320, height: 450)
        .onAppear {
            startScan()
        }
    }

    private func startScan() {
        // 首先尝试使用缓存
        let cache = MenuBarManager.shared.cachedItems
        if !cache.isEmpty {
            self.items = cache
            self.isLoading = false
        } else {
            isLoading = true
        }

        Task {
            // 异步刷新一次
            await MenuBarManager.shared.refreshCache()

            await MainActor.run {
                self.items = MenuBarManager.shared.cachedItems
                self.isLoading = false
            }
        }
    }
}

// 辅助 View 修复图片渲染
struct MenuBarIconView: View {
    let icon: NSImage?

    var body: some View {
        if let icon = icon {
            Image(nsImage: icon)
                .renderingMode(.original)  // 强制原始色彩
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 24, height: 24)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 20))
        }
    }
}
