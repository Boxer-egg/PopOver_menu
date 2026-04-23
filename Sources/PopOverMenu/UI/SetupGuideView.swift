import SwiftUI

struct SetupGuideView: View {
    let onComplete: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("首次使用配置")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                Text("请按住 ⌘ 键，完成以下两步：")
                Text("1. 将 | 拖到你想收纳的图标左侧")
                Text("2. 📦 会保持在 | 的左侧，始终可见")
                    .foregroundColor(.secondary)
                Text("3. | 右侧的所有图标都会被收纳进面板")
                    .foregroundColor(.secondary)
            }
            .font(.body)

            Text("拖好后点击「完成配置」")
                .font(.caption)
                .foregroundColor(.secondary)

            HStack(spacing: 12) {
                Button("跳过") {
                    onSkip()
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)

                Button("完成配置") {
                    onComplete()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(width: 320, height: 220)
    }
}
